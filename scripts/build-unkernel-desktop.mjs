import { execFileSync } from "node:child_process";
import { cp, mkdir, mkdtemp, readdir, readFile, rm, stat, utimes, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

export const DEFAULT_BASE_PATH = "/moon-linux/unkernel/";

export function normalizeBase(base = DEFAULT_BASE_PATH) {
  const trimmed = String(base || "/").trim();
  const withLead = trimmed.startsWith("/") ? trimmed : `/${trimmed}`;
  return withLead.endsWith("/") ? withLead : `${withLead}/`;
}

export function resolveWasm2MoonKernelUrl(basePath = DEFAULT_BASE_PATH) {
  const base = normalizeBase(basePath);
  return new URL("../vendor/wasm2moon-kernel/", `https://example.invalid${base}`).pathname;
}

export function resolveWasm2MoonKernelSmpUrl(basePath = DEFAULT_BASE_PATH) {
  const base = normalizeBase(basePath);
  return new URL("../vendor/wasm2moon-kernel-smp/", `https://example.invalid${base}`).pathname;
}

export function resolveWasm2MoonWlandUrl(basePath = DEFAULT_BASE_PATH) {
  const base = normalizeBase(basePath);
  return new URL("../vendor/wasm2moon-wland/", `https://example.invalid${base}`).pathname;
}

export function resolveWasm2MoonVirglUrl(basePath = DEFAULT_BASE_PATH) {
  const base = normalizeBase(basePath);
  return new URL("../vendor/wasm2moon-virgl/", `https://example.invalid${base}`).pathname;
}

export function resolveWasm2MoonKwvkNagaUrl(basePath = DEFAULT_BASE_PATH) {
  const base = normalizeBase(basePath);
  return new URL("../vendor/wasm2moon-kwvk-naga/", `https://example.invalid${base}`).pathname;
}

function escapeRegExp(s) {
  return s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

function replaceOnce(src, target, replacement, label) {
  if (!src.includes(target)) {
    throw new Error(`[build-unkernel-desktop] Expected pattern not found in ${label}: ${target}`);
  }
  return src.replace(target, replacement);
}

async function fileExists(p) {
  try {
    await stat(p);
    return true;
  } catch {
    return false;
  }
}

export function patchKernelScript(src) {
  return replaceOnce(
    src,
    'if (!s.remote) for (const d of s.distros) d.url = `/distros/${dev ? path.basename(d.file) : servedName(d)}`;',
    'const base = (process.env.KW_BASE || "/").replace(/\\/?$/, "/");\n\t\tif (!s.remote) for (const d of s.distros) d.url = `${base}distros/${dev ? path.basename(d.file) : servedName(d)}`;',
    "web/scripts/kernel.ts",
  );
}

export function patchIndexHtml(src, { injectCoi = false } = {}) {
  let out = src;
  out = replaceOnce(
    out,
    "<title>unkernel</title>",
    "<title>unkernel (wasm2moon — Wasm-less Linux)</title>",
    "web/index.html (title)",
  );
  out = replaceOnce(
    out,
    '<meta name="description" content="A real Linux kernel, compiled to WebAssembly. It boots to a shell in less than a second.">',
    '<meta name="description" content="A real Linux kernel, AOT-transpiled via wasm2moon to Split-ESM JavaScript (zero .wasm, no JSPI).">',
    "web/index.html (description)",
  );
  out = replaceOnce(
    out,
    '<meta property="og:description" content="A real Linux kernel, compiled to WebAssembly. It boots to a shell in less than a second.">',
    '<meta property="og:description" content="A real Linux kernel, AOT-transpiled via wasm2moon to Split-ESM JavaScript (zero .wasm, no JSPI).">',
    "web/index.html (og:description)",
  );
  out = replaceOnce(
    out,
    "This page boots a Linux kernel compiled to WebAssembly, which needs JavaScript.",
    "This page boots a Linux kernel transpiled via wasm2moon to Split-ESM JavaScript, which needs JavaScript.",
    "web/index.html (noscript)",
  );
  out = replaceOnce(
    out,
    '<link rel="alternate" type="text/markdown" href="/llms.txt" title="llms.txt">',
    '<link rel="alternate" type="text/markdown" href="./llms.txt" title="llms.txt">',
    "web/index.html (llms.txt)",
  );
  out = replaceOnce(
    out,
    '<link rel="apple-touch-icon" href="/apple-touch-icon.png">',
    '<link rel="apple-touch-icon" href="./apple-touch-icon.png">',
    "web/index.html (apple-touch-icon)",
  );
  out = replaceOnce(
    out,
    '<link rel="manifest" href="/manifest.webmanifest">',
    '<link rel="manifest" href="./manifest.webmanifest">',
    "web/index.html (manifest)",
  );
  if (injectCoi && !out.includes("coi-serviceworker.js")) {
    const coiTag = '<script src="./coi-serviceworker.js"></script>';
    if (out.includes("</head>")) {
      out = out.replace("</head>", `${coiTag}\n</head>`);
    } else {
      out = `${out}\n${coiTag}\n`;
    }
  }
  return out;
}

export function patchAboutTsx(src) {
  let out = src;
  out = replaceOnce(
    out,
    '<p className="text-muted"><b className="font-semibold text-fg">unkernel</b>: Linux compiled to WebAssembly, running unmodified aarch64 user space in your browser tab.</p>',
    '<p className="text-muted"><b className="font-semibold text-fg">unkernel (wasm2moon)</b>: Linux AOT-transpiled via <A href="https://github.com/f4ah6o/wasm2moon">wasm2moon</A> to Split-ESM JavaScript (zero .wasm, no JSPI), running unmodified aarch64 user space in your browser tab.</p>',
    "web/src/components/About.tsx (description)",
  );
  out = replaceOnce(
    out,
    '<A href="/licenses.md">licenses</A>',
    '<A href={`${import.meta.env.BASE_URL}licenses.md`}>licenses</A>',
    "web/src/components/About.tsx (licenses)",
  );
  return out;
}

export function patchBootTs(src) {
  let out = src;
  out = replaceOnce(
    out,
    'hostLine(`${SGR.bold}unkernel${SGR.off} ${SGR.dim}· Linux on WebAssembly${SGR.off}\\r\\n`);',
    'hostLine(`${SGR.bold}unkernel${SGR.off} ${SGR.dim}· Linux via wasm2moon Split-ESM (Wasm-less)${SGR.off}\\r\\n`);',
    "web/src/boot.ts (banner)",
  );
  out = replaceOnce(
    out,
    '\t\t\tconst rate = `${(d.loaded / 1048576 / Math.max(ms / 1000, 0.001)).toFixed(1)} MiB/s`;\n' +
      '\t\t\tui.stage("kernel", "done", `${d.url} · ${fmtMiB(d.loaded)} · ${rate}`);\n' +
      '\t\t\tok(`Downloaded ${smp ? "unkernel-smp.wasm" : "unkernel.wasm"}, ${fmtMiB(d.loaded)}`, ms);',
    '\t\t\tui.stage("kernel", "done", `${d.url} · wasm2moon Split-ESM`);\n' +
      '\t\t\tok(`Loaded ${smp ? "wasm2moon-kernel-smp" : "wasm2moon-kernel"} (Split-ESM JS, zero .wasm)`, ms);',
    "web/src/boot.ts (kernel loaded)",
  );
  out = replaceOnce(
    out,
    '\t\t\tui.setState("booting", "Compiling");\n' +
      '\t\t\tsetLive(" .... ", `Compiling the kernel (${fmtMiB(d.loaded)} of WebAssembly)`);',
    '\t\t\tui.setState("booting", "Preparing");\n' +
      '\t\t\tsetLive(" .... ", "Preparing the wasm2moon Split-ESM kernel");',
    "web/src/boot.ts (preparing kernel)",
  );
  out = replaceOnce(
    out,
    'setLive(" .... ", `Downloading the kernel, ${fmtMiB(d.loaded)}`);',
    'setLive(" .... ", "Loading wasm2moon Split-ESM kernel (zero .wasm)");',
    "web/src/boot.ts (loading kernel)",
  );
  out = replaceOnce(
    out,
    '\t\tok("Compiled the kernel", ui.stageTime("compile"));\n' +
      '\t\tui.hostLog(`[host] kernel downloaded and compiled in ${fmtS(performance.now() - t0)}`);',
    '\t\tok("Initialized the wasm2moon kernel", ui.stageTime("compile"));\n' +
      '\t\tui.hostLog(`[host] wasm2moon Split-ESM kernel loaded and initialized in ${fmtS(performance.now() - t0)}`);',
    "web/src/boot.ts (initialized kernel)",
  );
  return out;
}

export function patchSwTs(src) {
  let out = src;
  out = replaceOnce(
    out,
    'const SW_URL = "/vm-sw.js";',
    'const SW_URL = `${import.meta.env.BASE_URL}vm-sw.js`;',
    "web/src/sw.ts (SW_URL)",
  );
  out = replaceOnce(
    out,
    'const SCOPE = "/vm/";',
    'const SCOPE = `${import.meta.env.BASE_URL}vm/`;',
    "web/src/sw.ts (SCOPE)",
  );
  return out;
}

export function patchPreviewTs(src) {
  let out = src;
  out = replaceOnce(
    out,
    'export const previewUrl = (port: number, path = "/"): string => `/vm/${vmId}/${port}${path}`;',
    'export const previewUrl = (port: number, path = "/"): string => `${import.meta.env.BASE_URL}vm/${vmId}/${port}${path}`;',
    "web/src/preview.ts (previewUrl)",
  );
  out = replaceOnce(
    out,
    'if (location.pathname.startsWith("/vm/")) return null;',
    'if (location.pathname.startsWith(`${import.meta.env.BASE_URL}vm/`)) return null;',
    "web/src/preview.ts (pathname check)",
  );
  return out;
}

export function patchConfigTs(src, { enableSmp = false } = {}) {
  let out = src;
  if (!enableSmp) {
    out = replaceOnce(
      out,
      'const workerDefault = !inlineOnce && typeof SharedArrayBuffer === "function" && crossOriginIsolated === true && typeof Worker === "function";',
      'const workerDefault = false; // wasm2moon Async Split-ESM runs inline without unkernel.wasm',
      "web/src/config.ts (workerDefault)",
    );
    out = replaceOnce(
      out,
      'const workerParam = workerAsked ? params.get("worker") === "1" : workerDefault;',
      'const workerParam = false;',
      "web/src/config.ts (workerParam)",
    );
  }
  out = replaceOnce(
    out,
    'jit: params.get("jit") !== "0",',
    'jit: params.get("jit") === "1",',
    "web/src/config.ts (jit)",
  );
  return out;
}

export function patchSdkTs(src, { enableSmp = false } = {}) {
  let out = src;
  out = replaceOnce(
    out,
    'import { glUrl, kernelSmpUrl, kernelUrl, vkShaderUrl } from "virtual:unkernel-kernel";',
    'import { glUrl, kernelSmpUrl, kernelUrl, vkShaderUrl } from "virtual:unkernel-kernel";\nimport { installWasm2MoonRuntime, loadWasm2MoonKernel, loadWasm2MoonModule } from "./aot-host.mjs";\n\ninstallWasm2MoonRuntime();',
    "web/src/sdk.ts (aot-host import)",
  );
  const createKernelCall = enableSmp
    ? "return createKernelOn(platform, opts);"
    : "return createKernelOn(platform, { ...opts, worker: false });";
  out = replaceOnce(
    out,
    'export function createKernel(opts: CreateKernelOptions & WorkerOption = {}): Promise<KernelHandle> {\n\treturn createKernelOn(platform, opts);\n}',
    `export function createKernel(opts: CreateKernelOptions & WorkerOption = {}): Promise<KernelHandle> {
\tinstallWasm2MoonRuntime();
\t${createKernelCall}
}

export async function checkSupport() {
\tconst bigint = typeof BigInt === "function";
\treturn {
\t\tok: bigint,
\t\twasm: true,
\t\tbigint,
\t\tjspi: true,
\t\tproblems: bigint ? [] : ["BigInt is required for 64-bit Linux kernel execution"],
\t};
}

export async function loadKernelModule(
\tsource: string | URL,
\topts?: { what?: string; onProgress?: (p: { what: string; url: string; loaded: number; total: number; done: boolean }) => void },
) {
\tinstallWasm2MoonRuntime();
\tconst resolved = source instanceof URL ? source : new URL(String(source), globalThis.location.href);
\tconst what = opts?.what ?? "kernel";
\topts?.onProgress?.({ what, url: resolved.href, loaded: 0, total: 1, done: false });
\tconst mod = what === "kernel" || what === "kernel-smp"
\t\t? await loadWasm2MoonKernel(resolved)
\t\t: await loadWasm2MoonModule(resolved, { initData: false });
\topts?.onProgress?.({ what, url: resolved.href, loaded: 1, total: 1, done: true });
\treturn mod;
}`,
    "web/src/sdk.ts (createKernel & wasm2moon overrides)",
  );
  return out;
}

export function patchMainTsx(src) {
  return replaceOnce(
    src,
    'ui.stage("preflight", "done", "JSPI, BigInt");',
    'ui.stage("preflight", "done", "wasm2moon Split-ESM (No Wasm, No JSPI)");',
    "web/src/main.tsx (preflight label)",
  );
}

export function patchWaylandTs(src, basePath = DEFAULT_BASE_PATH) {
  const wlandUrl = resolveWasm2MoonWlandUrl(basePath);
  return replaceOnce(
    src,
    'const [W, { default: wasm }, km] = await Promise.all([import("wland/client"), import("wland/wland.wasm?url"), initialKeymap(log)]);',
    `const [W, { installWasm2MoonRuntime, loadWasm2MoonSyncModule }, km] = await Promise.all([import("wland/client"), import("./aot-host.mjs"), initialKeymap(log)]);
\t\tinstallWasm2MoonRuntime();
\t\tconst wasm = (await loadWasm2MoonSyncModule(new URL(${JSON.stringify(wlandUrl)}, globalThis.location.href))) as unknown as never;`,
    "web/src/wayland.ts (wasm2moon wland)",
  );
}

export function patchAotHostForVite(src) {
  let out = replaceOnce(
    src,
    'import(new URL("index.mjs", base).href),',
    'import(/* @vite-ignore */ new URL("index.mjs", base).href),',
    "docs/aot-host.mjs (vite-ignore dynamic import)",
  );
  out = out.replaceAll(
    'import("node:fs/promises")',
    'import(/* @vite-ignore */ ["node", "fs/promises"].join(":"))',
  );
  return out;
}

export function patchVmSwJs(src, basePath = DEFAULT_BASE_PATH) {
  const base = normalizeBase(basePath);
  const vmPrefix = `${base}vm/`;
  const escapedVmPrefix = escapeRegExp(vmPrefix);
  let out = src;
  out = replaceOnce(
    out,
    'const PREVIEW_RE = /^\\/vm\\/([A-Za-z0-9_-]{1,64})\\/(\\d{1,5})(\\/.*)?$/;',
    `const PREVIEW_RE = new RegExp("^${escapedVmPrefix.replace(/\\/g, "\\\\")}([A-Za-z0-9_-]{1,64})\\\\/(\\\\d{1,5})(\\\\/.*)?$");`,
    "web/public/vm-sw.js (PREVIEW_RE)",
  );
  out = replaceOnce(
    out,
    'const SHIM = "/vm-ws.js";',
    `const SHIM = ${JSON.stringify(`${base}vm-ws.js`)};`,
    "web/public/vm-sw.js (SHIM)",
  );
  out = replaceOnce(
    out,
    'const prefix = `/vm/${vmId}/${port}`;',
    `const prefix = \`${base}vm/\${vmId}/\${port}\`;`,
    "web/public/vm-sw.js (prefix)",
  );
  out = replaceOnce(
    out,
    'const pages = all.filter((c) => !new URL(c.url).pathname.startsWith("/vm/"));',
    `const pages = all.filter((c) => !new URL(c.url).pathname.startsWith(${JSON.stringify(vmPrefix)}));`,
    "web/public/vm-sw.js (pages filter)",
  );
  return out;
}

export function patchManifest(src, basePath = DEFAULT_BASE_PATH) {
  const base = normalizeBase(basePath);
  const manifest = JSON.parse(src);
  manifest.id = base;
  manifest.start_url = base;
  manifest.scope = base;
  if (Array.isArray(manifest.icons)) {
    manifest.icons = manifest.icons.map((icon) => ({
      ...icon,
      src: typeof icon.src === "string" && icon.src.startsWith("/")
        ? `${base}${icon.src.slice(1)}`
        : icon.src,
    }));
  }
  return `${JSON.stringify(manifest, null, "\t")}\n`;
}

export function generateStaticViteConfig(
  basePath = DEFAULT_BASE_PATH,
  { hasSmp = false, hasVirgl = false, hasKwvkNaga = false } = {},
) {
  const wasm2moonKernelUrl = resolveWasm2MoonKernelUrl(basePath);
  const wasm2moonKernelSmpUrl = resolveWasm2MoonKernelSmpUrl(basePath);
  const wasm2moonVirglUrl = resolveWasm2MoonVirglUrl(basePath);
  const wasm2moonKwvkNagaUrl = resolveWasm2MoonKwvkNagaUrl(basePath);

  const kernelSmpExport = hasSmp
    ? `\`export const kernelSmpUrl = new URL(\${JSON.stringify(wasm2moonKernelSmpUrl)}, globalThis.location.href);\``
    : '"export const kernelSmpUrl = null;"';
  const glUrlExport = hasVirgl
    ? `\`export const glUrl = new URL(\${JSON.stringify(wasm2moonVirglUrl)}, globalThis.location.href);\``
    : '"export const glUrl = null;"';
  const vkShaderExport = hasKwvkNaga
    ? `\`export const vkShaderUrl = new URL(\${JSON.stringify(wasm2moonKwvkNagaUrl)}, globalThis.location.href);\``
    : '"export const vkShaderUrl = null;"';

  return `// Auto-generated by moon-linux scripts/build-unkernel-desktop.mjs
// Builds pithings/unkernel/web as a static GitHub Pages bundle backed by
// moon-linux's wasm2moon Async Split-ESM kernel (zero .wasm files, no JSPI).
import { execFileSync } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { copyFile, mkdir, rm, stat, utimes } from "node:fs/promises";
import path from "node:path";
import tailwindcss from "@tailwindcss/vite";
import react from "@vitejs/plugin-react";
import { defineConfig, type Plugin } from "vite";
import { pageSource, servedName } from "./scripts/kernel.ts";

const require = createRequire(import.meta.url);
const BUNDLED_LICENSES = ".vite/license.json";
const CSS_PACKAGES = ["@fontsource-variable/geist", "@fontsource-variable/geist-mono"];

const base = (process.env.KW_BASE || "/moon-linux/unkernel/").replace(/\\/?$/, "/");
const outDir = path.resolve(import.meta.dirname, process.env.KW_OUT_DIR || "dist-pages");
const wasm2moonKernelUrl = ${JSON.stringify(wasm2moonKernelUrl)};
const wasm2moonKernelSmpUrl = ${JSON.stringify(wasm2moonKernelSmpUrl)};
const wasm2moonVirglUrl = ${JSON.stringify(wasm2moonVirglUrl)};
const wasm2moonKwvkNagaUrl = ${JSON.stringify(wasm2moonKwvkNagaUrl)};

const git = (...args: string[]) => {
\ttry {
\t\treturn execFileSync("git", args, {
\t\t\tcwd: import.meta.dirname,
\t\t\tencoding: "utf8",
\t\t\tstdio: ["ignore", "pipe", "ignore"],
\t\t}).trim();
\t} catch {
\t\treturn "";
\t}
};

async function buildInfo() {
\tconst s = await pageSource(false);
\tconst [commit = "", date = ""] = git("log", "-1", "--format=%H %cI").split(" ");
\treturn { linux: s.linux, kernel: "wasm2moon-split-esm", commit, date };
}

type BundledPackage = { name: string; version: string; identifier?: string; text?: string };

function licenses(bundled: BundledPackage[]): string {
\tconst repo = "https://github.com/pithings/unkernel/blob/main/";
\tconst notice = readFileSync(path.join(import.meta.dirname, "../THIRD-PARTY.md"), "utf8")
\t\t.replace(/^<!--.*-->\\n/gm, "")
\t\t.replace(/\\]\\((?![a-z]+:)([^)]+)\\)/g, (_, p: string) => \`](\${repo}\${p})\`);
\tif (!bundled.length) return notice;
\tconst all = new Map(bundled.map((p) => [p.name, p]));
\tfor (const name of CSS_PACKAGES) {
\t\tif (all.has(name)) continue;
\t\ttry {
\t\t\tconst dir = path.dirname(require.resolve(\`\${name}/package.json\`));
\t\t\tconst pkg = JSON.parse(readFileSync(path.join(dir, "package.json"), "utf8")) as { version: string; license?: string };
\t\t\tconst file = ["LICENSE", "LICENSE.md", "OFL.txt"].map((f) => path.join(dir, f)).find((f) => existsSync(f));
\t\t\tif (file) {
\t\t\t\tall.set(name, { name, version: pkg.version, identifier: pkg.license, text: readFileSync(file, "utf8").trim() });
\t\t\t}
\t\t} catch {}
\t}
\tconst packages = [...all.values()].sort((a, b) => a.name.localeCompare(b.name)).map((p) =>
\t\t\`### \${p.name} \${p.version}\${p.identifier ? \` (\${p.identifier})\` : ""}\\n\\n\${p.text ? \`\\\`\\\`\\\`\\n\${p.text.replaceAll("\`\`\`", "'''")}\\n\\\`\\\`\\\`\` : "No license text in the package."}\\n\`);
\treturn \`\${notice}\\n## The page's packages\\n\\n\${packages.join("\\n")}\`;
}

function wasm2moonKernelPlugin(): Plugin {
\tconst id = "virtual:unkernel-kernel";
\tconst resolved = \`\\0\${id}\`;
\treturn {
\t\tname: "moon-linux:wasm2moon-kernel",
\t\tresolveId: (source) => (source === id ? resolved : null),
\t\tasync load(source) {
\t\t\tif (source !== resolved) return null;
\t\t\tconst s = await pageSource(false);
\t\t\tconst distros = s.distros.map(({ name, url, size, imageId }) => ({ name, url, size, ...(imageId ? { imageId } : {}) }));
\t\t\treturn [
\t\t\t\t\`export const kernelUrl = new URL(\${JSON.stringify(wasm2moonKernelUrl)}, globalThis.location.href);\`,
\t\t\t\t${kernelSmpExport},
\t\t\t\t${glUrlExport},
\t\t\t\t${vkShaderExport},
\t\t\t\t\`export const distros = \${JSON.stringify(distros)};\`,
\t\t\t\t'export const kernelFrom = "wasm2moon Async Split-ESM (no unkernel.wasm, no JSPI)";',
\t\t\t].join("\\n");
\t\t},
\t\ttransform: {
\t\t\torder: "pre",
\t\t\thandler(code, moduleId) {
\t\t\t\tconst cleanId = moduleId.split("?")[0].replaceAll("\\\\", "/");
\t\t\t\tlet rewritten = code;
\t\t\t\tconst upstreamJsDir = \`\${path.resolve(import.meta.dirname, "../js").replaceAll("\\\\", "/")}/\`;
\t\t\t\tconst webSrcDir = \`\${path.resolve(import.meta.dirname, "src").replaceAll("\\\\", "/")}/\`;
\t\t\t\tconst isUnkernelOrWland =
\t\t\t\t\t(cleanId.startsWith(upstreamJsDir) ||
\t\t\t\t\t\tcleanId.startsWith(webSrcDir) ||
\t\t\t\t\t\tcleanId.includes("/unkernel/") ||
\t\t\t\t\t\tcleanId.includes("/wland/") ||
\t\t\t\t\t\tcleanId.includes("/packages/unkernel/")) &&
\t\t\t\t\t!cleanId.endsWith("/aot-host.mjs") &&
\t\t\t\t\t!cleanId.endsWith(".d.ts") &&
\t\t\t\t\t!cleanId.endsWith(".d.mts");
\t\t\t\tif (isUnkernelOrWland && rewritten.includes("WebAssembly") && !rewritten.includes("__getWasm2MoonHostApi")) {
\t\t\t\t\tconst aotHostAbs = path.resolve(import.meta.dirname, "src/aot-host.mjs").replaceAll("\\\\", "/");
\t\t\t\t\tconst prelude =
\t\t\t\t\t\t\`import { getWasm2MoonHostApi as __getWasm2MoonHostApi } from \${JSON.stringify(aotHostAbs)};\\n\` +
\t\t\t\t\t\t"const WebAssembly = __getWasm2MoonHostApi();\\n";
\t\t\t\t\trewritten = rewritten.startsWith("#!")
\t\t\t\t\t\t? rewritten.slice(0, rewritten.indexOf("\\n") + 1) + prelude + rewritten.slice(rewritten.indexOf("\\n") + 1)
\t\t\t\t\t\t: prelude + rewritten;
\t\t\t\t}
\t\t\t\tif (rewritten.includes(".wasm")) {
\t\t\t\t\tif (cleanId.includes("/wland/") && rewritten.includes("wland.wasm")) {
\t\t\t\t\t\trewritten = rewritten
\t\t\t\t\t\t\t.replaceAll('new URL("wland.wasm", import.meta.url)', "undefined")
\t\t\t\t\t\t\t.replaceAll('new URL("wland.wasm",import.meta.url)', "undefined");
\t\t\t\t\t}
\t\t\t\t\tfor (const wasmName of ["virgl.wasm", "kwvk-naga.wasm"]) {
\t\t\t\t\t\tif (rewritten.includes(wasmName)) {
\t\t\t\t\t\t\trewritten = rewritten
\t\t\t\t\t\t\t\t.replaceAll(\`new URL("\${wasmName}", import.meta.url)\`, "undefined")
\t\t\t\t\t\t\t\t.replaceAll(\`new URL("\${wasmName}",import.meta.url)\`, "undefined");
\t\t\t\t\t\t}
\t\t\t\t\t}
\t\t\t\t}
\t\t\t\treturn rewritten === code ? null : rewritten;
\t\t\t},
\t\t},
\t};
}

export default defineConfig({
\tbase,
\tbuild: {
\t\ttarget: "esnext",
\t\toutDir,
\t\temptyOutDir: true,
\t\tlicense: { fileName: BUNDLED_LICENSES },
\t},
\tworker: {
\t\tformat: "es",
\t\tplugins: () => [wasm2moonKernelPlugin()],
\t},
\tplugins: [
\t\t{
\t\t\tname: "unkernel:build-info",
\t\t\tasync config() {
\t\t\t\tconst wisp = (process.env.KW_WISP ?? "").split(",").map((s) => s.trim()).filter(Boolean);
\t\t\t\treturn { define: { __KW_BUILD__: JSON.stringify(await buildInfo()), __KW_WISP__: JSON.stringify(wisp) } };
\t\t\t},
\t\t},
\t\twasm2moonKernelPlugin(),
\t\t{
\t\t\tname: "unkernel:licenses",
\t\t\tgenerateBundle: {
\t\t\t\torder: "post",
\t\t\t\thandler(_, bundle) {
\t\t\t\t\tconst list = bundle[BUNDLED_LICENSES];
\t\t\t\t\tlet parsed: BundledPackage[] = [];
\t\t\t\t\tif (list?.type === "asset") {
\t\t\t\t\t\tdelete bundle[BUNDLED_LICENSES];
\t\t\t\t\t\tparsed = JSON.parse(String(list.source)) as BundledPackage[];
\t\t\t\t\t}
\t\t\t\t\tthis.emitFile({ type: "asset", fileName: "licenses.md", source: licenses(parsed) });
\t\t\t\t},
\t\t\t},
\t\t},
\t\treact(),
\t\ttailwindcss(),
\t\t{
\t\t\tname: "unkernel:distro-images",
\t\t\tasync closeBundle() {
\t\t\t\tconst s = await pageSource(false);
\t\t\t\tconst dir = path.join(outDir, "distros");
\t\t\t\tawait rm(dir, { recursive: true, force: true });
\t\t\t\tawait mkdir(dir, { recursive: true });
\t\t\t\tfor (const d of s.distros) {
\t\t\t\t\tconst to = path.join(dir, servedName(d));
\t\t\t\t\tawait copyFile(d.file, to);
\t\t\t\t\tconst st = await stat(d.file);
\t\t\t\t\tawait utimes(to, st.atime, st.mtime);
\t\t\t\t}
\t\t\t},
\t\t},
\t],
});
`;
}

async function patchFile(filePath, fn) {
  const before = await readFile(filePath, "utf8");
  const after = fn(before);
  await writeFile(filePath, after, "utf8");
}

async function findWasmFiles(dir) {
  const found = [];
  for (const entry of await readdir(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      found.push(...(await findWasmFiles(full)));
    } else if (entry.name.endsWith(".wasm")) {
      found.push(full);
    }
  }
  return found;
}

export async function buildUnkernelDesktop() {
  const repoRoot = fileURLToPath(new URL("../", import.meta.url));
  const upstreamDir = path.resolve(
    repoRoot,
    process.env.UNKERNEL_UPSTREAM_DIR || "../unkernel-upstream",
  );
  const webDir = path.join(upstreamDir, "web");
  const basePath = normalizeBase(process.env.UNKERNEL_DESKTOP_BASE || DEFAULT_BASE_PATH);
  const outDir = path.resolve(repoRoot, process.env.UNKERNEL_DESKTOP_OUT || "docs/unkernel");
  const pkgDistDir = path.resolve(repoRoot, "scripts/alpine/node_modules/unkernel/dist");
  const kernelPath = path.join(pkgDistDir, "unkernel.wasm");
  const alpinePath = path.resolve(repoRoot, "docs/vendor/unkernel/alpine.erofs");
  const aotHostPath = path.resolve(repoRoot, "docs/aot-host.mjs");
  const wasm2moonIndexPath = path.resolve(repoRoot, "docs/vendor/wasm2moon-kernel/index.mjs");
  const wasm2moonWlandIndexPath = path.resolve(repoRoot, "docs/vendor/wasm2moon-wland/index.mjs");
  const coiSwPath = path.resolve(repoRoot, "docs/coi-serviceworker.js");

  await stat(webDir);
  await stat(kernelPath);
  await stat(alpinePath);
  await stat(aotHostPath);
  await stat(wasm2moonIndexPath);
  await stat(wasm2moonWlandIndexPath);

  const hasSmp = await fileExists(path.resolve(repoRoot, "docs/vendor/wasm2moon-kernel-smp/index.mjs"));
  const hasVirgl = await fileExists(path.resolve(repoRoot, "docs/vendor/wasm2moon-virgl/index.mjs"));
  const hasKwvkNaga = await fileExists(path.resolve(repoRoot, "docs/vendor/wasm2moon-kwvk-naga/index.mjs"));
  const hasCoiSw = await fileExists(coiSwPath);

  const distrosTmp = await mkdtemp(path.join(tmpdir(), "moon-linux-unkernel-distros-"));
  try {
    await cp(alpinePath, path.join(distrosTmp, "alpine.erofs"));

    const aotHostSrc = patchAotHostForVite(await readFile(aotHostPath, "utf8"));
    await writeFile(path.join(webDir, "src/aot-host.mjs"), aotHostSrc, "utf8");

    await patchFile(path.join(webDir, "scripts/kernel.ts"), patchKernelScript);
    await patchFile(path.join(webDir, "index.html"), (s) => patchIndexHtml(s, { injectCoi: hasSmp && hasCoiSw }));
    await patchFile(path.join(webDir, "src/components/About.tsx"), patchAboutTsx);
    await patchFile(path.join(webDir, "src/boot.ts"), patchBootTs);
    await patchFile(path.join(webDir, "src/sw.ts"), patchSwTs);
    await patchFile(path.join(webDir, "src/preview.ts"), patchPreviewTs);
    await patchFile(path.join(webDir, "src/config.ts"), (s) => patchConfigTs(s, { enableSmp: hasSmp }));
    await patchFile(path.join(webDir, "src/sdk.ts"), (s) => patchSdkTs(s, { enableSmp: hasSmp }));
    await patchFile(path.join(webDir, "src/main.tsx"), patchMainTsx);
    await patchFile(path.join(webDir, "src/wayland.ts"), (s) => patchWaylandTs(s, basePath));
    await patchFile(path.join(webDir, "public/vm-sw.js"), (s) => patchVmSwJs(s, basePath));
    await patchFile(path.join(webDir, "public/manifest.webmanifest"), (s) => patchManifest(s, basePath));
    await writeFile(
      path.join(webDir, "vite.pages.config.ts"),
      generateStaticViteConfig(basePath, { hasSmp, hasVirgl, hasKwvkNaga }),
      "utf8",
    );

    console.log(
      `[build-unkernel-desktop] Building wasm2moon-backed pithings/unkernel/web -> ${outDir} (base=${basePath}, smp=${hasSmp}, gl=${hasVirgl}, vk=${hasKwvkNaga})`,
    );
    execFileSync(
      "pnpm",
      ["-C", webDir, "exec", "vite", "build", "--config", "vite.pages.config.ts"],
      {
        cwd: upstreamDir,
        stdio: "inherit",
        env: {
          ...process.env,
          KW_LOCAL: "1",
          KW_KERNEL: kernelPath,
          KW_DISTROS: distrosTmp,
          // KW_GL / KW_VK take upstream .wasm directory paths ("0" disables);
          // wasm2moon Split-ESM GPU URLs are injected directly by vite.pages.config.ts.
          KW_GL: "0",
          KW_VK: "0",
          KW_BASE: basePath,
          KW_OUT_DIR: outDir,
        },
      },
    );

    for (const file of ["LICENSE", "LICENSE-MIT", "THIRD-PARTY.md"]) {
      await cp(path.join(upstreamDir, file), path.join(outDir, file));
    }
    if (hasSmp && hasCoiSw) {
      await cp(coiSwPath, path.join(outDir, "coi-serviceworker.js"));
    }

    await stat(path.join(outDir, "index.html"));
    const distros = await readdir(path.join(outDir, "distros"));
    if (!distros.some((f) => /^alpine-[0-9a-f]{16}\.erofs$/.test(f))) {
      throw new Error(`[build-unkernel-desktop] Expected hashed alpine.erofs in ${outDir}/distros, found: ${distros.join(", ")}`);
    }
    const wasmFiles = await findWasmFiles(outDir);
    if (wasmFiles.length > 0) {
      throw new Error(`[build-unkernel-desktop] Expected zero .wasm files in ${outDir}, found: ${wasmFiles.join(", ")}`);
    }
    const assetsDir = path.join(outDir, "assets");
    if (await fileExists(assetsDir)) {
      const assetFiles = (await readdir(assetsDir)).filter((f) => f.endsWith(".js"));
      for (const file of assetFiles) {
        const js = await readFile(path.join(assetsDir, file), "utf8");
        if (/WebAssembly\.Module\.(imports|exports|customSections)\(/.test(js)) {
          throw new Error(
            `[build-unkernel-desktop] Unbound global WebAssembly.Module.* call remained in ${file} (wasm2moon host API transform missed upstream source)`,
          );
        }
      }
    }
    console.log(`[build-unkernel-desktop] Staged wasm2moon-backed unkernel desktop (${distros.join(", ")}, 0 .wasm files)`);
  } finally {
    await rm(distrosTmp, { recursive: true, force: true });
  }
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  await buildUnkernelDesktop();
}
