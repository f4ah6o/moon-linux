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
import { createWasm2MoonModule } from "../../docs/aot-host.mjs";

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
  const { exports } = await WebAssembly.instantiate(mod, {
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
