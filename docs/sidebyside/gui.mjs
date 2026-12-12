// Wayland windows from the guest, composited in the page by wland running Wasm-less
// via f4ah6o/wasm2moon (Sync Split-ESM, zero wland.wasm execution).
// Buffer source & relay flags follow michidk/sidebyside (MIT) and trynix's site/js/gui.js
// (MIT, Copyright (c) 2026 Farid Zakaria).
import { loadWasm2MoonModule } from "../aot-host.mjs";

const WAYLAND_PORT = 1023;
const HOST_CID = 2;
const RUNTIME_DIR = "/run/user/0";
const DISPLAY = "wayland-0";
const RELAY = "/usr/local/bin/wlandr";
const RELAY_LOG = `${RUNTIME_DIR}/wlandr.log`;

const wlandClientUrl = new URL("../vendor/wland/dist/client.mjs", import.meta.url);
const wlandAotDir = new URL("../vendor/wasm2moon-wland/", import.meta.url);

let wlandModulePromise = null;
let wlandClientPromise = null;

function loadWasm2MoonWland() {
  if (!wlandModulePromise) {
    wlandModulePromise = loadWasm2MoonModule(wlandAotDir).catch((err) => {
      wlandModulePromise = null;
      throw err;
    });
  }
  return wlandModulePromise;
}

export function preloadWasm2MoonWland() {
  wlandClientPromise ??= import(wlandClientUrl.href).catch((err) => {
    wlandClientPromise = null;
    throw err;
  });
  return Promise.all([wlandClientPromise, loadWasm2MoonWland()]);
}

export const sessionEnv = {
  XDG_RUNTIME_DIR: RUNTIME_DIR,
  WAYLAND_DISPLAY: DISPLAY,
  XDG_SESSION_TYPE: "wayland",
  GDK_BACKEND: "wayland",
  MOZ_ENABLE_WAYLAND: "1",
};

const sh = (vm, script, input) => vm.exec("/bin/sh", ["-c", script], { input });

export async function startRelay(vm, relayBytes) {
  const put = await sh(vm, `mkdir -p /usr/local/bin && cat > ${RELAY} && chmod 755 ${RELAY}`, relayBytes);
  if (put.exitCode !== 0) throw new Error(`could not install the relay: ${put.stderr}`);
  const started = await sh(
    vm,
    [
      `mkdir -p -m 700 ${RUNTIME_DIR}`,
      `XDG_RUNTIME_DIR=${RUNTIME_DIR} setsid ${RELAY} --link vsock:${HOST_CID}:${WAYLAND_PORT} --buffers kwshm --link-on-demand --display ${DISPLAY} --xwayland off < /dev/null > ${RELAY_LOG} 2>&1 &`,
      `for i in $(seq 100); do [ -S ${RUNTIME_DIR}/${DISPLAY} ] && exit 0; sleep 0.1; done; cat ${RELAY_LOG} >&2; exit 1`,
    ].join("\n"),
  );
  if (started.exitCode !== 0) throw new Error(`the relay did not start: ${started.stderr.trim()}`);
}

function kwshmSource(shm) {
  const again = (err) => err?.code === "EAGAIN";
  const readv = (file, reads) => {
    if (file.inPlace) {
      try {
        for (const r of reads) file.readSync(r.offset, r.dst.length, r.dst);
        return;
      } catch (err) {
        if (!again(err)) throw err;
      }
    }
    return Promise.all(reads.map(async (r) => r.dst.set(await file.read(r.offset, r.dst.length)))).then(() => {});
  };
  return {
    async open(handle) {
      if (handle.kind !== "kwshm") {
        throw new Error(`a ${handle.kind} buffer; the relay must run with --buffers kwshm`);
      }
      const file = await shm.openId(handle.id);
      if (file.size !== handle.size) {
        file.close();
        throw new Error(`kwshm ${handle.id} is ${file.size} bytes, the relay says ${handle.size}`);
      }
      return file;
    },
    close: (file) => void file.close(),
    view(file, offset, length) {
      if (!file.inPlace) return null;
      try {
        return file.views(offset, length);
      } catch (err) {
        if (again(err)) return null;
        throw err;
      }
    },
    readv,
    read: (file, offset, dst) => readv(file, [{ offset, dst }]),
  };
}

export function attachDesktop(vm, container, onWindowShown, log, options = {}) {
  if (!vm.vsock || !vm.shm) throw new Error("the kernel has no vsock or kwshm");
  const listener = vm.vsock.listen(WAYLAND_PORT);
  const wlandAssets = preloadWasm2MoonWland();
  return (async () => {
    const first = await listener.accept();
    if (!first) return;
    log(`Wayland relay connected to host compositor (vsock:${WAYLAND_PORT})`);
    const initial = first;
    async function* connections() {
      yield initial;
      for (let next = await listener.accept(); next; next = await listener.accept()) yield next;
    }
    const link = Object.assign(connections(), { close: () => listener.close() });
    const [wland, wlandMod] = await wlandAssets;
    log("Initializing wasm2moon wland compositor...");
    const maximized = new WeakSet();
    let shown = false;
    let lastWindowCount = -1;
    let desktop = null;
    const { visible, ...displayOptions } = options;
    desktop = await wland.createWland({
      container,
      wasm: wlandMod,
      link: wland.createStreamLink(link),
      buffers: kwshmSource(vm.shm),
      webgl: "auto",
      ...displayOptions,
      onWindowsChange() {
        for (const w of desktop?.windows() ?? []) {
          if (!maximized.has(w)) {
            maximized.add(w);
            w.setMaximized(true);
            w.setVisible(visible?.() ?? true);
          }
        }
        const count = desktop?.windows().length ?? 0;
        if (count !== lastWindowCount) {
          lastWindowCount = count;
          log(`Wayland windows: ${count}`);
        }
        const any = count > 0;
        if (any && !shown) onWindowShown();
        shown = any;
      },
      onEvent(e) {
        if (e.type === "error") log(`wland error: ${e.detail}`);
        if (e.type === "disconnect") log(`wland disconnected${e.detail ? `: ${e.detail}` : ""}`);
        if (e.type === "log" && /^(webgl probe|headless browser)/.test(e.line)) log(e.line);
      },
    });
    log(`Desktop presentation: ${desktop.view.webgl ? "WebGL" : "Canvas 2D"} (wland via wasm2moon Sync Split-ESM, zero .wasm)`);
    return desktop;
  })().catch((err) => log(`the compositor did not start: ${err?.stack || err?.message || err}`));
}
