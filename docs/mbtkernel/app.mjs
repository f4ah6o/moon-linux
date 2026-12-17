/**
 * mbtkernel on wasm2moon unkernel — Browser Playground & Live Comparison
 *
 * Runs the upstream bobzhang/mbtkernel MoonBit workflow (zero-distro Linux +
 * unmodified Rust `moon` CLI + MoonBit core stdlib) on top of moon-linux's
 * Wasm-less `wasm2moon` Split-ESM Linux kernel (zero kernel WebAssembly API,
 * zero JSPI).
 *
 * Assets (runtime-base.tar.gz, core-bundle.tar.gz, moonc.wasm, moonc-aarch64.gz)
 * are fetched on demand from https://bobzhang.github.io/mbtkernel/assets/
 * without duplicating upstream binaries into this repository.
 */

import { installWasm2MoonRuntime, loadWasm2MoonKernel } from "../aot-host.mjs";
import { buildTar, extractTarGzToMemoryFs, gunzip } from "./tar.mjs";
import {
  MountRouter,
  compileMooncModule,
  detectWasmGcSupport,
  runMooncWasm,
  runMoonrunHost,
  runNodeHost,
} from "./moonc-host.mjs";
import { PROJECTS } from "./projects.mjs";

const ASSET_BASE = "https://bobzhang.github.io/mbtkernel/assets/";

// State
let currentProjectId = "hello";
let currentFiles = { ...PROJECTS[currentProjectId].files };
let activeFile = "cmd/main/main.mbt";
let currentMode = detectWasmGcSupport() ? "hybrid" : "wasmless"; // "hybrid" (Mode B) | "wasmless" (Mode C)

let vm = null;
let sdk = null;
let workFs = null;
let coreFs = null;
let tmpFs = null;
let runtimeFs = null;
let router = null;
let mooncModule = null;
let nativeMooncLoaded = false;
let busy = false;
let lastRunMooncStats = { ms: 0, count: 0 };
const dirtyEditorFiles = new Set();

// DOM refs
const elBtnBoot = document.getElementById("btn-boot");
const elBtnCompare = document.getElementById("btn-compare");
const elBtnClear = document.getElementById("btn-clear");
const elStatus = document.getElementById("status-text");
const elModeSelect = document.getElementById("mode-select");
const elProjectSelect = document.getElementById("project-select");
const elFileTabs = document.getElementById("file-tabs");
const elEditor = document.getElementById("code-editor");
const elTerminal = document.getElementById("terminal");
const elShellForm = document.getElementById("shell-form");
const elShellInput = document.getElementById("shell-input");
const elCmdButtons = document.querySelectorAll("#cmd-buttons [data-cmd]");
const elCompareBox = document.getElementById("compare-box");
const elCompareMeta = document.getElementById("compare-meta");
const elCompareBody = document.getElementById("compare-body");
const elBadgeWasmGc = document.getElementById("b-wasmgc");
const elBadgeMode = document.getElementById("b-mode");

function setStatus(text, isError = false) {
  elStatus.textContent = text;
  elStatus.style.color = isError ? "var(--red)" : "var(--green)";
}

function appendTerm(text, cls = "") {
  const span = document.createElement("span");
  if (cls) span.className = cls;
  span.textContent = text;
  elTerminal.appendChild(span);
  elTerminal.scrollTop = elTerminal.scrollHeight;
}

function setControlsEnabled(enabled) {
  for (const btn of elCmdButtons) btn.disabled = !enabled;
  elBtnCompare.disabled = !enabled;
  elShellInput.disabled = !enabled;
}

function updateModeBadge() {
  if (currentMode === "hybrid") {
    elBadgeMode.textContent = "Mode B: Kernel unwasm + moonc.wasm";
    elBadgeMode.className = "badge purple";
  } else {
    elBadgeMode.textContent = "Mode C: 100% Wasm-less (Zero WebAssembly)";
    elBadgeMode.className = "badge ok";
  }
}

function renderFileTabs() {
  elFileTabs.innerHTML = "";
  const names = Object.keys(currentFiles);
  if (!names.includes(activeFile)) activeFile = names[0];
  for (const name of names) {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = "file-tab" + (name === activeFile ? " active" : "");
    btn.textContent = name;
    btn.addEventListener("click", () => {
      activeFile = name;
      renderFileTabs();
      elEditor.value = currentFiles[activeFile] ?? "";
    });
    elFileTabs.appendChild(btn);
  }
  elEditor.value = currentFiles[activeFile] ?? "";
}

