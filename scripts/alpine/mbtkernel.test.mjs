import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import { buildTar, fetchBytesWithRetry, parseTar } from "../../docs/mbtkernel/tar.mjs";
import {
  COMPARE_TASKS,
  computeCompareProgress,
  createCompareRows,
  renderCompareTableRowsHtml,
} from "../../docs/mbtkernel/compare-ui.mjs";
import {
  MountRouter,
  detectWasmGcSupport,
  normalizePath,
  patchNonStandardJsStringBuiltins,
  runNodeHost,
} from "../../docs/mbtkernel/moonc-host.mjs";
import { PROJECTS } from "../../docs/mbtkernel/projects.mjs";

function makeMemFs(initial = {}) {
  const files = new Map();
  for (const [k, v] of Object.entries(initial)) {
    const p = k.startsWith("/") ? k : "/" + k;
    files.set(p, typeof v === "string" ? new TextEncoder().encode(v) : v);
  }
  return {
    exists: (p) => files.has(p),
    stat: (p) => (files.has(p) ? { type: "file", size: files.get(p).length, mode: 0o644 } : null),
    readFile: (p) => files.get(p),
    writeFile: (p, data) => files.set(p, typeof data === "string" ? new TextEncoder().encode(data) : data),
  };
}

test("mbtkernel tar buildTar / parseTar round-trips nested paths with zero WebAssembly", () => {
  const origDesc = Object.getOwnPropertyDescriptor(globalThis, "WebAssembly");
  Object.defineProperty(globalThis, "WebAssembly", {
    configurable: true,
    get() {
      throw new Error("globalThis.WebAssembly must not be accessed");
    },
  });
  try {
    const tar = buildTar([
      { path: "work/moon.mod", data: 'name = "demo/hello"\n' },
      { path: "work/cmd/main/main.mbt", data: "fn main { println(42) }\n", mode: 0o644 },
    ]);
    const entries = parseTar(tar);
    assert.equal(entries.length, 2);
    assert.equal(entries[0].path, "work/moon.mod");
    assert.equal(new TextDecoder().decode(entries[0].data), 'name = "demo/hello"\n');
    assert.equal(entries[1].path, "work/cmd/main/main.mbt");
    assert.equal(new TextDecoder().decode(entries[1].data), "fn main { println(42) }\n");
  } finally {
    if (origDesc) Object.defineProperty(globalThis, "WebAssembly", origDesc);
  }
});

test("mbtkernel fetchBytesWithRetry recovers from transient Failed to fetch with CORS/no-store and fails fast on 404", async () => {
  const seenInits = [];
  let calls = 0;
  const bytes = await fetchBytesWithRetry("https://example.invalid/moonc-aarch64.gz", {
    baseDelayMs: 1,
    maxAttempts: 3,
    fetchImpl: async (_url, init) => {
      seenInits.push(init);
      calls += 1;
      if (calls === 1) throw new TypeError("Failed to fetch");
      return {
        ok: true,
        status: 200,
        headers: new Headers({ "content-length": "4" }),
        arrayBuffer: async () => new Uint8Array([1, 2, 3, 4]).buffer,
      };
    },
  });
  assert.deepEqual([...bytes], [1, 2, 3, 4]);
  assert.equal(calls, 2);
  assert.equal(seenInits[0].mode, "cors");
  assert.equal(seenInits[0].credentials, "omit");
  assert.equal(seenInits[0].cache, undefined);
  assert.equal(seenInits[1].cache, "no-store");

  let notFoundCalls = 0;
  await assert.rejects(
    fetchBytesWithRetry("https://example.invalid/missing", {
      baseDelayMs: 1,
      maxAttempts: 3,
      fetchImpl: async () => {
        notFoundCalls += 1;
        return { ok: false, status: 404, headers: new Headers() };
      },
    }),
    /HTTP 404/,
  );
  assert.equal(notFoundCalls, 1);
});

test("mbtkernel detectWasmGcSupport uses exact 3-byte Wasm-GC type section and never throws when WebAssembly is disabled", () => {
  const origDesc = Object.getOwnPropertyDescriptor(globalThis, "WebAssembly");
  let probedBytes = null;
  Object.defineProperty(globalThis, "WebAssembly", {
    configurable: true,
    value: {
      validate(bytes) {
        probedBytes = [...bytes];
        return true;
      },
    },
  });
  try {
    assert.equal(detectWasmGcSupport(), true);
    assert.deepEqual(probedBytes, [
      0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
      0x01, 0x03, 0x01, 0x5f, 0x00,
    ]);
  } finally {
    if (origDesc) Object.defineProperty(globalThis, "WebAssembly", origDesc);
  }

  Object.defineProperty(globalThis, "WebAssembly", {
    configurable: true,
    get() {
      throw new Error("WebAssembly disabled");
    },
  });
  try {
    assert.equal(detectWasmGcSupport(), false);
  } finally {
    if (origDesc) Object.defineProperty(globalThis, "WebAssembly", origDesc);
  }
});

test("mbtkernel patchNonStandardJsStringBuiltins rewrites wasm:js-string:hash for Safari/WebKit while preserving standard builtins", () => {
  const enc = new TextEncoder();
  const str = (s) => {
    const b = enc.encode(s);
    return [b.length, ...b];
  };
  const importBody = [
    2, // 2 imports
    ...str("wasm:js-string"), ...str("compare"), 0x00, 0x00,
    ...str("wasm:js-string"), ...str("hash"), 0x00, 0x00,
  ];
  const wasm = new Uint8Array([
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
    0x01, 0x04, 0x01, 0x60, 0x00, 0x00, // type section
    0x02, importBody.length, ...importBody, // import section
  ]);
  const copyBefore = new Uint8Array(wasm);
  const patched = patchNonStandardJsStringBuiltins(wasm);

  // Input buffer is not mutated
  assert.deepEqual([...wasm], [...copyBefore]);
  assert.equal(patched.length, wasm.length);
  const patchedBuf = Buffer.from(patched);
  assert.equal(patchedBuf.includes(Buffer.from("wasm:js-string\x07compare")), true);
  assert.equal(patchedBuf.includes(Buffer.from("wasm:js-string\x04hash")), false);
  assert.equal(patchedBuf.includes(Buffer.from("wasm_js_string\x04hash")), true);
});

