#!/usr/bin/env node
// Real Alpine aarch64 Node.js hybrid probe & Zygote VM snapshot builder for `moon-linux`.
//
// Usage:
//   node scripts/alpine/node-probe.mjs [--json OUTPUT.json] [--snapshot OUTPUT.snap]
//
// Verifies all three `moon-node` execution tiers inside a real Linux 7.x guest:
//   - Tier 3: Real `linux-arm64-musl` Node.js v24 (JIT enabled) + Zygote daemon + VM snapshot
//   - Tier 1: `AF_VSOCK` host JS / crypto / zlib offload via `NODE_OPTIONS` preload
//   - Tier 2: `AF_VSOCK` host `WebAssembly.Module` direct bypass with caching
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { createReadStream, createWriteStream } from "node:fs";
import { chmod, mkdir, mkdtemp, readFile, rename, rm, writeFile } from "node:fs/promises";
import { dirname, join, resolve } from "node:path";
import { performance } from "node:perf_hooks";
import { Readable } from "node:stream";
import { pipeline } from "node:stream/promises";
import { fileURLToPath } from "node:url";
import { gzipSync } from "node:zlib";
import { createKernel, decodeSnapshot, encodeSnapshot, nodeFs } from "unkernel/node";
import {
  PRELOAD_ACCEL_SOURCE,
  ZYGOTE_SERVER_SOURCE,
  createMoonNodeCommands,
} from "../../docs/moon-node-runtime.mjs";
import { verifiedAlpineImage } from "./image.mjs";

const NODE_VERSION = "v24.24.0";
const NODE_BIN_SHA256 = "ad21bf029247e0a6b1b277beb4ed5cfb31f8b5932765bca5a2c174aefe33eecf";
const LIBGCC_APK = "libgcc-15.2.0-r5.apk";
const LIBGCC_SHA256 = "b83bc14b3e1660d66b0387077aea7e104fce3ed93bb56d05e30e4e2cdb37b473";

const cacheDir = fileURLToPath(new URL(`./.cache/node/${NODE_VERSION}/`, import.meta.url));
const nodeBinPath = join(cacheDir, "bin", "node");
const libgccPath = join(cacheDir, "usr", "lib", "libgcc_s.so.1");

// Parse CLI flags
const args = process.argv.slice(2);
let snapshotOut = null;
let jsonOut = null;
for (let i = 0; i < args.length; i++) {
  if (args[i] === "--snapshot" && args[i + 1]) {
    snapshotOut = resolve(args[++i]);
  } else if (args[i] === "--json" && args[i + 1]) {
    jsonOut = resolve(args[++i]);
  } else {
    throw new Error("Usage: node scripts/alpine/node-probe.mjs [--json FILE] [--snapshot FILE]");
  }
}

async function sha256File(filePath) {
  const hash = createHash("sha256");
  for await (const chunk of createReadStream(filePath)) hash.update(chunk);
  return hash.digest("hex");
}

async function downloadToFile(url, dest) {
  const resp = await fetch(url, {
    headers: { "User-Agent": "moon-linux-node-probe/1.0" },
    signal: AbortSignal.timeout(120_000),
  });
  if (!resp.ok || !resp.body) {
    throw new Error(`Download failed (${url}): HTTP ${resp.status}`);
  }
  await pipeline(Readable.fromWeb(resp.body), createWriteStream(dest, { flags: "wx" }));
}