async function fetchBytesWithProgress(url, label) {
  const res = await fetch(url);
  if (!res.ok) throw new Error(`HTTP ${res.status} fetching ${url}`);
  const total = Number(res.headers.get("content-length") || 0);
  if (!res.body) return new Uint8Array(await res.arrayBuffer());
  const reader = res.body.getReader();
  const chunks = [];
  let received = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    chunks.push(value);
    received += value.length;
    const mb = (received / 1048576).toFixed(1);
    const pct = total ? ` (${Math.round((received / total) * 100)}%)` : "";
    setStatus(`Downloading ${label}: ${mb} MB${pct}...`);
  }
  const out = new Uint8Array(received);
  let off = 0;
  for (const c of chunks) {
    out.set(c, off);
    off += c.length;
  }
  return out;
}

async function syncDirtyFilesToGuest() {
  if (!vm || dirtyEditorFiles.size === 0) return;
  const entries = [];
  for (const rel of dirtyEditorFiles) {
    entries.push({ path: `work/${rel}`, data: currentFiles[rel] ?? "" });
  }
  await vm.exec("tar", ["-xf", "-", "-C", "/"], { input: buildTar(entries) });
  dirtyEditorFiles.clear();
}

async function loadProjectIntoGuest(projectId) {
  currentProjectId = projectId;
  currentFiles = { ...PROJECTS[projectId].files };
  activeFile = currentFiles["cmd/main/main.mbt"] ? "cmd/main/main.mbt" : Object.keys(currentFiles)[0];
  dirtyEditorFiles.clear();
  renderFileTabs();

  if (!vm) return;
  const entries = Object.entries(currentFiles).map(([rel, data]) => ({
    path: `work/${rel}`,
    data,
  }));
  await vm.exec("sh", ["-c", "rm -rf /work/* /work/.[!.]*"]);
  await vm.exec("tar", ["-xf", "-", "-C", "/"], { input: buildTar(entries) });
  appendTerm(`\n# Switched workspace to ${PROJECTS[projectId].name}\n`, "dim-line");
}

function getEnvForMode(mode) {
  return {
    PATH: "/root/.moon/bin:/run/kw/bin:/usr/bin:/bin",
    MOON_HOME: "/root/.moon",
    MOONC_OVERRIDE: mode === "hybrid" ? "/root/.moon/bin/moonc-wasm" : "/root/.moon/bin/moonc-native",
    MOONRUN_OVERRIDE: "/run/kw/bin/moonrun",
    TMPDIR: "/mnt/tmp",
  };
}

async function ensureMooncWasmLoaded() {
  if (mooncModule) return;
  if (!detectWasmGcSupport()) {
    throw new Error("このブラウザでは Wasm-GC が利用できないため Mode B (moonc.wasm) は実行できません。Mode C（完全 Wasm ゼロ）をご利用ください。");
  }
  const t0 = performance.now();
  setStatus("Downloading moonc.wasm (Wasm-GC) from bobzhang.github.io/mbtkernel...");
  const res = await fetch(`${ASSET_BASE}moonc.wasm`);
  if (!res.ok) throw new Error(`HTTP ${res.status} fetching moonc.wasm`);
  mooncModule = await compileMooncModule(res);
  appendTerm(`# Compiled host moonc.wasm (Wasm-GC) in ${Math.round(performance.now() - t0)} ms\n`, "meta-line");
}

async function ensureNativeMooncLoaded() {
  if (nativeMooncLoaded) return;
  const t0 = performance.now();
  const gz = await fetchBytesWithProgress(`${ASSET_BASE}moonc-aarch64.gz`, "native aarch64 moonc");
  setStatus("Decompressing native aarch64 moonc (26 MB ELF)...");
  const raw = await gunzip(gz);
  runtimeFs.writeFile("/bin/moonc-native", raw, { mode: 0o755 });
  await vm.exec("sh", [
    "-c",
    "cp /mnt/runtime/bin/moonc-native /root/.moon/bin/moonc-native && chmod +x /root/.moon/bin/moonc-native",
  ]);
  nativeMooncLoaded = true;
  appendTerm(
    `# Loaded guest aarch64 moonc ELF (${(raw.length / 1048576).toFixed(1)} MB) in ${Math.round(performance.now() - t0)} ms\n`,
    "meta-line",
  );
}

