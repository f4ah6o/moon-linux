import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import test from "node:test";
import {
  PRELOAD_ACCEL_SOURCE,
  ZYGOTE_SERVER_SOURCE,
  createMoonNodeCommands,
  evalHostJs,
  selectKernelEngine,
} from "../../docs/moon-node-runtime.mjs";

function streamOf(bytes) {
  const buf = typeof bytes === "string" ? new TextEncoder().encode(bytes) : bytes;
  return new ReadableStream({
    start(controller) {
      if (buf.byteLength > 0) controller.enqueue(buf);
      controller.close();
    },
  });
}

// Minimal valid Wasm module exporting `add(i32, i32) -> i32`.
const WASM_ADD_BYTES = new Uint8Array([
  0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
  0x01, 0x07, 0x01, 0x60, 0x02, 0x7f, 0x7f, 0x01, 0x7f,
  0x03, 0x02, 0x01, 0x00,
  0x07, 0x07, 0x01, 0x03, 0x61, 0x64, 0x64, 0x00, 0x00,
  0x0a, 0x09, 0x01, 0x07, 0x00, 0x20, 0x00, 0x20, 0x01, 0x6a, 0x0b,
]);

test("selectKernelEngine prefers native JSPI wasm when available and falls back to wasm2moon", () => {
  const jspi = selectKernelEngine({ WebAssembly: { Suspending: function () {} } });
  assert.equal(jspi.engine, "unkernel-wasm-jspi");
  assert.equal(jspi.jspi, true);

  const fallback = selectKernelEngine({ WebAssembly: {} });
  assert.equal(fallback.engine, "wasm2moon-split-esm");
  assert.equal(fallback.jspi, false);

  const forced = selectKernelEngine(
    { WebAssembly: { Suspending: function () {} } },
    { preferNativeWasm: false },
  );
  assert.equal(forced.engine, "wasm2moon-split-esm");
});

test("evalHostJs executes expressions, captures console.log, and exposes stdin/argv", async () => {
  const r1 = await evalHostJs("console.log('hi', argv[0], stdin.trim())", {
    stdinText: "world\n",
    args: ["moon"],
  });
  assert.equal(r1.stdout, "hi moon world");

  const r2 = await evalHostJs("return 21 * 2;");
  assert.equal(r2.stdout, "42");
});

test("createMoonNodeCommands wires eval, crypto, zlib, and cached wasm commands", async () => {
  const traces = [];
  const cmds = createMoonNodeCommands({ onTrace: (e) => traces.push(e) });

  // 1. moon-node-eval
  const evalOut = await cmds["moon-node-eval"]({
    pid: 42,
    args: ["-e", "console.log(stdin.toUpperCase())"],
    stdin: streamOf("hello"),
    isTTY: { stdin: false },
  });
  assert.equal(evalOut, "HELLO\n");

  // 2. moon-node-crypto
  const payload = "moon-node hybrid offload";
  const expectedSha = createHash("sha256").update(payload).digest("hex");
  const cryptoOut = await cmds["moon-node-crypto"]({
    pid: 43,
    args: ["sha256"],
    stdin: streamOf(payload),
  });
  assert.equal(cryptoOut, expectedSha + "\n");

  // 3. moon-node-zlib round-trip (raw bytes + base64 mode)
  const gzBytes = await cmds["moon-node-zlib"]({
    pid: 44,
    args: ["gzip"],
    stdin: streamOf(payload.repeat(20)),
  });
  assert.ok(gzBytes instanceof Uint8Array);
  assert.ok(gzBytes.byteLength < payload.length * 20);
  const gunzipBytes = await cmds["moon-node-zlib"]({
    pid: 45,
    args: ["gunzip"],
    stdin: streamOf(gzBytes),
  });
  assert.equal(new TextDecoder().decode(gunzipBytes), payload.repeat(20));

  const gzB64 = await cmds["moon-node-zlib"]({
    pid: 46,
    args: ["gzip", "--base64"],
    stdin: streamOf(payload),
  });
  const gunzipB64 = await cmds["moon-node-zlib"]({
    pid: 47,
    args: ["gunzip", "--base64"],
    stdin: streamOf(gzB64),
  });
  assert.equal(new TextDecoder().decode(gunzipB64), payload);

  // 4. moon-node-wasm (first run compiles, second run hits cache)
  const w1 = JSON.parse(
    await cmds["moon-node-wasm"]({
      pid: 48,
      args: ["add", "19", "23"],
      stdin: streamOf(WASM_ADD_BYTES),
    }),
  );
  assert.equal(w1.ok, true);
  assert.equal(w1.result, 42);
  assert.equal(w1.cached, false);

  const w2 = JSON.parse(
    await cmds["moon-node-wasm"]({
      pid: 49,
      args: ["add", "100", "200"],
      stdin: streamOf(WASM_ADD_BYTES),
    }),
  );
  assert.equal(w2.ok, true);
  assert.equal(w2.result, 300);
  assert.equal(w2.cached, true);

  assert.equal(traces.length, 8);
});

test("guest Zygote and preload scripts are valid CommonJS syntax", () => {
  assert.doesNotThrow(() => new Function("require", "process", "globalThis", ZYGOTE_SERVER_SOURCE));
  assert.doesNotThrow(() => new Function("require", "process", "globalThis", PRELOAD_ACCEL_SOURCE));
});
