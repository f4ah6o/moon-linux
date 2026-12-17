// One Side by Side VM frame (Wasm-less):
//   - Linux 7.x kernel via f4ah6o/wasm2moon Async Split-ESM (no unkernel.wasm, no JSPI)
//   - Wayland compositor (wland) via f4ah6o/wasm2moon Sync Split-ESM (no wland.wasm)
//   - Zstandard NAR decompression via pure-JS fzstd (no zstddec.wasm)
//
// Adapted from michidk/sidebyside (MIT OR Apache-2.0, Copyright (c) 2026 Michael Lohr).
import { installWasm2MoonRuntime, loadWasm2MoonKernel } from "../aot-host.mjs";
import { BROWSERS, DEFAULT_RELAYS, flagError, flagLines } from "./browsers.mjs";
import { connectControl } from "./control.mjs";
import { attachDesktop, sessionEnv, startRelay } from "./gui.mjs";
import { Store } from "./store.mjs";

const MEMORY_SIZES = [512, 1024, 2048];
const isMobileDevice =
  /iPhone|iPad|iPod|Android|Mobi/i.test(navigator.userAgent || "") ||
  (navigator.platform === "MacIntel" && (navigator.maxTouchPoints || 0) > 1);
const defaultMemoryMiB = isMobileDevice ? 512 : 2048;
const params = new URLSearchParams(location.search);
const url = params.get("url") ?? "https://example.com/";
const relays = params.getAll("wisp").length ? params.getAll("wisp") : DEFAULT_RELAYS;
const memoryMiB = MEMORY_SIZES.find((m) => m === Number(params.get("mem"))) ?? defaultMemoryMiB;
const mobile = params.get("mobile") === "1";
const hidpi = params.get("hidpi") === "1";

const bootEl = document.getElementById("boot");
const barEl = document.getElementById("progress");
const bootStatusEl = document.getElementById("boot-status");
const copyLogBtn = document.getElementById("btn-copy-log");
const logEl = document.getElementById("log");

const startAt = performance.now();
const maxLogLines = 1000;
const rawLogLines = [];
const browserParam = params.get("browser") || "vm";

function logLine(text, kind) {
  const sec = ((performance.now() - startAt) / 1000).toFixed(1).padStart(5, " ");
  rawLogLines.push(`${sec}s ${text}`);
  if (rawLogLines.length > maxLogLines) rawLogLines.shift();
  const row = document.createElement("div");
  const ts = document.createElement("span");
  ts.className = "time";
  ts.textContent = `${sec}s`;
  const body = document.createElement("span");
  body.className = kind;
  body.textContent = text;
  row.append(ts, body);
  logEl.append(row);
  while (logEl.childElementCount > maxLogLines) logEl.firstElementChild.remove();
  logEl.scrollTop = logEl.scrollHeight;
}

async function copyBootLog() {
  const text = rawLogLines.join("\n");
  if (!text) return false;
  try {
    if (navigator.clipboard?.writeText) {
      await navigator.clipboard.writeText(text);
      return true;
    }
  } catch {
    // Fallback below for iOS Safari / iframe clipboard restrictions
  }
  try {
    const ta = document.createElement("textarea");
    ta.value = text;
    ta.setAttribute("readonly", "");
    ta.style.cssText = "position:fixed;top:0;left:0;opacity:0;pointer-events:none;";
    document.body.append(ta);
    ta.focus();
    ta.select();
    ta.setSelectionRange(0, text.length);
    const ok = document.execCommand("copy");
    ta.remove();
    return ok;
  } catch {
    return false;
  }
}

if (copyLogBtn) {
  copyLogBtn.addEventListener("click", async () => {
    const ok = await copyBootLog();
    copyLogBtn.textContent = ok ? "Copied!" : "Select & Copy";
    copyLogBtn.classList.toggle("copied", ok);
    setTimeout(() => {
      copyLogBtn.textContent = "Copy Log";
      copyLogBtn.classList.remove("copied");
    }, 1800);
  });
}

const step = (t) => {
  if (bootStatusEl && !bootEl.classList.contains("error")) bootStatusEl.textContent = t;
  logLine(t, "step");
};
const guest = (t) => logLine(t, "guest");
const mib = (bytes) => `${(bytes / 2 ** 20).toFixed(1)} MiB`;