async function bootKernel() {
  if (vm || busy) return;
  busy = true;
  elBtnBoot.disabled = true;
  const tTotal = performance.now();

  try {
    installWasm2MoonRuntime();
    setStatus("Loading wasm2moon Split-ESM Linux kernel (zero .wasm, no JSPI)...");

    const [loadedSdk, kernelMod, runtimeGz, coreGz] = await Promise.all([
      import("../vendor/unkernel/dist/web.mjs"),
      loadWasm2MoonKernel(new URL("../vendor/wasm2moon-kernel/", import.meta.url)),
      fetchBytesWithProgress(`${ASSET_BASE}runtime-base.tar.gz`, "Rust moon + glibc"),
      fetchBytesWithProgress(`${ASSET_BASE}core-bundle.tar.gz`, "MoonBit core stdlib"),
    ]);
    sdk = loadedSdk;

    if (currentMode === "hybrid") {
      if (detectWasmGcSupport()) {
        await ensureMooncWasmLoaded();
      } else {
        currentMode = "wasmless";
        elModeSelect.value = "wasmless";
        updateModeBadge();
        appendTerm("# Wasm-GC unavailable — switched automatically to Mode C (100% Wasm-less)\n", "meta-line");
      }
    }

    setStatus("Unpacking virtual filesystems (MemoryFs)...");
    runtimeFs = new sdk.MemoryFs();
    coreFs = new sdk.MemoryFs();
    workFs = new sdk.MemoryFs();
    tmpFs = new sdk.MemoryFs();

    await extractTarGzToMemoryFs(runtimeGz, runtimeFs);
    await extractTarGzToMemoryFs(coreGz, coreFs);
    for (const [rel, content] of Object.entries(currentFiles)) {
      workFs.writeFile("/" + rel, content);
    }

    router = new MountRouter({
      "/work": workFs,
      "/root/.moon/lib/core": coreFs,
      "/mnt/tmp": tmpFs,
    });

    setStatus("Booting Linux kernel via wasm2moon Split-ESM (zero WebAssembly API)...");
    const tBoot = performance.now();
    vm = await sdk.createKernel({
      kernel: kernelMod,
      memoryMiB: 512,
      shm: true,
      worker: false,
      jit: false,
      mounts: {
        "/mnt/runtime": runtimeFs,
        "/root/.moon/lib/core": coreFs,
        "/work": workFs,
        "/mnt/tmp": tmpFs,
      },
      commands: {
        moonc_bridge: async (ctx) => {
          await ensureMooncWasmLoaded();
          const [id, ...realArgs] = ctx.args;
          const res = await runMooncWasm(mooncModule, {
            args: realArgs,
            cwd: ctx.cwd,
            env: ctx.env,
            router,
            captureWrites: true,
          });
          lastRunMooncStats.ms += res.durationMs;
          lastRunMooncStats.count += 1;

          const entries = [];
          for (const [absPath, data] of res.writtenFiles.entries()) {
            entries.push({ path: absPath.replace(/^\/+/, ""), data });
          }
          entries.push({ path: `tmp/mc_${id}.out`, data: res.stdout });
          entries.push({ path: `tmp/mc_${id}.err`, data: res.stderr });
          entries.push({ path: `tmp/mc_${id}.rc`, data: String(res.exitCode) });

          const w = ctx.stdout.getWriter();
          await w.write(buildTar(entries));
          w.releaseLock();
          return 0;
        },
        moonrun: async (ctx) => {
          const res = await runMoonrunHost({ args: [...ctx.args], cwd: ctx.cwd, router });
          if (res.stdout) {
            const w = ctx.stdout.getWriter();
            await w.write(res.stdout);
            w.releaseLock();
          }
          if (res.stderr) {
            const w = ctx.stderr.getWriter();
            await w.write(res.stderr);
            w.releaseLock();
          }
          return res.exitCode;
        },
        node: async (ctx) => {
          const res = await runNodeHost({
            args: [...ctx.args],
            cwd: ctx.cwd,
            env: ctx.env,
            router,
          });
          if (res.stdout) {
            const w = ctx.stdout.getWriter();
            await w.write(res.stdout);
            w.releaseLock();
          }
          if (res.stderr) {
            const w = ctx.stderr.getWriter();
            await w.write(res.stderr);
            w.releaseLock();
          }
          return res.exitCode;
        },
      },
    });
    const bootMs = Math.round(performance.now() - tBoot);

    setStatus("Wiring zero-distro glibc + Rust moon inside wasm2moon Linux...");
    await vm.exec("sh", [
      "-c",
      `
      mkdir -p /lib/aarch64-linux-gnu /root/.moon/bin
      for f in ld-linux-aarch64.so.1 libc.so.6 libm.so.6 libgcc_s.so.1 libdl.so.2 libpthread.so.0; do
        ln -sf /mnt/runtime/glibc/$f /lib/$f
        ln -sf /mnt/runtime/glibc/$f /lib/aarch64-linux-gnu/$f
      done
      cp /mnt/runtime/bin/moon /root/.moon/bin/moon
      chmod +x /root/.moon/bin/moon
      cat << 'EOF' > /root/.moon/bin/moonc-wasm
#!/bin/sh
id=$$
/run/kw/bin/moonc_bridge "$id" "$@" | tar -xf - -C /
[ -s "/tmp/mc_$id.out" ] && cat "/tmp/mc_$id.out"
[ -s "/tmp/mc_$id.err" ] && cat "/tmp/mc_$id.err" >&2
rc=$(cat "/tmp/mc_$id.rc" 2>/dev/null || echo 1)
rm -f "/tmp/mc_$id.out" "/tmp/mc_$id.err" "/tmp/mc_$id.rc"
exit "$rc"
EOF
      chmod +x /root/.moon/bin/moonc-wasm
      ln -sf /root/.moon/bin/moonc-wasm /root/.moon/bin/moonc
      `,
    ]);

    if (currentMode === "wasmless") {
      await ensureNativeMooncLoaded();
    }

    const totalSec = ((performance.now() - tTotal) / 1000).toFixed(1);
    setStatus(`Ready — wasm2moon Linux booted in ${bootMs} ms (setup ${totalSec} s)`);
    elBtnBoot.textContent = "Kernel Running ✓";
    setControlsEnabled(true);

    appendTerm(
      `# wasm2moon Split-ESM Linux booted in ${bootMs} ms (zero kernel WebAssembly API, no JSPI)\n`,
      "meta-line",
    );
    await runGuestCommand("moon version --all", { mode: currentMode });
  } catch (err) {
    setStatus(`Boot failed: ${err?.message || err}`, true);
    appendTerm(`ERROR: ${err?.stack || err}\n`, "err-line");
    elBtnBoot.disabled = false;
  } finally {
    busy = false;
  }
}