test("mbtkernel compare-ui renders incremental row progress, live elapsed timer, ratio, and cancellation", () => {
  const rows = createCompareRows(COMPARE_TASKS);
  assert.equal(rows.length, 3);
  assert.deepEqual(computeCompareProgress(rows, false), { completed: 0, total: 6, pct: 5 });

  // Initial table shows all 3 rows as pending
  const initialHtml = renderCompareTableRowsHtml(rows, 1000);
  assert.match(initialHtml, /moon build --target js \(cold\)/);
  assert.match(initialHtml, /待機中/);

  // Row 0 Mode B done, Mode C running for 2.5s
  rows[0].b = { status: "done", wallMs: 800, exitCode: 0, startedAt: null };
  rows[0].c = { status: "running", wallMs: null, exitCode: null, startedAt: 1000 };
  const midProgress = computeCompareProgress(rows, true);
  assert.equal(midProgress.completed, 1);
  assert.equal(midProgress.total, 6);
  assert.ok(midProgress.pct > 10 && midProgress.pct < 50);

  const midHtml = renderCompareTableRowsHtml(rows, 3500);
  assert.match(midHtml, /class="running-row"/);
  assert.match(midHtml, /800 ms/);
  assert.match(midHtml, /実行中 2\.5 s/);
  assert.match(midHtml, /計測中\.\.\./);

  // Row 0 Mode C completes -> ratio appears immediately while rows 1 & 2 are cancelled
  rows[0].c = { status: "done", wallMs: 12000, exitCode: 0, startedAt: null };
  rows[1].b.status = "cancelled";
  rows[1].c.status = "cancelled";
  const doneRowHtml = renderCompareTableRowsHtml(rows, 15000);
  assert.match(doneRowHtml, /class="done-row"/);
  assert.match(doneRowHtml, /12,000 ms \(12\.0s\)/);
  assert.match(doneRowHtml, /15\.00×/);
  assert.match(doneRowHtml, /中止/);
});

test("mbtkernel MountRouter and pure-JS runNodeHost execute --target js output with zero WebAssembly", async () => {
  const workFs = makeMemFs({
    "/_build/js/debug/build/cmd/main/main.js": `
export const answer = 42;
console.log("Hello from pure JS:", answer);
process.stdout.write("argv=" + process.argv[2] + "\\n");
`,
  });
  const router = new MountRouter({ "/work": workFs });
  assert.equal(normalizePath("./a/../b.js", "/work"), "/work/b.js");

  const origDesc = Object.getOwnPropertyDescriptor(globalThis, "WebAssembly");
  Object.defineProperty(globalThis, "WebAssembly", {
    configurable: true,
    get() {
      throw new Error("Mode C must not access globalThis.WebAssembly");
    },
  });
  try {
    const ver = await runNodeHost({ args: ["--version"], cwd: "/work", router });
    assert.equal(ver.exitCode, 0);
    assert.match(ver.stdout, /^v\d+\./);

    const run = await runNodeHost({
      args: ["--enable-source-maps", "_build/js/debug/build/cmd/main/main.js", "ok"],
      cwd: "/work",
      router,
    });
    assert.equal(run.exitCode, 0);
    assert.equal(run.stderr, "");
    assert.equal(run.stdout, "Hello from pure JS: 42\nargv=ok\n");
  } finally {
    if (origDesc) Object.defineProperty(globalThis, "WebAssembly", origDesc);
  }
});

test("docs/index.html and docs/mbtkernel.html wire wasm2moon mbtkernel card and 3-layer comparison without copying upstream assets", async () => {
  const indexHtml = await readFile(new URL("../../docs/index.html", import.meta.url), "utf8");
  const mbtHtml = await readFile(new URL("../../docs/mbtkernel.html", import.meta.url), "utf8");
  const appJs = await readFile(new URL("../../docs/mbtkernel/app.mjs", import.meta.url), "utf8");

  assert.match(indexHtml, /href="\.\/mbtkernel\.html"/);
  assert.match(indexHtml, /https:\/\/github\.com\/bobzhang\/mbtkernel/);
  assert.match(indexHtml, /https:\/\/bobzhang\.github\.io\/mbtkernel\//);
  assert.match(indexHtml, /3 層 unwasm 比較/);
  assert.match(indexHtml, /すべて \(10\)/);

  assert.match(mbtHtml, /src="\.\/mbtkernel\/app\.mjs"/);
  assert.match(mbtHtml, /id="compare-bar-fill"/);
  assert.match(mbtHtml, /id="btn-compare-cancel"/);
  assert.match(mbtHtml, /Mode B/);
  assert.match(mbtHtml, /Mode C/);

  assert.match(appJs, /https:\/\/bobzhang\.github\.io\/mbtkernel\/assets\//);
  assert.match(appJs, /loadWasm2MoonKernel/);
  assert.match(appJs, /worker:\s*false/);
  assert.match(appJs, /jit:\s*false/);

  assert.ok(PROJECTS.hello.files["cmd/main/main.mbt"]);
  assert.ok(PROJECTS.exprlang.files["cmd/main/main.mbt"]);
});
