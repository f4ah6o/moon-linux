import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { cp, mkdir, readFile, rm, writeFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { basename, resolve } from "node:path";
import { brotliDecompressSync } from "node:zlib";
import { verifiedAlpineImage } from "./image.mjs";

const repoRoot = fileURLToPath(new URL("../../", import.meta.url));
const nodeModulesDir = new URL("./node_modules/", import.meta.url);
const packageDir = new URL("./unkernel/", nodeModulesDir);
const unkernelWasmPath = fileURLToPath(new URL("dist/unkernel.wasm", packageDir));
const vendorDir = new URL("../../docs/vendor/unkernel/", import.meta.url);
const kernelOutDir = fileURLToPath(new URL("../../docs/vendor/wasm2moon-kernel/", import.meta.url));
const aotWorkDir = process.env.WASM2MOON_AOT_DIR
  ? resolve(process.env.WASM2MOON_AOT_DIR)
  : resolve(repoRoot, "_build/pages-kernel-aot");

const wlandPkgDir = new URL("./wland/", nodeModulesDir);
const wlandWasmPath = fileURLToPath(new URL("dist/wland.wasm", wlandPkgDir));
const wlandVendorDir = new URL("../../docs/vendor/wland/", import.meta.url);
const wlandOutDir = fileURLToPath(new URL("../../docs/vendor/wasm2moon-wland/", import.meta.url));
const wlandAotDir = process.env.WASM2MOON_WLAND_AOT_DIR
  ? resolve(process.env.WASM2MOON_WLAND_AOT_DIR)
  : resolve(repoRoot, "_build/pages-wland-aot");

const fzstdPkgDir = new URL("./fzstd/", nodeModulesDir);
const fzstdVendorDir = new URL("../../docs/vendor/fzstd/", import.meta.url);

// Pinned nixpkgs browser closure manifests from michidk/sidebyside (MIT OR Apache-2.0)
const SIDEBYSIDE_COMMIT = "7a10909e824ea3a53c4525fe989615fd407cc80e";
const SIDEBYSIDE_CLOSURES = {
  "chromium.json": "91edf51941f4c2ac59a622f8b1e6ab34006ae5627eaeebbc2bffb2cc824a9acf",
  "epiphany.json": "09d3695277e7b9edbfdc79634dc4fc6554e716da7070946a6673573b63b26fe7",
  "firefox-esr.json": "22d2ef688d20bb2e83f55eb7281d853cf21d21043e704e348bcce6ab347e6e02",
  "firefox.json": "ca20185c0cc087f3ac642edcc8c381b415d9ca85c96fb8ef44ef10736cdbbf4b",
  "netsurf.json": "d8297d068b51eb8e90796d1c265625fa5d3c5e8d7e400c754403e3a26fc4b14b",
};
const closuresVendorDir = new URL("../../docs/vendor/closures/", import.meta.url);

// 1. Stage unkernel JS host drivers & licenses WITHOUT unkernel.wasm
//    (browser demos execute the wasm2moon-transpiled Async Split-ESM kernel instead).
const image = await verifiedAlpineImage();
await rm(vendorDir, { recursive: true, force: true });
await mkdir(vendorDir, { recursive: true });
for (const name of ["dist", "LICENSE", "LICENSE-MIT", "THIRD-PARTY.md"]) {
  await cp(new URL(name, packageDir), new URL(name, vendorDir), {
    recursive: true,
    filter: (src) => basename(src) !== "unkernel.wasm",
  });
}
await cp(image, new URL("alpine.erofs", vendorDir));

// 2. Stage wland JS client, guest ARM64 relay (wlandr), and LICENSE WITHOUT wland.wasm
//    (the browser Wayland compositor executes via wasm2moon Sync Split-ESM instead).
await rm(wlandVendorDir, { recursive: true, force: true });
await mkdir(wlandVendorDir, { recursive: true });
for (const name of ["dist", "LICENSE"]) {
  await cp(new URL(name, wlandPkgDir), new URL(name, wlandVendorDir), {
    recursive: true,
    filter: (src) => basename(src) !== "wland.wasm",
  });
}
const wlandrBr = await readFile(new URL("dist/wlandr-linux-arm64.br", wlandPkgDir));
await writeFile(new URL("wlandr", wlandVendorDir), brotliDecompressSync(wlandrBr));

// 3. Stage pure-JS fzstd (MIT) for Wasm-less Zstandard NAR decompression.
await rm(fzstdVendorDir, { recursive: true, force: true });
await mkdir(fzstdVendorDir, { recursive: true });
await cp(new URL("esm/index.mjs", fzstdPkgDir), new URL("index.mjs", fzstdVendorDir));
await cp(new URL("LICENSE", fzstdPkgDir), new URL("LICENSE", fzstdVendorDir));

// 4. Fetch & SHA-256 verify pinned Side by Side browser closure manifests.
await rm(closuresVendorDir, { recursive: true, force: true });
await mkdir(closuresVendorDir, { recursive: true });
for (const [file, expectedSha256] of Object.entries(SIDEBYSIDE_CLOSURES)) {
  const url = `https://raw.githubusercontent.com/michidk/sidebyside/${SIDEBYSIDE_COMMIT}/public/closures/${file}`;
  const res = await fetch(url);
  if (!res.ok) throw new Error(`Failed to fetch closure ${file}: HTTP ${res.status}`);
  const bytes = new Uint8Array(await res.arrayBuffer());
  const actual = createHash("sha256").update(bytes).digest("hex");
  if (actual !== expectedSha256) {
    throw new Error(`Closure SHA-256 mismatch for ${file}: got ${actual}, expected ${expectedSha256}`);
  }
  await writeFile(new URL(file, closuresVendorDir), bytes);
}

// 5. Transpile unkernel.wasm via f4ah6o/wasm2moon (Pure MoonBit) -> Async Split-ESM JS.
if (!process.env.WASM2MOON_AOT_DIR) {
  console.log(`[stage-pages] Transpiling Linux 7.x kernel with wasm2moon -> ${aotWorkDir}`);
  execFileSync(
    "moon",
    ["run", "cmd/aot-build", "--target", "native", "--", unkernelWasmPath, aotWorkDir],
    { cwd: repoRoot, stdio: "inherit" },
  );
} else {
  console.log(`[stage-pages] Reusing pre-transpiled wasm2moon AOT project at ${aotWorkDir}`);
}

console.log(`[stage-pages] Building Async Split-ESM kernel bundle -> ${kernelOutDir}`);
await rm(kernelOutDir, { recursive: true, force: true });
execFileSync(
  "python3",
  [
    resolve(repoRoot, "scripts/aot/build_split_js.py"),
    "--async",
    "--wasm-custom-sections",
    unkernelWasmPath,
    aotWorkDir,
    kernelOutDir,
  ],
  { cwd: repoRoot, stdio: "inherit" },
);

// 6. Transpile wland.wasm via f4ah6o/wasm2moon (Pure MoonBit) -> Sync Split-ESM JS.
if (!process.env.WASM2MOON_WLAND_AOT_DIR) {
  console.log(`[stage-pages] Transpiling wland Wayland compositor with wasm2moon -> ${wlandAotDir}`);
  execFileSync(
    "moon",
    ["run", "cmd/aot-build", "--target", "native", "--", wlandWasmPath, wlandAotDir],
    { cwd: repoRoot, stdio: "inherit" },
  );
} else {
  console.log(`[stage-pages] Reusing pre-transpiled wland wasm2moon AOT project at ${wlandAotDir}`);
}

console.log(`[stage-pages] Building Sync Split-ESM wland bundle -> ${wlandOutDir}`);
await rm(wlandOutDir, { recursive: true, force: true });
execFileSync(
  "python3",
  [
    resolve(repoRoot, "scripts/aot/build_split_js.py"),
    "--runtime",
    wlandAotDir,
    wlandOutDir,
  ],
  { cwd: repoRoot, stdio: "inherit" },
);

// 7. Copy THIRD_PARTY_NOTICES.md into docs/ so GitHub Pages serves it alongside the demos.
await cp(new URL("../../THIRD_PARTY_NOTICES.md", import.meta.url), new URL("../../docs/THIRD_PARTY_NOTICES.md", import.meta.url));
