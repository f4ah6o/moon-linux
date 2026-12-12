import assert from "node:assert/strict";
import test from "node:test";
import {
  normalizeBase,
  patchAboutTsx,
  patchIndexHtml,
  patchKernelScript,
  patchManifest,
  patchPreviewTs,
  patchSwTs,
  patchVmSwJs,
} from "../build-unkernel-desktop.mjs";

test("normalizeBase ensures leading and trailing slashes", () => {
  assert.equal(normalizeBase("moon-linux/unkernel"), "/moon-linux/unkernel/");
  assert.equal(normalizeBase("/moon-linux/unkernel/"), "/moon-linux/unkernel/");
  assert.equal(normalizeBase("/"), "/");
});

test("unkernel desktop subpath patches rewrite root-relative URLs", () => {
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