let shown = 0;
function progress(percent) {
  shown = Math.max(shown, Math.min(100, percent));
  barEl.firstElementChild.style.width = `${shown}%`;
  barEl.setAttribute("aria-valuenow", String(Math.round(shown)));
}

function formatErrorDetail(err, fallback = "") {
  const msg = fallback || String(err?.message ?? err ?? "Unknown error");
  const stack = err && typeof err === "object" && typeof err.stack === "string" ? err.stack.trim() : "";
  if (stack && !msg.includes(stack)) {
    return `${msg}\n${stack}`;
  }
  return msg;
}

function fail(text, err) {
  bootEl.hidden = false;
  bootEl.classList.add("error");
  const detail = formatErrorDetail(err, text);
  if (bootStatusEl) bootStatusEl.textContent = text;
  logLine(detail, "err");
  console.error(detail);
  try {
    parent.postMessage({ type: "error", browser: browserParam, text: detail }, location.origin);
  } catch {
    // ignore cross-origin postMessage errors
  }
}

function lines(onLine) {
  const text = new TextDecoder();
  let pending = "";
  return new WritableStream({
    write(bytes) {
      const ls = (pending + text.decode(bytes, { stream: true }))
        .replace(/\x1b\[[0-9;?]*[A-Za-z]|\r/g, "")
        .split("\n");
      pending = ls.pop();
      for (const l of ls) if (l.trim()) onLine(l);
    },
  });
}

function guestOutput(browser) {
  return lines((l) => {
    guest(l);
    const message = browser.console?.(l);
    if (message) {
      parent.postMessage({ type: "console", browser: browser.id, ...message }, location.origin);
    }
  });
}

const STARTUP_WARM_MAX_BYTES = 16 * 2 ** 20;

function startupPaths(manifest, browser) {
  const urgent = new Set(manifest.roots);
  for (const root of manifest.roots) {
    for (const ref of manifest.paths[root]?.references ?? []) {
      const name = ref.slice(33);
      if (browser.startupReferences?.some((pkg) => name.startsWith(`${pkg}-`))) urgent.add(ref);
    }
  }
  const warm = new Set();
  for (const base of urgent) {
    for (const ref of manifest.paths[base]?.references ?? []) {
      if (urgent.has(ref)) continue;
      const size = manifest.paths[ref]?.fileSize ?? Infinity;
      if (size <= STARTUP_WARM_MAX_BYTES) warm.add(ref);
    }
  }
  const warmSorted = [...warm].sort(
    (a, b) => (manifest.paths[a]?.fileSize ?? 0) - (manifest.paths[b]?.fileSize ?? 0),
  );
  return { urgent: [...urgent], warm: warmSorted };
}

const USAGE_SCRIPT = `while :; do
  read -r l < /proc/stat; echo "$l"
  while read -r k v _; do case $k in MemTotal:|MemAvailable:) echo "$k $v";; esac; done < /proc/meminfo
  echo end; sleep 2
done`;

async function reportUsage(vm, browser) {
  const proc = await vm.spawn("/bin/sh", ["-c", USAGE_SCRIPT]);
  const now = { busy: 0, total: 0, memTotal: 0, memAvailable: 0 };
  let last;
  return proc.output.pipeTo(
    lines((l) => {
      const [key, ...values] = l.trim().split(/\s+/);
      if (key === "cpu") {
        const n = values.map(Number);
        now.total = n.reduce((a, b) => a + b, 0);
        now.busy = now.total - n[3] - (n[4] ?? 0);
      } else if (key === "MemTotal:") {
        now.memTotal = Number(values[0]) * 1024;
      } else if (key === "MemAvailable:") {
        now.memAvailable = Number(values[0]) * 1024;
      } else if (key === "end") {
        const stats = vm.stats();
        const sample = {
          busy: now.busy,
          total: now.total,
          rx: stats.net?.rx ?? 0,
          tx: stats.net?.tx ?? 0,
          at: performance.now(),
        };
        if (last && sample.total > last.total) {
          const seconds = (sample.at - last.at) / 1000;
          parent.postMessage(
            {
              type: "usage",
              browser: browser.id,
              cpu: (sample.busy - last.busy) / (sample.total - last.total),
              cpus: stats.cpus ?? 1,
              memUsed: now.memTotal - now.memAvailable,
              memTotal: now.memTotal,
              rx: (sample.rx - last.rx) / seconds,
              tx: (sample.tx - last.tx) / seconds,
            },
            location.origin,
          );
        }
        last = sample;
      }
    }),
  );
}

async function run(vm, script, what, opts = {}) {
  const r = await vm.exec("/bin/sh", ["-c", script], opts);
  if (r.exitCode !== 0) throw new Error(`${what}: ${r.stderr.trim() || `exit ${r.exitCode}`}`);
}

function systemFiles(vm, store) {
  const fonts = `<?xml version="1.0"?><!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd"><fontconfig>
<dir>${store.dejavu_fonts}/share/fonts</dir><cachedir>/tmp/fontconfig</cachedir>
<alias><family>sans-serif</family><prefer><family>DejaVu Sans</family></prefer></alias>
<alias><family>serif</family><prefer><family>DejaVu Serif</family></prefer></alias>
<alias><family>monospace</family><prefer><family>DejaVu Sans Mono</family></prefer></alias>
</fontconfig>
`;
  return run(
    vm,
    [
      "tr -d - < /proc/sys/kernel/random/uuid > /etc/machine-id",
      "mkdir -p /etc/ssl/certs /etc/fonts /root",
      `ln -sf ${store.cacert}/etc/ssl/certs/ca-bundle.crt /etc/ssl/certs/ca-certificates.crt`,
      "cat > /etc/fonts/fonts.conf",
    ].join(" && "),
    "system files",
    { input: fonts },
  );
}

let wantUrl = url;
let wantMobile = mobile;
let wantVisible = true;
let visibilityChanged;
let changed;

addEventListener("message", ({ source, origin, data }) => {
  if (source !== parent || origin !== location.origin || !data || typeof data !== "object") return;
  if (data.type === "visibility" && typeof data.visible === "boolean") {
    wantVisible = data.visible;
    visibilityChanged?.();
    return;
  }
  if (data.type === "mobile" && typeof data.on === "boolean") {
    wantMobile = data.on;
    changed?.();
    return;
  }
  if (data.type === "navigate" && typeof data.url === "string") {
    wantUrl = data.url;
    changed?.();
  }
});

async function main() {
  const browser = BROWSERS.find((b) => b.id === params.get("browser"));
  if (!browser) throw new Error(`unknown browser "${params.get("browser")}"`);
  if (typeof BigInt !== "function") {
    throw new Error("Browser does not support BigInt (required for 64-bit Linux kernel execution)");
  }

  installWasm2MoonRuntime();

  const sdkPromise = import(new URL("../vendor/unkernel/dist/web.mjs", import.meta.url).href);
  const kernelPromise = loadWasm2MoonKernel(new URL("../vendor/wasm2moon-kernel/", import.meta.url));
  const manifestPromise = fetch(new URL(`../vendor/closures/${browser.id}.json`, import.meta.url)).then((r) => {
    if (!r.ok) throw new Error(`Failed to load closure manifest (${r.status})`);
    return r.json();
  });
  const relayPromise = fetch(new URL("../vendor/wland/wlandr", import.meta.url)).then(async (r) => {
    if (!r.ok) throw new Error(`Failed to load wlandr relay (${r.status})`);
    return new Uint8Array(await r.arrayBuffer());
  });

  progress(2);
  step(`${browser.label} (${browser.engine}) → ${url}`);
  step("Wasm-less stack: wasm2moon Linux 7.x + wasm2moon wland + pure-JS fzstd");

  const closure = await manifestPromise;
  const { store: paths } = closure;
  const expected = browser.startupMiB * 2 ** 20;
  const store = new Store(closure, (e, stats) => {
    const name = e.basename.slice(33);
    if (e.type === "fetched") logLine(`✓ ${name}  ${mib(e.bytes)}`, "ok");
    else logLine(`✗ ${name}: ${e.error}`, "err");
    progress(20 + 75 * Math.min(1, stats.bytes / expected));
  });
  const { urgent: urgentPaths, warm: warmPaths } = startupPaths(closure, browser);
  for (const path of urgentPaths) store.prefetch(path, true);
  for (const path of warmPaths) store.prefetch(path, false);

  const flags = params.has("flags") ? flagLines(params.get("flags")) : browser.flags.defaults;
  const bad = flags.map((f) => flagError(browser.flags.kind, f)).find(Boolean);
  if (bad) throw new Error(`flags: ${bad}`);

  step("Loading wasm2moon Async Split-ESM Linux 7.x kernel (zero unkernel.wasm, no JSPI)");
  const [sdk, kernel] = await Promise.all([sdkPromise, kernelPromise]);

  step(`Booting Linux 7.x (${memoryMiB} MiB RAM) via wasm2moon`);
  const net = new sdk.NetStack(sdk.wispBackend(relays));
  const booted = await sdk.createKernel({
    kernel,
    memoryMiB,
    memoryFallbackMiB: [1024, 512, 384, 256],
    shm: true,
    worker: false,
    jit: false,
    net,
    log: guest,
  });

  const target = URL.canParse?.(url) ? new URL(url) : null;
  const networkReady =
    target && ["http:", "https:"].includes(target.protocol)
      ? booted.exec("/bin/sh", ["-c", 'wget -q --spider -T 20 "$1"', "sh", `${target.origin}/`]).catch(() => {})
      : Promise.resolve();
  booted.exited.then(({ kind, reason, error }) => {
    stopBootWatch();
    fail(`The VM stopped: ${kind}${reason ? ` (${reason})` : ""}`, error);
  });
  progress(10);

  step("Mounting /nix/store from cache.nixos.org");
  await run(booted, "mkdir -p /nix/store", "mkdir /nix/store");
  await booted.mount("/nix/store", store, { readOnly: true, requestTimeout: 0 });

  let firstWindowShown = false;
  let stopBootWatch = () => {};
  const desktop = document.getElementById("desktop");
  desktop.classList.toggle("phone", mobile);
  const desktopReady = attachDesktop(
    booted,
    desktop,
    () => {
      firstWindowShown = true;
      stopBootWatch();
      progress(100);
      step(`${browser.label} is up`);
      parent.postMessage({ type: "ready", browser: browser.id }, location.origin);
      reportUsage(booted, browser).catch((err) => console.warn(`resource usage: ${err?.message ?? err}`));
      setTimeout(() => {
        bootEl.hidden = !bootEl.classList.contains("error");
      }, 400);
    },
    guest,
    { webgl: "auto", scale: hidpi ? undefined : 1, visible: () => wantVisible },
  );
  void desktopReady.then((display) => {
    visibilityChanged = () => {
      for (const win of display?.windows() ?? []) win.setVisible(wantVisible);
    };
    visibilityChanged();
  });

  step("Starting Wayland relay (wlandr) + wasm2moon wland compositor");
  await Promise.all([startRelay(booted, await relayPromise), systemFiles(booted, paths)]);
  progress(15);

  const launchFor = (at, phone) => browser.launch(at, paths, { mobile: phone, flags });

  let current;
  function adopt(proc) {
    current = proc;
    proc.output.pipeTo(guestOutput(browser));
    proc.ended.then((end) => {
      if (current === proc) fail(`${browser.label} exited (${JSON.stringify(end)})`);
    });
  }

  async function start(at, phone) {
    const launch = launchFor(at, phone);
    const env = {
      PATH: "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
      HOME: "/root",
      LANG: "C.UTF-8",
      TERM: "xterm-256color",
      FONTCONFIG_FILE: "/etc/fonts/fonts.conf",
      SSL_CERT_FILE: `${paths.cacert}/etc/ssl/certs/ca-bundle.crt`,
      ...sessionEnv,
      ...launch.env,
    };
    if (launch.setup) await run(booted, launch.setup, "browser setup", { env });
    adopt(await booted.spawn(launch.program, launch.args, { env, cols: 160, rows: 50 }));
  }

  async function stop() {
    const proc = current;
    current = undefined;
    if (!proc) return;
    await booted.exec("/bin/sh", [
      "-c",
      `kill -s TERM -- -${proc.pid}
for i in 1 2 3 4 5 6 7 8 9 10; do kill -s 0 -- -${proc.pid} 2>/dev/null || exit 0; sleep 1; done
kill -s KILL -- -${proc.pid}`,
    ]);
    await proc.ended.catch(() => {});
  }

  step("Warming Wisp internet relay in background");
  void networkReady.then(() => guest("[net] Wisp relay probe finished"));

  let now = {
    url: browser.remote && mobile ? "about:blank" : url,
    mobile: browser.remote ? false : mobile,
  };
  progress(20);
  step(`Starting ${browser.label}; packages download lazily from cache.nixos.org`);
  await start(now.url, now.mobile);

  let lastRelayLog = "";
  let bootWatchProbing = false;
  const bootWatchTimer = setInterval(async () => {
    if (firstWindowShown || bootEl.classList.contains("error")) {
      stopBootWatch();
      return;
    }
    if (bootWatchProbing) return;
    bootWatchProbing = true;
    try {
      const pid = current?.pid;
      const probe = await booted.exec("/bin/sh", [
        "-c",
        `if [ -n "$1" ] && [ -r "/proc/$1/stat" ]; then
          read -r _ _ st _ _ _ _ _ _ _ _ _ _ ut kt _ < "/proc/$1/stat"
          echo "PROC:$1:$st:$((ut + kt))"
        else
          echo "PROC:none"
        fi
        if [ -s /run/user/0/wlandr.log ]; then
          echo "WLANDR_START"
          tail -n 5 /run/user/0/wlandr.log
        fi`,
        "sh",
        pid ? String(pid) : "",
      ]);
      if (firstWindowShown || bootEl.classList.contains("error")) return;
      const out = (probe.stdout || "").trim();
      const [procLine = "", ...rest] = out.split("\n");
      const markerIdx = rest.indexOf("WLANDR_START");
      if (procLine.startsWith("PROC:")) {
        const [, pId, st, ticks] = procLine.split(":");
        if (pId && pId !== "none") {
          guest(`[boot-watch] ${browser.label} pid=${pId} state=${st} cpu_ticks=${ticks} (waiting for first Wayland window)`);
        } else {
          guest(`[boot-watch] ${browser.label} process not in /proc (waiting for first Wayland window)`);
        }
      }
      if (markerIdx >= 0) {
        const relayText = rest.slice(markerIdx + 1).join("\n").trim();
        if (relayText && relayText !== lastRelayLog) {
          lastRelayLog = relayText;
          for (const line of relayText.split("\n")) {
            if (line.trim()) guest(`[wlandr] ${line}`);
          }
        }
      }
    } catch {
      // ignore transient probe errors while VM is busy
    } finally {
      bootWatchProbing = false;
    }
  }, 20_000);
  stopBootWatch = () => clearInterval(bootWatchTimer);

  let control = browser.remote
    ? connectControl(booted, browser, 300_000, guest).then(
        (c) => (
          guest(`Remote control ready (${browser.remote.protocol === "cdp" ? "DevTools protocol" : "WebDriver BiDi"})`),
          c
        ),
        (err) => (guest(`No remote control: ${err?.message ?? err}`), null),
      )
    : Promise.resolve(null);

  async function apply() {
    const want = { url: wantUrl, mobile: wantMobile };
    desktop.classList.toggle("phone", want.mobile);
    if (want.url === now.url && want.mobile === now.mobile) return;
    const remote = await control;
    if (remote) {
      try {
        if (want.mobile !== now.mobile) await remote.setMobile(want.mobile, want.url === now.url);
        if (want.url !== now.url) await remote.navigate(want.url);
        now = want;
        return;
      } catch (err) {
        guest(`${browser.label}'s remote control failed (${err?.message ?? err}); restarting it instead`);
        control = Promise.resolve(null);
      }
    }
    if (JSON.stringify(launchFor(want.url, want.mobile)) !== JSON.stringify(launchFor(now.url, now.mobile))) {
      bootEl.hidden = false;
      step(`Restarting ${browser.label}`);
      await stop();
      await start(want.url, want.mobile);
    }
    now = want;
  }

  let applying = Promise.resolve();
  changed = () => {
    applying = applying.then(apply).catch((err) => fail(String(err?.message ?? err), err));
  };
  changed();
}

main().catch((err) => fail(String(err?.message ?? err), err));