async function prepareGuestNode() {
  await mkdir(cacheDir, { recursive: true });

  // 1. Pinned linux-arm64-musl Node.js binary
  let haveNode = false;
  try {
    assert.equal(await sha256File(nodeBinPath), NODE_BIN_SHA256, "Cached node SHA-256 mismatch");
    haveNode = true;
  } catch (err) {
    if (err.code !== "ENOENT") throw err;
  }
  if (!haveNode) {
    const scratch = await mkdtemp(join(cacheDir, ".dl-node-"));
    try {
      const tarball = join(scratch, "node.tar.xz");
      const url = `https://unofficial-builds.nodejs.org/download/release/${NODE_VERSION}/node-${NODE_VERSION}-linux-arm64-musl.tar.xz`;
      console.log(`Downloading ${url} ...`);
      await downloadToFile(url, tarball);
      execFileSync("tar", ["-xJf", tarball, "--strip-components=1", "-C", cacheDir], { stdio: "inherit" });
      assert.equal(await sha256File(nodeBinPath), NODE_BIN_SHA256, "Downloaded node SHA-256 mismatch");
      await chmod(nodeBinPath, 0o755);
    } finally {
      await rm(scratch, { recursive: true, force: true });
    }
  }

  // 2. Pinned Alpine 3.24 libgcc_s.so.1 (the only extra shared lib needed besides musl libc)
  let haveLibgcc = false;
  try {
    assert.equal(await sha256File(libgccPath), LIBGCC_SHA256, "Cached libgcc_s.so.1 SHA-256 mismatch");
    haveLibgcc = true;
  } catch (err) {
    if (err.code !== "ENOENT") throw err;
  }
  if (!haveLibgcc) {
    const scratch = await mkdtemp(join(cacheDir, ".dl-libgcc-"));
    try {
      const apkPath = join(scratch, LIBGCC_APK);
      const url = `https://dl-cdn.alpinelinux.org/alpine/v3.24/main/aarch64/${LIBGCC_APK}`;
      console.log(`Downloading ${url} ...`);
      await downloadToFile(url, apkPath);
      execFileSync("tar", ["-xzf", apkPath, "-C", cacheDir, "usr/lib/libgcc_s.so.1"], {
        stdio: ["ignore", "ignore", "pipe"],
      });
      assert.equal(await sha256File(libgccPath), LIBGCC_SHA256, "Downloaded libgcc_s.so.1 SHA-256 mismatch");
    } finally {
      await rm(scratch, { recursive: true, force: true });
    }
  }
}

// Minimal Wasm module: sum(n) = 1 + 2 + ... + n (wrapping i32)
const WASM_SUM_BYTES = new Uint8Array([
  0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
  0x01, 0x06, 0x01, 0x60, 0x01, 0x7f, 0x01, 0x7f,
  0x03, 0x02, 0x01, 0x00,
  0x07, 0x07, 0x01, 0x03, 0x73, 0x75, 0x6d, 0x00, 0x00,
  0x0a, 0x23, 0x01, 0x21, 0x01, 0x02, 0x7f,
  0x03, 0x40,
  0x20, 0x02, 0x20, 0x00, 0x4c,
  0x04, 0x40,
  0x20, 0x01, 0x20, 0x02, 0x6a, 0x21, 0x01,
  0x20, 0x02, 0x41, 0x01, 0x6a, 0x21, 0x02,
  0x0c, 0x01,
  0x0b,
  0x0b,
  0x20, 0x01,
  0x0b,
]);

const deadline = setTimeout(() => {
  console.error("node-probe exceeded 240s deadline.");
  process.exit(124);
}, 240_000);

