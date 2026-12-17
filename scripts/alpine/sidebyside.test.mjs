import { webcrypto } from "node:crypto";
if (!globalThis.crypto) globalThis.crypto = webcrypto;
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import {
  BROWSERS,
  DEFAULT_BROWSER_IDS,
  flagError,
  flagLines,
} from "../../docs/sidebyside/browsers.mjs";
import { checkHash, nix32Decode, parseListing, parseNar } from "../../docs/sidebyside/nar.mjs";
import { decodeFrames, encodeFrame } from "../../docs/sidebyside/ws.mjs";
import { createWasm2MoonModule, instantiateWasm2MoonModule } from "../../docs/aot-host.mjs";

function narStr(s) {
  const bytes = typeof s === "string" ? new TextEncoder().encode(s) : s;
  const padded = Math.ceil(bytes.length / 8) * 8;
  const out = new Uint8Array(8 + padded);
  new DataView(out.buffer).setBigUint64(0, BigInt(bytes.length), true);
  out.set(bytes, 8);
  return out;
}

function concatBytes(parts) {
  const total = parts.reduce((n, p) => n + p.length, 0);
  const out = new Uint8Array(total);
  let off = 0;
  for (const p of parts) {
    out.set(p, off);
    off += p.length;
  }
  return out;
}

test("sidebyside browser definitions and flag validation", () => {
  assert.deepEqual(DEFAULT_BROWSER_IDS, ["firefox", "chromium", "epiphany"]);
  assert.equal(BROWSERS.length, 5);

  assert.equal(flagError("pref", "fission.autostart=false"), null);
  assert.equal(flagError("pref", 'services.settings.server="data:,x"'), null);
  assert.ok(flagError("pref", "bad.pref=unquoted"));

  assert.equal(flagError("switch", "--disable-gpu"), null);
  assert.equal(flagError("switch", "--user-agent=foo"), null);
  assert.ok(flagError("switch", "no-dashes"));

  assert.equal(flagError("env", "GSK_RENDERER=cairo"), null);
  assert.ok(flagError("env", "123BAD=1"));

  assert.deepEqual(flagLines("# comment\n\n  --flag \n"), ["--flag"]);

  const ff = BROWSERS.find((b) => b.id === "firefox");
  assert.deepEqual(ff.console("console.warn: hello"), { level: "warn", text: "hello" });

  const ch = BROWSERS.find((b) => b.id === "chromium");
  assert.deepEqual(ch.console('[1:2:000:INFO:CONSOLE(10)] "hi", source: https://example.com (10)'), {
    level: "log",
    text: "hi  (https://example.com (10))",
  });
});

test("sidebyside NAR parser, listing parser, and nix32 SHA-256 verification", async () => {
  const sampleNar = concatBytes([
    narStr("nix-archive-1"),
    narStr("("),
    narStr("type"),
    narStr("directory"),
    narStr("entry"),
    narStr("("),
    narStr("name"),
    narStr("hello.txt"),
    narStr("node"),
    narStr("("),
    narStr("type"),
    narStr("regular"),
    narStr("contents"),
    narStr("moon-linux"),
    narStr(")"),
    narStr(")"),
    narStr(")"),
  ]);

  const tree = parseNar(sampleNar);
  assert.equal(tree.get("").type, "dir");
  assert.deepEqual(tree.get("").entries, ["hello.txt"]);
  assert.equal(new TextDecoder().decode(tree.get("hello.txt").data), "moon-linux");

  const listing = parseListing({
    root: {
      type: "directory",
      entries: {
        bin: {
          type: "directory",
          entries: {
            run: { type: "regular", size: 42, executable: true },
          },
        },
        link: { type: "symlink", target: "bin/run" },
      },
    },
  });
  assert.equal(listing.get("bin/run").executable, true);
  assert.equal(listing.get("link").target, "bin/run");

  // SHA-256("") in Nix base-32
  const emptySha256Nix32 = "0mdqa9w1p6cmli6976v4wi0sw9r4p5prkj7lzfd1877wk11c9c73";
  assert.equal(nix32Decode(emptySha256Nix32).length, 32);
  await checkHash(new Uint8Array(0), `sha256:${emptySha256Nix32}`, "empty");
});