async function runGuestCommand(cmd, { mode = currentMode, clearBuild = false } = {}) {
  if (!vm) return null;
  if (mode === "hybrid") {
    await ensureMooncWasmLoaded();
  } else {
    await ensureNativeMooncLoaded();
  }
  await syncDirtyFilesToGuest();
  if (clearBuild) {
    await vm.exec("sh", ["-c", "rm -rf /work/_build"]);
  }

  lastRunMooncStats = { ms: 0, count: 0 };
  const label = mode === "hybrid" ? "Mode B: moonc.wasm" : "Mode C: aarch64 moonc";
  appendTerm(`\n$ [${label}] ${cmd}\n`, "cmd-line");
  setStatus(`Running (${label}): ${cmd}...`);

  const t0 = performance.now();
  const r = await vm.exec("sh", ["-c", `cd /work && ${cmd}`], { env: getEnvForMode(mode) });
  const wallMs = Math.round(performance.now() - t0);

  if (r.stdout) appendTerm(r.stdout);
  if (r.stderr) appendTerm(r.stderr, r.exitCode === 0 ? "dim-line" : "err-line");

  const detail =
    mode === "hybrid" && lastRunMooncStats.count > 0
      ? ` (${lastRunMooncStats.count} moonc.wasm calls = ${Math.round(lastRunMooncStats.ms)} ms)`
      : "";
  appendTerm(`→ exit ${r.exitCode} in ${wallMs} ms${detail}\n`, r.exitCode === 0 ? "meta-line" : "err-line");

  setStatus(`Ready (${label}) · last: ${wallMs} ms (exit ${r.exitCode})`);
  return {
    wallMs,
    exitCode: r.exitCode,
    mooncMs: Math.round(lastRunMooncStats.ms),
    mooncCount: lastRunMooncStats.count,
  };
}