let vm;
try {
  await prepareGuestNode();
  const distro = await verifiedAlpineImage();
  const commands = createMoonNodeCommands();

  const tBoot0 = performance.now();
  vm = await createKernel({ distro, memoryMiB: 1024, commands });
  const vmBootMs = Number((performance.now() - tBoot0).toFixed(1));

  const mnt = await vm.mount("/mnt/node", nodeFs(cacheDir), { readOnly: true });
  const exec = (cmd, argv = []) => vm.exec(cmd, argv, { user: "root" });
  const ok = (res) => {
    assert.equal(res.exitCode, 0, res.stderr || res.stdout);
    return res.stdout.trim();
  };

  // Stage node + libgcc + preload accel + zygote into guest tmpfs so snapshots are self-contained.
  ok(
    await exec("/bin/sh", [
      "-c",
      "mkdir -p /opt/moon-node && cp /mnt/node/bin/node /opt/moon-node/node && cp /mnt/node/usr/lib/libgcc_s.so.1 /opt/moon-node/libgcc_s.so.1 && chmod +x /opt/moon-node/node",
    ]),
  );
  await mnt.unmount();

  ok(
    await exec("/bin/sh", [
      "-c",
      `cat << 'EOF' > /opt/moon-node/accel.cjs
${PRELOAD_ACCEL_SOURCE}
EOF
cat << 'EOF' > /opt/moon-node/zygote.cjs
${ZYGOTE_SERVER_SOURCE}
EOF`,
    ]),
  );

  // 1. Direct real Node.js (JIT) warm startup
  const runRealNode = async (code, { preload = false } = {}) => {
    const t0 = performance.now();
    const envPrefix = preload
      ? "LD_LIBRARY_PATH=/opt/moon-node NODE_OPTIONS='--require /opt/moon-node/accel.cjs'"
      : "LD_LIBRARY_PATH=/opt/moon-node";
    const res = await exec("/bin/sh", [
      "-c",
      `${envPrefix} /opt/moon-node/node -e "$1"`,
      "sh",
      code,
    ]);
    return {
      exitCode: res.exitCode,
      wallMs: Number((performance.now() - t0).toFixed(1)),
      stdout: res.stdout.trim(),
      stderr: res.stderr.trim(),
    };
  };

  const coldStart = await runRealNode("console.log(process.version)");
  assert.equal(coldStart.exitCode, 0, coldStart.stderr);
  assert.equal(coldStart.stdout, NODE_VERSION);

  const warmStart = await runRealNode("console.log('ok')");
  assert.equal(warmStart.exitCode, 0, warmStart.stderr);

  // 2. Verify Tier 1 & Tier 2 AF_VSOCK offload invoked transparently from real guest Node.js
  const hybridCheckCode = `
const wasm = new Uint8Array(${JSON.stringify(Array.from(WASM_SUM_BYTES))});
const evalRes = __moonNode.evalHost("return 21 * 2;");
const shaRes = __moonNode.sha256Host(Buffer.from("moon-node"));
const gz = __moonNode.gzipHost(Buffer.from("hello ".repeat(50)));
const ungz = __moonNode.gunzipHost(gz).toString("utf8");
const w1 = __moonNode.wasmCall(wasm, "sum", [50000000]);
const w2 = __moonNode.wasmCall(wasm, "sum", [50000000]);
console.log(JSON.stringify({ evalRes, shaRes, gzLen: gz.length, ungzOk: ungz === "hello ".repeat(50), w1, w2 }));
`.trim();
  const hybridCheck = await runRealNode(hybridCheckCode, { preload: true });
  assert.equal(hybridCheck.exitCode, 0, hybridCheck.stderr);
  const hybridParsed = JSON.parse(hybridCheck.stdout);
  assert.equal(hybridParsed.evalRes, "42");
  assert.equal(hybridParsed.shaRes, createHash("sha256").update("moon-node").digest("hex"));
  assert.equal(hybridParsed.ungzOk, true);
  assert.equal(hybridParsed.w1.result, 1333106752);
  assert.equal(hybridParsed.w2.cached, true);

  // 3. Start real Node.js Zygote daemon (with preload accelerator active)
  const tZyg0 = performance.now();
  ok(
    await exec("/bin/sh", [
      "-c",
      `LD_LIBRARY_PATH=/opt/moon-node NODE_OPTIONS='--require /opt/moon-node/accel.cjs' nohup /opt/moon-node/node /opt/moon-node/zygote.cjs </dev/null >/tmp/zygote.log 2>&1 &
for i in $(seq 1 120); do [ -f /tmp/moon-node-zygote.ready ] && echo READY && exit 0; sleep 0.1; done
cat /tmp/zygote.log >&2; exit 1`,
    ]),
  );
  const zygoteBootMs = Number((performance.now() - tZyg0).toFixed(1));

  const queryZygote = async (targetVm, payload) => {
    const t0 = performance.now();
    const res = await targetVm.exec("/bin/sh", [
      "-c",
      `printf '%s\\n' "$1" | nc 127.0.0.1 18080`,
      "sh",
      JSON.stringify(payload),
    ]);
    assert.equal(res.exitCode, 0, res.stderr);
    return {
      wallMs: Number((performance.now() - t0).toFixed(1)),
      response: JSON.parse(res.stdout.trim()),
    };
  };

  const zygotePing = await queryZygote(vm, { op: "ping" });
  assert.equal(zygotePing.response.ok, true);
  assert.equal(zygotePing.response.node, NODE_VERSION);

  const zygoteEval = await queryZygote(vm, { op: "eval", code: "1 + 1" });
  assert.equal(zygoteEval.response.value, 2);

  // 4. Snapshot + Restore verification (always verified; written to disk if --snapshot is given)
  const tSnap0 = performance.now();
  const snapState = await vm.snapshot({ stop: true });
  await vm.exited;
  const snapBytes = encodeSnapshot(snapState);
  const snapCreateMs = Number((performance.now() - tSnap0).toFixed(1));
  const snapGzipMiB = Number((gzipSync(snapBytes, { level: 6 }).byteLength / 1048576).toFixed(2));

  const tRest0 = performance.now();
  vm = await createKernel({
    distro,
    restore: decodeSnapshot(snapBytes),
    commands,
  });
  const snapRestoreMs = Number((performance.now() - tRest0).toFixed(1));

  const postRestoreEval = await queryZygote(vm, { op: "eval", code: "20 + 22" });
  assert.equal(postRestoreEval.response.value, 42);

  const postRestoreHostOffload = await queryZygote(vm, {
    op: "eval",
    code: "__moonNode.evalHost('return 6 * 7;')",
  });
  assert.equal(postRestoreHostOffload.response.value, "42");

  if (snapshotOut) {
    await mkdir(dirname(snapshotOut), { recursive: true });
    const tmp = `${snapshotOut}.tmp-${process.pid}`;
    await writeFile(tmp, snapBytes);
    await rename(tmp, snapshotOut);
    console.log(`Saved verified Zygote snapshot: ${snapshotOut}`);
  }

  const report = {
    env: {
      hostNode: process.version,
      guestNode: `${NODE_VERSION} (linux-arm64-musl)`,
      distro: "Alpine 3.24.4 aarch64 (unkernel)",
    },
    vmBootMs,
    coldStartMs: coldStart.wallMs,
    warmStartMs: warmStart.wallMs,
    hybridOffload: {
      wallMs: hybridCheck.wallMs,
      wasmFirstExecMs: hybridParsed.w1.execMs,
      wasmCachedExecMs: hybridParsed.w2.execMs,
      wasmCacheHit: hybridParsed.w2.cached,
    },
    zygote: {
      bootMs: zygoteBootMs,
      pingMs: zygotePing.wallMs,
      evalMs: zygoteEval.wallMs,
    },
    snapshot: {
      createMs: snapCreateMs,
      rawMiB: Number((snapBytes.byteLength / 1048576).toFixed(2)),
      gzipMiB: snapGzipMiB,
      restoreMs: snapRestoreMs,
      postRestoreEvalMs: postRestoreEval.wallMs,
      postRestoreHostOffloadMs: postRestoreHostOffload.wallMs,
    },
  };

  if (jsonOut) {
    await mkdir(dirname(jsonOut), { recursive: true });
    await writeFile(jsonOut, JSON.stringify(report, null, 2) + "\n");
  }
  console.log(JSON.stringify(report, null, 2));
  console.log("PASS: real Node.js + Zygote snapshot + AF_VSOCK hybrid offload verified.");
} finally {
  await vm?.stop();
  clearTimeout(deadline);
}
