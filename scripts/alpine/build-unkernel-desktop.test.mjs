import { readFile } from "node:fs/promises";
import assert from "node:assert/strict";
import test from "node:test";
import {
  normalizeBase,
  patchAboutTsx,
  patchAotHostForVite,
  patchConfigTs,
  patchIndexHtml,
  patchKernelScript,
  patchMainTsx,
  patchManifest,
  patchPreviewTs,
  patchSdkTs,
  patchSwTs,
  generateStaticViteConfig,
  patchVmSwJs,
  patchWaylandTs,
  resolveWasm2MoonKernelSmpUrl,
  resolveWasm2MoonKernelUrl,
  resolveWasm2MoonKwvkNagaUrl,
  resolveWasm2MoonVirglUrl,
  resolveWasm2MoonWlandUrl,
} from "../build-unkernel-desktop.mjs";

test("normalizeBase and resolveWasm2MoonKernelUrl compute subpath URLs", () => {
  assert.equal(normalizeBase("moon-linux/unkernel"), "/moon-linux/unkernel/");
  assert.equal(normalizeBase("/moon-linux/unkernel/"), "/moon-linux/unkernel/");
  assert.equal(normalizeBase("/"), "/");
  assert.equal(resolveWasm2MoonKernelUrl("/moon-linux/unkernel/"), "/moon-linux/vendor/wasm2moon-kernel/");
  assert.equal(resolveWasm2MoonKernelSmpUrl("/moon-linux/unkernel/"), "/moon-linux/vendor/wasm2moon-kernel-smp/");
  assert.equal(resolveWasm2MoonWlandUrl("/moon-linux/unkernel/"), "/moon-linux/vendor/wasm2moon-wland/");
  assert.equal(resolveWasm2MoonVirglUrl("/moon-linux/unkernel/"), "/moon-linux/vendor/wasm2moon-virgl/");
  assert.equal(resolveWasm2MoonKwvkNagaUrl("/moon-linux/unkernel/"), "/moon-linux/vendor/wasm2moon-kwvk-naga/");
});

