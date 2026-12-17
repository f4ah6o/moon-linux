import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync } from "node:fs";
import { cp, mkdir, readdir, readFile, rm, writeFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { basename, dirname, relative, resolve } from "node:path";
import { brotliDecompressSync } from "node:zlib";
import { verifiedAlpineImage } from "./image.mjs";

const repoRoot = fileURLToPath(new URL("../../", import.meta.url));
const nodeModulesDir = new URL("./node_modules/", import.meta.url);
const packageDir = new URL("./unkernel/", nodeModulesDir);
const unkernelWasmPath = fileURLToPath(new URL("dist/unkernel.wasm", packageDir));
const unkernelSmpWasmPath = fileURLToPath(new URL("dist/unkernel-smp.wasm", packageDir));
const virglWasmPath = fileURLToPath(new URL("dist/virgl.wasm", packageDir));
const kwvkNagaWasmPath = fileURLToPath(new URL("dist/kwvk-naga.wasm", packageDir));
const vendorDir = new URL("../../docs/vendor/unkernel/", import.meta.url);
const kernelOutDir = fileURLToPath(new URL("../../docs/vendor/wasm2moon-kernel/", import.meta.url));
const kernelSmpOutDir = fileURLToPath(new URL("../../docs/vendor/wasm2moon-kernel-smp/", import.meta.url));
const virglOutDir = fileURLToPath(new URL("../../docs/vendor/wasm2moon-virgl/", import.meta.url));
const kwvkNagaOutDir = fileURLToPath(new URL("../../docs/vendor/wasm2moon-kwvk-naga/", import.meta.url));

const aotWorkDir = process.env.WASM2MOON_AOT_DIR
  ? resolve(process.env.WASM2MOON_AOT_DIR)
  : resolve(repoRoot, "_build/pages-kernel-aot");
const smpAotWorkDir = process.env.WASM2MOON_SMP_AOT_DIR
  ? resolve(process.env.WASM2MOON_SMP_AOT_DIR)
  : resolve(repoRoot, "_build/pages-kernel-smp-aot");
const virglAotWorkDir = process.env.WASM2MOON_VIRGL_AOT_DIR
  ? resolve(process.env.WASM2MOON_VIRGL_AOT_DIR)
  : resolve(repoRoot, "_build/pages-virgl-aot");
const kwvkNagaAotWorkDir = process.env.WASM2MOON_KWVK_NAGA_AOT_DIR
  ? resolve(process.env.WASM2MOON_KWVK_NAGA_AOT_DIR)
  : resolve(repoRoot, "_build/pages-kwvk-naga-aot");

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

const aotHostAbsPath = fileURLToPath(new URL("../../docs/aot-host.mjs", import.meta.url));

async function bindWasm2MoonHostInDir(dirPath) {
  let entries;
  try {
    entries = await readdir(dirPath, { withFileTypes: true });
  } catch {
    return 0;
  }
  let patched = 0;
  for (const entry of entries) {
    const fullPath = resolve(dirPath, entry.name);
    if (entry.isDirectory()) {
      patched += await bindWasm2MoonHostInDir(fullPath);
      continue;
    }
    if (!entry.isFile() || !entry.name.endsWith(".mjs")) continue;
    const src = await readFile(fullPath, "utf8");
    if (!src.includes("WebAssembly") || src.includes("__getWasm2MoonHostApi")) continue;
    const rel = relative(dirname(fullPath), aotHostAbsPath).split("\\").join("/");
    const importSpec = rel.startsWith(".") ? rel : `./${rel}`;
    const prelude =
      `import { getWasm2MoonHostApi as __getWasm2MoonHostApi } from ${JSON.stringify(importSpec)};\n` +
      `const WebAssembly = __getWasm2MoonHostApi();\n`;
    const out = src.startsWith("#!")
      ? `${src.slice(0, src.indexOf("\n") + 1)}${prelude}${src.slice(src.indexOf("\n") + 1)}`
      : `${prelude}${src}`;
    await writeFile(fullPath, out, "utf8");
    patched += 1;
  }
  return patched;
}

async function transpileSplitEsm({ label, wasmPath, aotDir, envVar, outDir, mode, includeCustomSections = false, extraArgs = [] }) {
  const hasPrebuilt = Boolean(process.env[envVar]);
  if (!hasPrebuilt && !existsSync(wasmPath)) {
    await rm(outDir, { recursive: true, force: true });
    console.log(`[stage-pages] Skipping optional ${label} (${wasmPath} not present)`);
    return false;
  }

  if (!hasPrebuilt) {
    console.log(`[stage-pages] Transpiling ${label} with wasm2moon -> ${aotDir}`);
    execFileSync(
      "moon",
      ["run", "cmd/aot-build", "--target", "native", "--release", "--", wasmPath, aotDir, ...extraArgs],
      { cwd: repoRoot, stdio: "inherit" },
    );
  } else {
    console.log(`[stage-pages] Reusing pre-transpiled ${label} wasm2moon AOT project at ${aotDir}`);
  }

  console.log(`[stage-pages] Building ${mode === "async" ? "Async" : "Sync"} Split-ESM ${label} bundle -> ${outDir}`);
  await rm(outDir, { recursive: true, force: true });
  const args = [
    resolve(repoRoot, "scripts/aot/build_split_js.py"),
    mode === "async" ? "--async" : "--runtime",
  ];
  if (includeCustomSections && existsSync(wasmPath)) {
    args.push("--wasm-custom-sections", wasmPath);
  }
  args.push(aotDir, outDir);
  execFileSync("python3", args, { cwd: repoRoot, stdio: "inherit" });

  console.log(`[stage-pages] Minifying Split-ESM ${label} chunks via Pure MoonBit tools/minify_js -> ${outDir}`);
  execFileSync(
    "moon",
    ["run", "tools/minify_js", "--target", "native", "--release", "--", outDir],
    { cwd: resolve(repoRoot, "deps/wasm2moon"), stdio: "inherit" },
  );
  return true;
}

// 1. Stage unkernel JS host drivers & licenses WITHOUT any .wasm binaries
//    (browser demos execute the wasm2moon-transpiled Split-ESM bundles instead).
const image = await verifiedAlpineImage();
await rm(vendorDir, { recursive: true, force: true });
await mkdir(vendorDir, { recursive: true });
for (const name of ["dist", "LICENSE", "LICENSE-MIT", "THIRD-PARTY.md"]) {
  await cp(new URL(name, packageDir), new URL(name, vendorDir), {
    recursive: true,
    filter: (src) => !basename(src).endsWith(".wasm"),
  });
}
await cp(image, new URL("alpine.erofs", vendorDir));
const patchedUnkernel = await bindWasm2MoonHostInDir(fileURLToPath(new URL("dist/", vendorDir)));
console.log(`[stage-pages] Bound Wasm-less wasm2moon host API in ${patchedUnkernel} unkernel ESM file(s)`);

// 2. Stage wland JS client, guest ARM64 relay (wlandr), and LICENSE WITHOUT wland.wasm
//    (the browser Wayland compositor executes via wasm2moon Sync Split-ESM instead).
await rm(wlandVendorDir, { recursive: true, force: true });
await mkdir(wlandVendorDir, { recursive: true });
for (const name of ["dist", "LICENSE"]) {
  await cp(new URL(name, wlandPkgDir), new URL(name, wlandVendorDir), {
    recursive: true,
    filter: (src) => !basename(src).endsWith(".wasm"),
  });
}
const wlandrBr = await readFile(new URL("dist/wlandr-linux-arm64.br", wlandPkgDir));
await writeFile(new URL("wlandr", wlandVendorDir), brotliDecompressSync(wlandrBr));
const patchedWland = await bindWasm2MoonHostInDir(fileURLToPath(new URL("dist/", wlandVendorDir)));
console.log(`[stage-pages] Bound Wasm-less wasm2moon host API in ${patchedWland} wland ESM file(s)`);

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
await transpileSplitEsm({
  label: "Linux 7.x kernel",
  wasmPath: unkernelWasmPath,
  aotDir: aotWorkDir,
  envVar: "WASM2MOON_AOT_DIR",
  outDir: kernelOutDir,
  mode: "async",
  includeCustomSections: true,
  extraArgs: ["--fast-memory", "--override", ".La64.jit.*,.Lemu.jitcore.*", "--drop-overridden"],
});

// 5b. Transpile unkernel-smp.wasm (SMP multi-core with Wasm threads/atomics) -> Async Split-ESM JS.
await transpileSplitEsm({
  label: "Linux 7.x SMP kernel",
  wasmPath: unkernelSmpWasmPath,
  aotDir: smpAotWorkDir,
  envVar: "WASM2MOON_SMP_AOT_DIR",
  outDir: kernelSmpOutDir,
  mode: "async",
  includeCustomSections: true,
  extraArgs: ["--fast-memory", "--override", ".La64.jit.*,.Lemu.jitcore.*", "--drop-overridden"],
});

// 6. Transpile wland.wasm via f4ah6o/wasm2moon (Pure MoonBit) -> Sync Split-ESM JS.
await transpileSplitEsm({
  label: "wland Wayland compositor",
  extraArgs: ["--fast-memory"],
  wasmPath: wlandWasmPath,
  aotDir: wlandAotDir,
  envVar: "WASM2MOON_WLAND_AOT_DIR",
  outDir: wlandOutDir,
  mode: "sync",
});

// 6b. Transpile virgl.wasm (WebGL2 virglrenderer GPU passthrough) -> Sync Split-ESM JS.
await transpileSplitEsm({
  label: "virgl WebGL2 GPU passthrough",
  extraArgs: ["--fast-memory"],
  wasmPath: virglWasmPath,
  aotDir: virglAotWorkDir,
  envVar: "WASM2MOON_VIRGL_AOT_DIR",
  outDir: virglOutDir,
  mode: "sync",
});

// 6c. Transpile kwvk-naga.wasm (WebGPU SPIR-V -> WGSL shader translator) -> Sync Split-ESM JS.
await transpileSplitEsm({
  label: "kwvk-naga WebGPU shader translator",
  extraArgs: ["--fast-memory"],
  wasmPath: kwvkNagaWasmPath,
  aotDir: kwvkNagaAotWorkDir,
  envVar: "WASM2MOON_KWVK_NAGA_AOT_DIR",
  outDir: kwvkNagaOutDir,
  mode: "sync",
});

// 7. Copy THIRD_PARTY_NOTICES.md into docs/ so GitHub Pages serves it alongside the demos.
await cp(new URL("../../THIRD_PARTY_NOTICES.md", import.meta.url), new URL("../../docs/THIRD_PARTY_NOTICES.md", import.meta.url));