test("sidebyside WebSocket frame codec round-trip", () => {
  const mask = new Uint8Array([1, 2, 3, 4]);
  const encoded = encodeFrame(1, new TextEncoder().encode("ping"), mask);
  assert.equal(encoded[0], 0x81);
  assert.equal(encoded[1], 0x84);

  // Unmasked server frame
  const serverFrame = new Uint8Array([0x81, 0x04, 0x70, 0x6f, 0x6e, 0x67]);
  const { frames, rest } = decodeFrames(serverFrame);
  assert.equal(frames.length, 1);
  assert.equal(new TextDecoder().decode(frames[0].payload), "pong");
  assert.equal(rest.length, 0);
});

test("aot-host supports synchronous wasm2moon Split-ESM modules with env_* imports and internal memory (wland path)", async () => {
  let calledWith = null;
  const splitIndex = {
    ASYNC_MODE: false,
    EXPORTS: {
      wland_version: ["fn_sig_0", 0],
      ping_host: ["fn_sig_1", 0],
    },
    GLOBAL_EXPORTS: {
      g_stack: "g_0",
    },
    createRuntime({ host }) {
      const memData = new Uint8Array(65536);
      return {
        mem: { data: memData, pages: 1, max_pages: 16 },
        g_0: 4096,
        fn_sig_0: [() => 1],
        fn_sig_1: [(rt, x) => host.env_js_notify(rt, x)],
      };
    },
  };

  const mod = createWasm2MoonModule({ splitIndex });
  const { exports } = await instantiateWasm2MoonModule(mod, {
    env: {
      js_notify(x) {
        calledWith = x;
        return x * 2;
      },
    },
  });

  // Synchronous return value (not a Promise)
  assert.equal(exports.wland_version(), 1);
  assert.equal(exports.ping_host(21), 42);
  assert.equal(calledWith, 21);
  assert.equal(exports.memory.buffer.byteLength, 65536);
  assert.equal(exports.g_stack.value, 4096);
});

test("THIRD_PARTY_NOTICES.md includes required upstream attributions", async () => {
  const notices = await readFile(new URL("../../THIRD_PARTY_NOTICES.md", import.meta.url), "utf8");
  for (const required of [
    "michidk/sidebyside",
    "Michael Lohr",
    "MIT OR Apache-2.0",
    "fzakaria/trynix",
    "Farid Zakaria",
    "pithings/wland",
    "MPL-2.0",
    "Pooya Parsa",
    "101arrowz/fzstd",
    "Arjun Barrett",
    "pithings/unkernel",
    "cache.nixos.org",
  ]) {
    assert.ok(notices.includes(required), `THIRD_PARTY_NOTICES.md missing "${required}"`);
  }
});

test("build_split_js.py computes unsigned Wasm memory page count for 2048 MiB+ heaps", async () => {
  const pySrc = await readFile(new URL("../aot/build_split_js.py", import.meta.url), "utf8");
  assert.doesNotMatch(pySrc, /memData\.byteLength\s*>>\s*16/);
  assert.match(pySrc, /Math\.floor\(memData\.byteLength \/ 65536\)/);
});

test("build_split_js.py clears stale cross-chunk call aliases when _func is redefined", async () => {
  const pySrc = await readFile(new URL("../aot/build_split_js.py", import.meta.url), "utf8");
  const popMatches = pySrc.match(/func_direct_alias\.pop\(fvar,\s*None\)/g) || [];
  assert.ok(popMatches.length >= 2, "expected func_direct_alias.pop(fvar, None) for non-elided slot and indirect calls");
});