test("unkernel desktop wasm2moon and subpath patches rewrite upstream sources", () => {
  const kernelTs = patchKernelScript(
    '\t\tif (!s.remote) for (const d of s.distros) d.url = `/distros/${dev ? path.basename(d.file) : servedName(d)}`;',
  );
  assert.match(kernelTs, /\$\{base\}distros\//);

  const indexHtml = patchIndexHtml([
    '<link rel="alternate" type="text/markdown" href="/llms.txt" title="llms.txt">',
    '<link rel="apple-touch-icon" href="/apple-touch-icon.png">',
    '<link rel="manifest" href="/manifest.webmanifest">',
  ].join("\n"));
  assert.match(indexHtml, /href="\.\/llms\.txt"/);
  assert.match(indexHtml, /href="\.\/apple-touch-icon\.png"/);
  assert.match(indexHtml, /href="\.\/manifest\.webmanifest"/);

  const aboutTsx = patchAboutTsx('<A href="/licenses.md">licenses</A>');
  assert.match(aboutTsx, /\$\{import\.meta\.env\.BASE_URL\}licenses\.md/);

  const swTs = patchSwTs('const SW_URL = "/vm-sw.js";\nconst SCOPE = "/vm/";');
  assert.match(swTs, /\$\{import\.meta\.env\.BASE_URL\}vm-sw\.js/);
  assert.match(swTs, /\$\{import\.meta\.env\.BASE_URL\}vm\//);

  const previewTs = patchPreviewTs([
    'export const previewUrl = (port: number, path = "/"): string => `/vm/${vmId}/${port}${path}`;',
    'if (location.pathname.startsWith("/vm/")) return null;',
  ].join("\n"));
  assert.match(previewTs, /\$\{import\.meta\.env\.BASE_URL\}vm\/\$\{vmId\}\/\$\{port\}\$\{path\}/);

  const configTs = patchConfigTs([
    'const workerDefault = !inlineOnce && typeof SharedArrayBuffer === "function" && crossOriginIsolated === true && typeof Worker === "function";',
    'const workerParam = workerAsked ? params.get("worker") === "1" : workerDefault;',
    'jit: params.get("jit") !== "0",',
  ].join("\n"));
  assert.match(configTs, /const workerDefault = false;/);
  assert.match(configTs, /const workerParam = false;/);
  assert.match(configTs, /jit: params\.get\("jit"\) === "1",/);

  const sdkTs = patchSdkTs([
    'import { glUrl, kernelSmpUrl, kernelUrl, vkShaderUrl } from "virtual:unkernel-kernel";',
    'export function createKernel(opts: CreateKernelOptions & WorkerOption = {}): Promise<KernelHandle> {\n\treturn createKernelOn(platform, opts);\n}',
  ].join("\n"));
  assert.match(sdkTs, /installWasm2MoonRuntime/);
  assert.match(sdkTs, /loadWasm2MoonKernel/);
  assert.match(sdkTs, /worker: false/);
  assert.ok(sdkTs.indexOf("export function createKernel") < sdkTs.indexOf("export async function checkSupport"));

  const mainTsx = patchMainTsx('ui.stage("preflight", "done", "JSPI, BigInt");');
  assert.match(mainTsx, /wasm2moon Split-ESM \(No Wasm, No JSPI\)/);

  const waylandTs = patchWaylandTs(
    'const [W, { default: wasm }, km] = await Promise.all([import("wland/client"), import("wland/wland.wasm?url"), initialKeymap(log)]);',
    "/moon-linux/unkernel/",
  );
  assert.doesNotMatch(waylandTs, /wland\.wasm\?url/);
  assert.match(waylandTs, /loadWasm2MoonSyncModule/);
  assert.match(waylandTs, /\/moon-linux\/vendor\/wasm2moon-wland\//);

  const aotHost = patchAotHostForVite('import(new URL("index.mjs", base).href),\nconst fs = await import("node:fs/promises");');
  assert.match(aotHost, /@vite-ignore/);
  assert.doesNotMatch(aotHost, /import\("node:fs\/promises"\)/);

  const viteCfg = generateStaticViteConfig("/moon-linux/unkernel/");
  assert.match(viteCfg, /wland\.wasm/);

  const vmSwJs = patchVmSwJs([
    'const PREVIEW_RE = /^\\/vm\\/([A-Za-z0-9_-]{1,64})\\/(\\d{1,5})(\\/.*)?$/;',
    'const SHIM = "/vm-ws.js";',
    'const prefix = `/vm/${vmId}/${port}`;',
    'const pages = all.filter((c) => !new URL(c.url).pathname.startsWith("/vm/"));',
  ].join("\n"), "/moon-linux/unkernel/");
  assert.match(vmSwJs, /const SHIM = "\/moon-linux\/unkernel\/vm-ws\.js";/);
  assert.match(vmSwJs, /const prefix = `\/moon-linux\/unkernel\/vm\/\$\{vmId\}\/\$\{port\}`;/);
  assert.match(vmSwJs, /startsWith\("\/moon-linux\/unkernel\/vm\/"\)/);

  const reLine = vmSwJs.split("\n").find((l) => l.startsWith("const PREVIEW_RE = "));
  assert.ok(reLine);
  const re = new Function(`${reLine}; return PREVIEW_RE;`)();
  const match = re.exec("/moon-linux/unkernel/vm/abc123/8000/index.html");
  assert.ok(match);
  assert.deepEqual(match.slice(1, 4), ["abc123", "8000", "/index.html"]);

  const manifest = JSON.parse(patchManifest(JSON.stringify({
    id: "/",
    start_url: "/",
    scope: "/",
    icons: [{ src: "/icon-192.png", sizes: "192x192" }],
  }), "/moon-linux/unkernel/"));
  assert.equal(manifest.id, "/moon-linux/unkernel/");
  assert.equal(manifest.start_url, "/moon-linux/unkernel/");
  assert.equal(manifest.scope, "/moon-linux/unkernel/");
  assert.equal(manifest.icons[0].src, "/moon-linux/unkernel/icon-192.png");
});

test("SMP and GPU passthrough options enable COI, worker mode, and Split-ESM URLs", () => {
  const indexWithCoi = patchIndexHtml([
    "<head>",
    '<link rel="alternate" type="text/markdown" href="/llms.txt" title="llms.txt">',
    '<link rel="apple-touch-icon" href="/apple-touch-icon.png">',
    '<link rel="manifest" href="/manifest.webmanifest">',
    "</head>",
  ].join("\n"), { injectCoi: true });
  assert.match(indexWithCoi, /<script src="\.\/coi-serviceworker\.js"><\/script>\n<\/head>/);

  const smpConfigTs = patchConfigTs([
    'const workerDefault = !inlineOnce && typeof SharedArrayBuffer === "function" && crossOriginIsolated === true && typeof Worker === "function";',
    'const workerParam = workerAsked ? params.get("worker") === "1" : workerDefault;',
    'jit: params.get("jit") !== "0",',
  ].join("\n"), { enableSmp: true });
  assert.match(smpConfigTs, /SharedArrayBuffer/);
  assert.match(smpConfigTs, /crossOriginIsolated === true/);
  assert.match(smpConfigTs, /jit: params\.get\("jit"\) === "1",/);

  const smpSdkTs = patchSdkTs([
    'import { glUrl, kernelSmpUrl, kernelUrl, vkShaderUrl } from "virtual:unkernel-kernel";',
    'export function createKernel(opts: CreateKernelOptions & WorkerOption = {}): Promise<KernelHandle> {\n\treturn createKernelOn(platform, opts);\n}',
  ].join("\n"), { enableSmp: true });
  assert.doesNotMatch(smpSdkTs, /worker: false/);
  assert.match(smpSdkTs, /loadWasm2MoonModule/);
  assert.match(smpSdkTs, /what === "kernel" \|\| what === "kernel-smp"/);

  const smpGpuViteCfg = generateStaticViteConfig("/moon-linux/unkernel/", {
    hasSmp: true,
    hasVirgl: true,
    hasKwvkNaga: true,
  });
  assert.match(smpGpuViteCfg, /wasm2moon-kernel-smp/);
  assert.match(smpGpuViteCfg, /wasm2moon-virgl/);
  assert.match(smpGpuViteCfg, /wasm2moon-kwvk-naga/);
  assert.match(smpGpuViteCfg, /export const kernelSmpUrl = new URL/);
  assert.match(smpGpuViteCfg, /export const glUrl = new URL/);
  assert.match(smpGpuViteCfg, /export const vkShaderUrl = new URL/);
  assert.match(smpGpuViteCfg, /virgl\.wasm/);
  assert.match(smpGpuViteCfg, /kwvk-naga\.wasm/);
});

test("build-unkernel-desktop passes KW_GL=0 and KW_VK=0 so kernel.ts never looks up directory '1'", async () => {
  const src = await readFile(new URL("../build-unkernel-desktop.mjs", import.meta.url), "utf8");
  assert.match(src, /KW_GL:\s*"0"/);
  assert.match(src, /KW_VK:\s*"0"/);
});
