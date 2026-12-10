#!/usr/bin/env node
// Build and verify a synthetic, agentless K3s checkpoint.
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { resolve } from "node:path";

const args = process.argv.slice(2);
if (args.length === 1 && args[0] === "--dry-run") {
  console.log("Build and restore-check an offline K3s control plane; no node or Pods.");
  console.log("Usage: node scripts/build-k3s-snapshot.mjs [--out FILE]");
} else {
  if (args.length && (args.length !== 2 || args[0] !== "--out" || !args[1])) {
    throw new Error("Usage: node scripts/build-k3s-snapshot.mjs [--out FILE]");
  }
  const output = resolve(args[1] ?? "dist/k3s-control-plane.snap");
  const probe = fileURLToPath(new URL("./alpine/k3s-probe.mjs", import.meta.url));
  const result = spawnSync(process.execPath, [probe, "--snapshot", output], { stdio: "inherit" });
  if (result.error) throw result.error;
  process.exitCode = result.status ?? 1;
}