test("sidebyside iOS/mobile defaults to single lightweight browser and exposes Copy Log + error stack", async () => {
  const sbsHtml = await readFile(new URL("../../docs/sidebyside.html", import.meta.url), "utf8");
  const vmHtml = await readFile(new URL("../../docs/sidebyside-vm.html", import.meta.url), "utf8");
  const vmMain = await readFile(new URL("../../docs/sidebyside/vm-main.mjs", import.meta.url), "utf8");
  const aotHost = await readFile(new URL("../../docs/aot-host.mjs", import.meta.url), "utf8");

  assert.match(sbsHtml, /defaultBrowsers = isMobileDevice \? \["netsurf"\]/);
  assert.match(sbsHtml, /id="btn-console-copy"/);
  assert.match(vmHtml, /id="btn-copy-log"/);
  assert.match(vmMain, /copyBootLog/);
  assert.match(vmMain, /formatErrorDetail/);
  assert.match(vmMain, /booted\.exited\.then\(\(\{ kind, reason, error \}\)/);
  assert.match(aotHost, /instanceof SharedArrayBuffer/);
});

test("fetch-nar avoids iOS Web Worker crashes with in-thread fzstd fallback and safe cache cloning", async () => {
  const fetchNarSrc = await readFile(new URL("../../docs/sidebyside/fetch-nar.mjs", import.meta.url), "utf8");
  assert.match(fetchNarSrc, /new Response\(bytes\.slice\(\)\)/);
  assert.match(fetchNarSrc, /decodeZstdInThread/);
  assert.match(fetchNarSrc, /workerDisabled = isMobileDevice \|\| typeof Worker === "undefined"/);
  assert.match(fetchNarSrc, /workerCrashed:\s*true/);
  assert.match(fetchNarSrc, /e\?\.message \|\| e\?\.type \|\| "worker error"/);
});

test("gui preloads wasm2moon-wland and vm-main logs boot-watch progress and wlandr.log", async () => {
  const guiSrc = await readFile(new URL("../../docs/sidebyside/gui.mjs", import.meta.url), "utf8");
  const vmMain = await readFile(new URL("../../docs/sidebyside/vm-main.mjs", import.meta.url), "utf8");

  assert.match(guiSrc, /const wlandAssets = preloadWasm2MoonWland\(\);/);
  assert.match(guiSrc, /Wayland relay connected to host compositor/);
  assert.match(guiSrc, /Wayland windows:/);
  assert.match(vmMain, /\[boot-watch\]/);
  assert.match(vmMain, /\/run\/user\/0\/wlandr\.log/);
});

test("build_split_js.py patches Memory::fill and Memory::copy with unsigned 32-bit offsets for 2048 MiB boundary", async () => {
  const { execFileSync } = await import("node:child_process");
  const { mkdtemp, writeFile, rm } = await import("node:fs/promises");
  const { tmpdir } = await import("node:os");
  const { join } = await import("node:path");
  const { fileURLToPath } = await import("node:url");

  const dir = await mkdtemp(join(tmpdir(), "moon-linux-dv-"));
  try {
    const chunkPath = join(dir, "chunk_000.mjs");
    const rawChunk = [
      "function _M0MP36f4ah6o21moon_2dlinux_2dkernel2rt6Memory4fill(self, dst, val, len) {",
      "  throw new Error('fallback should not run when dv is present');",
      "}",
      "function _M0MP36f4ah6o21moon_2dlinux_2dkernel2rt6Memory4copy(self, dst, src, len) {",
      "  throw new Error('fallback should not run when dv is present');",
      "}",
      "export { _M0MP36f4ah6o21moon_2dlinux_2dkernel2rt6Memory4fill as fill, _M0MP36f4ah6o21moon_2dlinux_2dkernel2rt6Memory4copy as copy };",
    ].join("\n") + "\n";
    await writeFile(chunkPath, rawChunk);

    const pyScript = [
      "import sys",
      `sys.path.insert(0, ${JSON.stringify(fileURLToPath(new URL("../aot", import.meta.url)))})`,
      "import build_split_js as b",
      `n = b.apply_dataview_memory(${JSON.stringify(dir)}, ["chunk_000"])`,
      "assert n == 2, f'expected 2 patched methods, got {n}'",
    ].join("\n");
    execFileSync("python3", ["-c", pyScript], { stdio: "pipe" });

    const mod = await import(`file://${chunkPath}`);
    // Simulate a 2048 MiB (0x80000000) memory object without allocating 2 GiB in CI
    const recorded = [];
    const fakeMem = {
      byte_len: 0x80000000,
      dv: true,
      data: {
        fill(val, start, end) {
          recorded.push({ op: "fill", val, start, end });
        },
        copyWithin(dst, src, end) {
          recorded.push({ op: "copyWithin", dst, src, end });
        },
      },
    };
    // Exact 2048 MiB top-of-RAM boundary: dst + len === 0x80000000 (would overflow signed i32 to -2147483648)
    mod.fill(fakeMem, 0x7ff00000, 0x1ab, 0x100000);
    mod.copy(fakeMem, 0x7ff00000, 0x7fe00000, 0x100000);
    assert.deepEqual(recorded, [
      { op: "fill", val: 0xab, start: 0x7ff00000, end: 0x80000000 },
      { op: "copyWithin", dst: 0x7ff00000, src: 0x7fe00000, end: 0x7ff00000 },
    ]);
    // Out-of-bounds by 1 byte past 2048 MiB must trap
    assert.throws(() => mod.fill(fakeMem, 0x7ff00000, 0, 0x100001), RangeError);
    assert.throws(() => mod.copy(fakeMem, 0x7ff00000, 0, 0x100001), RangeError);
    // 0-length fill at exact end is valid per Wasm spec; 1 byte past end traps
    mod.fill(fakeMem, 0x80000000 | 0, 0, 0);
    assert.throws(() => mod.fill(fakeMem, (0x80000001 | 0), 0, 0), RangeError);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});

test("emitter_rt.mbt handles 2048 MiB end boundary in Memory::fill and mem_addr", async () => {
  const rtSrc = await readFile(new URL("../../deps/wasm2moon/emitter_rt.mbt", import.meta.url), "utf8");
  assert.match(rtSrc, /if sum > 0x7FFFFFF[0F]UL/);
  assert.match(rtSrc, /if d_u \+ n_u > self\.byte_len\.to_uint64\(\)/);
});

test("sidebyside.html overrides demos-common main constraints so browser panes lay out horizontally", async () => {
  const sbsHtml = await readFile(new URL("../../docs/sidebyside.html", import.meta.url), "utf8");
  assert.match(sbsHtml, /main\.sbs-workspace\s*\{[\s\S]*width:\s*100%;[\s\S]*max-width:\s*none;[\s\S]*margin:\s*0;[\s\S]*padding:\s*0;/);
  assert.match(sbsHtml, /grid-template-columns:\s*repeat\(auto-fit,\s*minmax\(min\(320px,\s*100%\),\s*1fr\)\)/);
});

test("fetchNar retries transient network and 5xx failures and fails fast on 404", async () => {
  const { fetchNar } = await import("../../docs/sidebyside/fetch-nar.mjs");
  const payload = new Uint8Array([1, 2, 3, 4]);
  const digestBytes = new Uint8Array(await crypto.subtle.digest("SHA-256", payload));
  const NIX32 = "0123456789abcdfghijklmnpqrsvwxyz";
  let nix32 = "";
  const len = Math.floor((digestBytes.length * 8 + 4) / 5);
  for (let n = len - 1; n >= 0; n--) {
    const b = n * 5;
    const i = b >> 3;
    const j = b & 7;
    const c = (digestBytes[i] >> j) | (i + 1 < digestBytes.length ? digestBytes[i + 1] << (8 - j) : 0);
    nix32 += NIX32[c & 0x1f];
  }
  const info = {
    url: "https://cache.nixos.org/nar/test.nar",
    fileSize: payload.length,
    narSize: payload.length,
    compression: "none",
    narHash: `sha256:${nix32}`,
  };

  const origFetch = globalThis.fetch;
  try {
    let calls = 0;
    globalThis.fetch = async () => {
      calls++;
      if (calls === 1) throw new TypeError("Failed to fetch");
      if (calls === 2) return { ok: false, status: 503 };
      return { ok: true, status: 200, arrayBuffer: async () => payload.buffer.slice(0) };
    };
    const out = await fetchNar(info, "test-pkg", { maxAttempts: 4, baseDelayMs: 1 });
    assert.equal(calls, 3);
    assert.deepEqual(out, payload);

    let notFoundCalls = 0;
    globalThis.fetch = async () => {
      notFoundCalls++;
      return { ok: false, status: 404 };
    };
    await assert.rejects(
      () => fetchNar(info, "missing-pkg", { maxAttempts: 4, baseDelayMs: 1 }),
      /missing-pkg: HTTP 404/,
    );
    assert.equal(notFoundCalls, 1);
  } finally {
    globalThis.fetch = origFetch;
  }
});

test("sidebyside startup prefetching, byte-weighted decoders, and non-blocking Wisp warmup are configured", async () => {
  const fetchNarSrc = await readFile(new URL("../../docs/sidebyside/fetch-nar.mjs", import.meta.url), "utf8");
  const storeSrc = await readFile(new URL("../../docs/sidebyside/store.mjs", import.meta.url), "utf8");
  const vmMainSrc = await readFile(new URL("../../docs/sidebyside/vm-main.mjs", import.meta.url), "utf8");

  assert.match(fetchNarSrc, /queuedBytes/);
  assert.match(fetchNarSrc, /DOWNLOAD_MAX_ATTEMPTS\s*=\s*4/);
  assert.match(storeSrc, /const PARALLEL = 8;/);
  assert.match(storeSrc, /const PREFETCH_MAX_BYTES = 16 \* 2 \*\* 20;/);
  assert.match(vmMainSrc, /STARTUP_WARM_MAX_BYTES/);
  assert.match(vmMainSrc, /for \(const path of warmPaths\) store\.prefetch\(path, false\)/);
  assert.doesNotMatch(vmMainSrc, /await networkReady;/);
});