async function runLiveComparison() {
  if (!vm || busy) return;
  busy = true;
  setControlsEnabled(false);
  elCompareBox.hidden = false;
  elCompareMeta.textContent = `${PROJECTS[currentProjectId].name} · 計測中...`;
  elCompareBody.innerHTML = `<tr><td colspan="4" style="color:var(--muted);">Mode B と Mode C を順番に計測しています...</td></tr>`;

  try {
    await ensureMooncWasmLoaded();
    await ensureNativeMooncLoaded();

    const tasks = [
      { label: "moon build --target js (cold)", cmd: "moon build --target js", clear: true },
      { label: "moon run cmd/main --target js", cmd: "moon run cmd/main --target js", clear: false },
      { label: "moon test --target js (cold)", cmd: "moon test --target js", clear: true },
    ];

    const rows = [];
    for (const task of tasks) {
      const b = await runGuestCommand(task.cmd, { mode: "hybrid", clearBuild: task.clear });
      const c = await runGuestCommand(task.cmd, { mode: "wasmless", clearBuild: task.clear });
      rows.push({ ...task, b, c });
    }

    elCompareMeta.textContent = `${PROJECTS[currentProjectId].name} · このブラウザで実測`;
    elCompareBody.innerHTML = rows
      .map((r) => {
        const ratio = (r.c.wallMs / Math.max(1, r.b.wallMs)).toFixed(2);
        const bText = `${r.b.wallMs} ms${r.b.exitCode !== 0 ? ` (exit ${r.b.exitCode})` : ""}`;
        const cText = `${r.c.wallMs} ms${r.c.exitCode !== 0 ? ` (exit ${r.c.exitCode})` : ""}`;
        return `<tr>
          <td><code>${r.label}</code></td>
          <td class="num">${bText}</td>
          <td class="num">${cText}</td>
          <td class="num"><strong>${ratio}×</strong></td>
        </tr>`;
      })
      .join("");
  } catch (err) {
    elCompareMeta.textContent = "比較エラー";
    elCompareBody.innerHTML = `<tr><td colspan="4" style="color:var(--red);">${err?.message || err}</td></tr>`;
    appendTerm(`Comparison error: ${err?.message || err}\n`, "err-line");
  } finally {
    busy = false;
    setControlsEnabled(true);
  }
}

// Event bindings
elBtnBoot.addEventListener("click", bootKernel);
elBtnCompare.addEventListener("click", runLiveComparison);
elBtnClear.addEventListener("click", () => {
  elTerminal.textContent = "";
});

elModeSelect.value = currentMode;
updateModeBadge();
elModeSelect.addEventListener("change", () => {
  currentMode = elModeSelect.value;
  updateModeBadge();
  appendTerm(`\n# Active mode: ${currentMode === "hybrid" ? "Mode B (Kernel unwasm + moonc.wasm)" : "Mode C (100% Wasm-less: guest aarch64 moonc + --target js)"}\n`, "meta-line");
});

elProjectSelect.addEventListener("change", async () => {
  if (busy) return;
  busy = true;
  setControlsEnabled(false);
  try {
    await loadProjectIntoGuest(elProjectSelect.value);
  } finally {
    busy = false;
    if (vm) setControlsEnabled(true);
  }
});

elEditor.addEventListener("input", () => {
  currentFiles[activeFile] = elEditor.value;
  dirtyEditorFiles.add(activeFile);
});

for (const btn of elCmdButtons) {
  btn.addEventListener("click", async () => {
    if (!vm || busy) return;
    busy = true;
    setControlsEnabled(false);
    try {
      await runGuestCommand(btn.dataset.cmd, { clearBuild: btn.dataset.clear === "1" });
    } catch (err) {
      appendTerm(`ERROR: ${err?.message || err}\n`, "err-line");
    } finally {
      busy = false;
      setControlsEnabled(true);
    }
  });
}

elShellForm.addEventListener("submit", async (e) => {
  e.preventDefault();
  const cmd = elShellInput.value.trim();
  if (!cmd || !vm || busy) return;
  elShellInput.value = "";
  busy = true;
  setControlsEnabled(false);
  try {
    await runGuestCommand(cmd);
  } catch (err) {
    appendTerm(`ERROR: ${err?.message || err}\n`, "err-line");
  } finally {
    busy = false;
    setControlsEnabled(true);
  }
});

// Initial capability badges
const hasGc = detectWasmGcSupport();
elBadgeWasmGc.textContent = hasGc ? "Wasm-GC: OK (Mode B 可)" : "Wasm-GC: N/A (Mode C のみ)";
elBadgeWasmGc.className = hasGc ? "badge blue" : "badge warn";
renderFileTabs();
setControlsEnabled(false);
appendTerm(
  "# 「wasm2moon Linux を起動」を押すと、Wasm API ゼロの Split-ESM カーネル上で mbtkernel ワークフローを起動します。\n" +
    "# アセットは bobzhang.github.io/mbtkernel/assets/ からオンデマンド取得されます。\n",
  "dim-line",
);
