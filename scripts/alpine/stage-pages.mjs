import { execFileSync } from "node:child_process";
import { cp, mkdir, rm } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { basename, resolve } from "node:path";
import { verifiedAlpineImage } from "./image.mjs";

const repoRoot = fileURLToPath(new URL("../../", import.meta.url));
const packageDir = new URL("./node_modules/unkernel/", import.meta.url);
const unkernelWasmPath = fileURLToPath(new URL("dist/unkernel.wasm", packageDir));
const vendorDir = new URL("../../docs/vendor/unkernel/", import.meta.url);
const kernelOutDir = fileURLToPath(new URL("../../docs/vendor/wasm2moon-kernel/", import.meta.url));
const aotWorkDir = process.env.WASM2MOON_AOT_DIR
  ? resolve(process.env.WASM2MOON_AOT_DIR)
  : resolve(repoRoot, "_build/pages-kernel-aot");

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

// 2. Transpile unkernel.wasm via f4ah6o/wasm2moon (Pure MoonBit) -> Async Split-ESM JS.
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
