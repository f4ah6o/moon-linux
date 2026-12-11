import { cp, mkdir, writeFile } from "node:fs/promises";
import { existsSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { dirname, resolve } from "node:path";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const demoDir = resolve(root, "demos/moon-sql");
const docsDir = resolve(root, "docs");

const candidates = process.env.DUCKDB_MBT_DIR ? [process.env.DUCKDB_MBT_DIR] : [
  resolve(root, "../duckdb.mbt"),
  resolve(root, "vendor/duckdb.mbt"),
];

const duckdbDir = candidates.find((p) => existsSync(resolve(p, "moon.mod")));
if (!duckdbDir) {
  throw new Error(
    `Could not locate f4ah6o/duckdb.mbt (checked: ${candidates.join(", ")}). ` +
      `Clone https://github.com/f4ah6o/duckdb.mbt beside moon-linux or set DUCKDB_MBT_DIR.`
  );
}

const relDuckdb = resolve(duckdbDir).replace(/\\/g, "/");
const moonWorkPath = resolve(demoDir, "moon.work");
await writeFile(
  moonWorkPath,
  `members = [\n  ".",\n  ${JSON.stringify(relDuckdb)},\n]\n`,
  "utf8"
);

for (const target of ["js", "wasm"]) {
  execFileSync("moon", ["build", "--target", target, "--release", "."], {
    cwd: demoDir,
    stdio: "inherit",
  });
}

await mkdir(docsDir, { recursive: true });
await cp(
  resolve(demoDir, "_build/js/release/build/f4ah6o/moon-sql-demo/moon-sql-demo.js"),
  resolve(docsDir, "moon-sql.mjs")
);
await cp(
  resolve(demoDir, "_build/wasm/release/build/f4ah6o/moon-sql-demo/moon-sql-demo.wasm"),
  resolve(docsDir, "moon-sql.wasm")
);
console.log("Built docs/moon-sql.mjs and docs/moon-sql.wasm from", duckdbDir);
