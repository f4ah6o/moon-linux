/**
 * Host bridges for running MoonBit (mbtkernel workflow) on wasm2moon unkernel:
 *   1. MountRouter        — multi-mount virtual path resolver over unkernel MemoryFs
 *   2. runNodeHost        — 100% pure-JS host `node` runner for `--target js` (zero WebAssembly API)
 *   3. compileMooncModule / runMooncWasm — opt-in Mode B host `moonc.wasm` (Wasm-GC) bridge
 *   4. runMoonrunHost     — opt-in Wasm-GC host runner for `--target wasm-gc`
 *
 * Mode C (100% Wasm-less) uses ONLY MountRouter + runNodeHost + guest aarch64 moonc,
 * never touching globalThis.WebAssembly.
 */

const textDecoder = new TextDecoder("utf-8", { ignoreBOM: true });
const textEncoder = new TextEncoder();

const MATH_IMPORTS = {
  cos: Math.cos,
  sin: Math.sin,
  tan: Math.tan,
  acos: Math.acos,
  asin: Math.asin,
  atan: Math.atan,
  cosh: Math.cosh,
  sinh: Math.sinh,
  tanh: Math.tanh,
  acosh: Math.acosh,
  asinh: Math.asinh,
  atanh: Math.atanh,
  cbrt: Math.cbrt,
  exp: Math.exp,
  expm1: Math.expm1,
  log: Math.log,
  log1p: Math.log1p,
  log2: Math.log2,
  log10: Math.log10,
  atan2: Math.atan2,
  hypot: Math.hypot,
  pow: Math.pow,
  fmod: (a, b) => a % b,
};

const TYPED_ARRAYS = [
  Float32Array,
  Float64Array,
  Int8Array,
  Uint8Array,
  Int16Array,
  Uint16Array,
  Int32Array,
  Int32Array,
  Int32Array,
  Int32Array,
  Float32Array,
  Float64Array,
  Uint8Array,
  Uint16Array,
  Uint8ClampedArray,
];

function hashMix(h, d) {
  d = Math.imul(d, 0xcc9e2d51 | 0);
  d = (d << 15) | (d >>> 17);
  d = Math.imul(d, 0x1b873593);
  h ^= d;
  h = (h << 13) | (h >>> 19);
  return (((h + (h << 2)) | 0) + (0xe6546b64 | 0)) | 0;
}

function hashString(h, s) {
  for (let i = 0; i < s.length; i++) h = hashMix(h, s.charCodeAt(i));
  return h ^ s.length;
}

const STRING_BUILTINS_FALLBACK = {
  test: (a) => +(typeof a === "string"),
  compare: (a, b) => (a < b ? -1 : +(a > b)),
  hash: hashString,
  decodeStringFromUTF8Array: () => "",
  encodeStringToUTF8Array: () => 0,
  fromCharCodeArray: () => "",
};

const COMPILE_OPTIONS = {
  builtins: ["js-string", "text-decoder", "text-encoder"],
};

const STANDARD_JS_STRING_BUILTINS = new Set([
  "cast",
  "test",
  "fromCharCodeArray",
  "intoCharCodeArray",
  "fromCharCode",
  "fromCodePoint",
  "charCodeAt",
  "codePointAt",
  "length",
  "concat",
  "substring",
  "equals",
  "compare",
]);

function readUleb128(buf, pos) {
  let val = 0;
  let shift = 0;
  for (;;) {
    const b = buf[pos++];
    val |= (b & 0x7f) << shift;
    if ((b & 0x80) === 0) return [val, pos];
    shift += 7;
  }
}

/**
 * Safari/WebKit strictly validates `builtins: ["js-string"]` and rejects
 * non-standard imports under the `"wasm:js-string"` namespace (such as
 * wasm_of_ocaml's `"wasm:js-string":"hash"`) with:
 *   "import wasm:js-string:hash is not a valid builtin reference".
 *
 * Rewrites only non-standard `"wasm:js-string"` imports in the Wasm import
 * section to the same-length `"wasm_js_string"` module name (14 bytes -> 14 bytes)
 * so standard builtins stay native while custom helpers bind cleanly via JS imports.
 */
export function patchNonStandardJsStringBuiltins(inputBytes) {
  const bytes = inputBytes instanceof Uint8Array ? new Uint8Array(inputBytes) : new Uint8Array(inputBytes);
  if (bytes.length < 8 || bytes[0] !== 0x00 || bytes[1] !== 0x61 || bytes[2] !== 0x73 || bytes[3] !== 0x6d) {
    return bytes;
  }
  const replacement = textEncoder.encode("wasm_js_string"); // 14 bytes, same length as "wasm:js-string"
  let pos = 8;
  while (pos < bytes.length) {
    const secId = bytes[pos++];
    const [secLen, secStart] = readUleb128(bytes, pos);
    const secEnd = secStart + secLen;
    if (secEnd > bytes.length) break;
    if (secId === 2) {
      let [count, p] = readUleb128(bytes, secStart);
      for (let i = 0; i < count && p < secEnd; i++) {
        const [modLen, modStart] = readUleb128(bytes, p);
        const modEnd = modStart + modLen;
        const modName = textDecoder.decode(bytes.subarray(modStart, modEnd));
        const [fieldLen, fieldStart] = readUleb128(bytes, modEnd);
        const fieldEnd = fieldStart + fieldLen;
        const fieldName = textDecoder.decode(bytes.subarray(fieldStart, fieldEnd));
        p = fieldEnd;

        if (modName === "wasm:js-string" && !STANDARD_JS_STRING_BUILTINS.has(fieldName)) {
          bytes.set(replacement, modStart);
        }

        const kind = bytes[p++];
        if (kind === 0) {
          [, p] = readUleb128(bytes, p);
        } else if (kind === 1) {
          p += 1; // reftype
          let flags;
          [flags, p] = readUleb128(bytes, p);
          [, p] = readUleb128(bytes, p);
          if (flags & 1) [, p] = readUleb128(bytes, p);
        } else if (kind === 2) {
          let flags;
          [flags, p] = readUleb128(bytes, p);
          [, p] = readUleb128(bytes, p);
          if (flags & 1) [, p] = readUleb128(bytes, p);
        } else if (kind === 3) {
          p += 2; // valtype + mutability
        } else if (kind === 4) {
          p += 1; // tag attribute
          [, p] = readUleb128(bytes, p);
        } else {
          break;
        }
      }
      break;
    }
    pos = secEnd;
  }
  return bytes;
}

class MooncExit {
  constructor(code) {
    this.code = code;
  }
}

class NodeHostExit {
  constructor(code) {
    this.code = code;
  }
}

function posixError(code, errno, syscall, path) {
  const err = new Error(`${code}: ${syscall} '${path}'`);
  err.code = code;
  err.errno = errno;
  err.syscall = syscall;
  err.path = path;
  return err;
}

export function normalizePath(p, cwd = "/") {
  const combined = p.startsWith("/") ? p : `${cwd === "/" ? "" : cwd}/${p}`;
  const parts = combined.split("/");
  const stack = [];
  for (const part of parts) {
    if (!part || part === ".") continue;
    if (part === "..") stack.pop();
    else stack.push(part);
  }
  return "/" + stack.join("/");
}

/**
 * Multi-mount adapter over unkernel MemoryFs instances.
 */
export class MountRouter {
  constructor(mountMap) {
    this.mounts = Object.entries(mountMap)
      .map(([prefix, fs]) => ({
        prefix: prefix.endsWith("/") && prefix.length > 1 ? prefix.slice(0, -1) : prefix,
        fs,
      }))
      .sort((a, b) => b.prefix.length - a.prefix.length);
  }

  resolve(absPath) {
    for (const m of this.mounts) {
      if (absPath === m.prefix) {
        return { fs: m.fs, rel: "/" };
      }
      if (absPath.startsWith(m.prefix + "/")) {
        return { fs: m.fs, rel: absPath.slice(m.prefix.length) };
      }
    }
    return null;
  }

  resolveFollowingLinks(absPath, followLast = true, depth = 0) {
    if (depth > 16) throw posixError("ELOOP", -40, "stat", absPath);
    const m = this.resolve(absPath);
    if (!m) return null;
    if (followLast) {
      try {
        const attr = m.fs.stat(m.rel);
        if (attr && attr.type === "symlink") {
          const target = m.fs.readlink(m.rel);
          const dir = absPath.slice(0, absPath.lastIndexOf("/")) || "/";
          return this.resolveFollowingLinks(normalizePath(target, dir), true, depth + 1);
        }
      } catch {
        // fall through
      }
    }
    return m;
  }
}

/**
 * Safely detects whether native WebAssembly + Wasm-GC is available for Mode B
 * (hybrid host moonc.wasm). Never throws even when globalThis.WebAssembly is disabled.
 */
export function detectWasmGcSupport() {
  try {
    const wa = globalThis.WebAssembly;
    if (!wa || typeof wa.validate !== "function") return false;
    // Minimal valid Wasm-GC module declaring a single empty struct type
    const gcProbe = new Uint8Array([
      0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
      0x01, 0x03, 0x01, 0x5f, 0x00,
    ]);
    return wa.validate(gcProbe);
  } catch {
    return false;
  }
}

/**
 * Pure-JS host `node` runner for `moon run --target js` and `moon test --target js`.
 * Enables Mode C (100% Wasm-less end-to-end build + run + test) with zero WebAssembly API usage.
 */
export async function runNodeHost({ args = [], cwd = "/work", env = {}, router }) {
  if (args.includes("--version") || args.includes("-v")) {
    return { exitCode: 0, stdout: "v22.0.0\n", stderr: "" };
  }

  let evalCode = null;
  let scriptPath = null;
  let scriptArgs = [];
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if ((a === "-e" || a === "--eval") && i + 1 < args.length) {
      evalCode = args[++i];
      scriptArgs = args.slice(i + 1);
      break;
    }
    if (a.startsWith("-")) {
      // Skip Node flags such as --enable-source-maps or --input-type=module
      continue;
    }
    scriptPath = a;
    scriptArgs = args.slice(i + 1);
    break;
  }

  let source = evalCode;
  let resolvedAbs = cwd;
  if (source === null) {
    if (!scriptPath) {
      return { exitCode: 1, stdout: "", stderr: `node-host: missing script argument (${args.join(" ")})\n` };
    }
    resolvedAbs = normalizePath(scriptPath, cwd);
    const target = router.resolveFollowingLinks(resolvedAbs, true);
    if (!target || !target.fs.exists(target.rel)) {
      return { exitCode: 1, stdout: "", stderr: `node-host: file not found: ${resolvedAbs}\n` };
    }
    source = textDecoder.decode(target.fs.readFile(target.rel));
  }

  // Strip shebang if present
  if (source.startsWith("#!")) {
    const nl = source.indexOf("\n");
    source = nl >= 0 ? source.slice(nl + 1) : "";
  }

  const outChunks = [];
  const errChunks = [];
  const formatVal = (v) => (typeof v === "string" ? v : String(v));

  const capturedConsole = {
    log: (...xs) => outChunks.push(xs.map(formatVal).join(" ") + "\n"),
    info: (...xs) => outChunks.push(xs.map(formatVal).join(" ") + "\n"),
    warn: (...xs) => errChunks.push(xs.map(formatVal).join(" ") + "\n"),
    error: (...xs) => errChunks.push(xs.map(formatVal).join(" ") + "\n"),
  };

  const fakeProcess = {
    argv: ["node", resolvedAbs, ...scriptArgs],
    env: { ...env },
    cwd: () => cwd,
    platform: "linux",
    arch: "arm64",
    version: "v22.0.0",
    versions: { node: "22.0.0" },
    stdout: {
      write(chunk) {
        outChunks.push(typeof chunk === "string" ? chunk : textDecoder.decode(chunk));
        return true;
      },
    },
    stderr: {
      write(chunk) {
        errChunks.push(typeof chunk === "string" ? chunk : textDecoder.decode(chunk));
        return true;
      },
    },
    exit(code = 0) {
      throw new NodeHostExit(Number(code) || 0);
    },
  };

  let exitCode = 0;
  // Strip top-level ESM export keywords so plain Function evaluation can execute
  // MoonBit's `--target js` output synchronously without touching Blob/network or Wasm.
  const runnable = source
    .replace(/^\s*export\s+(?=(?:async\s+)?function\b|const\b|let\b|var\b|class\b)/gm, "")
    .replace(/^\s*export\s*\{[^}]*\}\s*;?\s*$/gm, "");

  try {
    const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;
    const fn = new AsyncFunction(
      "console",
      "process",
      "module",
      "exports",
      "require",
      runnable,
    );
    const modObj = { exports: {} };
    const fakeRequire = (spec) => {
      if (spec === "fs" || spec === "node:fs") {
        return {
          readFileSync(p, enc) {
            const abs = normalizePath(String(p), cwd);
            const t = router.resolveFollowingLinks(abs, true);
            if (!t || !t.fs.exists(t.rel)) throw posixError("ENOENT", -2, "open", abs);
            const raw = t.fs.readFile(t.rel);
            return enc ? textDecoder.decode(raw) : raw;
          },
          existsSync(p) {
            const abs = normalizePath(String(p), cwd);
            const t = router.resolveFollowingLinks(abs, true);
            return Boolean(t && t.fs.exists(t.rel));
          },
        };
      }
      throw new Error(`node-host: unsupported require(${JSON.stringify(spec)})`);
    };
    await fn(capturedConsole, fakeProcess, modObj, modObj.exports, fakeRequire);
  } catch (err) {
    if (err instanceof NodeHostExit) {
      exitCode = err.code;
    } else {
      errChunks.push(`${err?.stack || err}\n`);
      exitCode = 1;
    }
  }

  return {
    exitCode,
    stdout: outChunks.join(""),
    stderr: errChunks.join(""),
  };
}

/**
 * Compile moonc.wasm once and reuse across invocations (Mode B only).
 */
export async function compileMooncModule(source) {
  if (source instanceof WebAssembly.Module) return source;
  const rawBytes =
    source instanceof Response
      ? new Uint8Array(await source.arrayBuffer())
      : source instanceof Uint8Array
        ? source
        : new Uint8Array(source);
  const patched = patchNonStandardJsStringBuiltins(rawBytes);
  try {
    return await WebAssembly.compile(patched, COMPILE_OPTIONS);
  } catch {
    try {
      return await WebAssembly.compile(patched, { builtins: ["js-string"] });
    } catch {
      return WebAssembly.compile(patched);
    }
  }
}

/**
 * Run moonc.wasm once against a MountRouter (Mode B: hybrid kernel unwasm + host Wasm-GC moonc).
 * Buffers file writes when captureWrites=true so the guest unpacks them via `tar -xf - -C /`.
 */
export async function runMooncWasm(
  module,
  { args = [], cwd = "/work", env = {}, router, captureWrites = false, onStdout, onStderr },
) {
  const tStart = performance.now();
  let curCwd = cwd;
  const stdoutChunks = [];
  const stderrChunks = [];
  const overlayWrites = new Map();
  const overlayDeleted = new Set();

  const channels = {
    map: new WeakMap(),
    set: new Set(),
    finalization: new FinalizationRegistry((ref) => channels.set.delete(ref)),
  };

  function registerChannel(a) {
    const ref = new WeakRef(a);
    channels.map.set(a, ref);
    channels.set.add(ref);
    channels.finalization.register(a, ref, a);
  }
  function unregisterChannel(a) {
    const ref = channels.map.get(a);
    if (ref) {
      channels.map.delete(a);
      channels.set.delete(ref);
      channels.finalization.unregister(a);
    }
  }
  function channelList() {
    return [...channels.set].map((r) => r.deref()).filter(Boolean);
  }

  let nextFd = 3;
  const fds = new Map();

  function getAttrOrThrow(absPath, followLinks, syscall) {
    if (captureWrites) {
      if (overlayDeleted.has(absPath)) throw posixError("ENOENT", -2, syscall, absPath);
      const ov = overlayWrites.get(absPath);
      if (ov) {
        const now = Date.now();
        return {
          type: "file",
          mode: 0o644,
          size: ov.length,
          ino: 99999,
          nlink: 1,
          uid: 0,
          gid: 0,
          atimeMs: now,
          mtimeMs: now,
          ctimeMs: now,
        };
      }
    }
    const target = router.resolveFollowingLinks(absPath, followLinks);
    if (!target) {
      if (absPath === "/" || router.mounts.some((m) => m.prefix.startsWith(absPath + "/"))) {
        const now = Date.now();
        return {
          type: "dir",
          mode: 0o755,
          size: 0,
          ino: 1,
          nlink: 2,
          uid: 0,
          gid: 0,
          atimeMs: now,
          mtimeMs: now,
          ctimeMs: now,
        };
      }
      throw posixError("ENOENT", -2, syscall, absPath);
    }
    const attr = target.fs.stat(target.rel);
    if (!attr) throw posixError("ENOENT", -2, syscall, absPath);
    return attr;
  }

  let caml_callback,
    caml_alloc_tm,
    caml_alloc_stat,
    caml_start_fiber,
    caml_handle_uncaught_exception,
    caml_buffer,
    caml_extract_string,
    string_get,
    string_set,
    startFiberPromising,
    camlBufView,
    camlBufArr;

  function convertStat(attr, large) {
    let kind = 0;
    if (attr.type === "file") kind = 0;
    else if (attr.type === "dir") kind = 1;
    else if (attr.type === "symlink") kind = 4;
    const now = Date.now() / 1000;
    const atime = (attr.atimeMs ?? attr.atime ?? now * 1000) / 1000;
    const mtime = (attr.mtimeMs ?? attr.mtime ?? now * 1000) / 1000;
    const ctime = (attr.ctimeMs ?? attr.ctime ?? now * 1000) / 1000;
    return caml_alloc_stat(
      large,
      0,
      (attr.ino ?? 1) | 0,
      kind,
      attr.mode ?? (kind === 1 ? 0o755 : 0o644),
      attr.nlink ?? 1,
      attr.uid ?? 0,
      attr.gid ?? 0,
      0,
      BigInt(attr.size ?? 0),
      atime,
      mtime,
      ctime,
    );
  }

  const BIT_WRONLY = 1 << 1;
  const BIT_RDWR = 1 << 2;
  const BIT_APPEND = 1 << 3;
  const BIT_CREAT = 1 << 4;
  const BIT_TRUNC = 1 << 5;
  const BIT_EXCL = 1 << 6;

  function vfsOpen(path, flags, mode) {
    const abs = normalizePath(path, curCwd);
    const target = router.resolveFollowingLinks(abs, true);
    if (!target && !captureWrites) throw posixError("ENOENT", -2, "open", abs);

    const hasOverlay = captureWrites && overlayWrites.has(abs);
    const isDeleted = captureWrites && overlayDeleted.has(abs);
    const exists = hasOverlay || (!isDeleted && target && target.fs.exists(target.rel));
    const isCreate = (flags & BIT_CREAT) !== 0;
    const isExcl = (flags & BIT_EXCL) !== 0;
    const isTrunc = (flags & BIT_TRUNC) !== 0;
    const isAppend = (flags & BIT_APPEND) !== 0;
    const isWrite = (flags & (BIT_WRONLY | BIT_RDWR)) !== 0;

    if (exists && isCreate && isExcl) throw posixError("EEXIST", -17, "open", abs);
    if (!exists && !isCreate) throw posixError("ENOENT", -2, "open", abs);

    let data;
    if (!exists || isTrunc) {
      data = new Uint8Array(0);
      if (isCreate || isTrunc) {
        if (captureWrites) {
          overlayDeleted.delete(abs);
          overlayWrites.set(abs, data);
        } else {
          target.fs.writeFile(target.rel, data, { mode: mode || 0o644 });
        }
      }
    } else if (hasOverlay) {
      data = new Uint8Array(overlayWrites.get(abs));
    } else {
      const attr = target.fs.stat(target.rel);
      if (attr && attr.type === "dir") throw posixError("EISDIR", -21, "open", abs);
      data = target.fs.readFile(target.rel);
    }

    const fd = nextFd++;
    fds.set(fd, {
      abs,
      target,
      data,
      pos: isAppend ? data.length : 0,
      append: isAppend,
      writable: isWrite || isCreate || isTrunc,
      dirty: isCreate || isTrunc,
      mode: mode || 0o644,
    });
    return fd;
  }

  function flushFd(entry) {
    if (entry.dirty) {
      if (captureWrites) {
        overlayDeleted.delete(entry.abs);
        overlayWrites.set(entry.abs, entry.data);
      } else {
        entry.target.fs.writeFile(entry.target.rel, entry.data, { mode: entry.mode });
      }
      entry.dirty = false;
    }
  }

  function vfsClose(fd) {
    const entry = fds.get(fd);
    if (!entry) return;
    flushFd(entry);
    fds.delete(fd);
  }

  function vfsWrite(fd, buf, offset, len, pos) {
    const bytes = typeof buf === "string" ? textEncoder.encode(buf) : buf.subarray(offset, offset + len);
    if (fd === 1) {
      const copy = new Uint8Array(bytes);
      stdoutChunks.push(copy);
      if (onStdout) onStdout(copy);
      return copy.length;
    }
    if (fd === 2) {
      const copy = new Uint8Array(bytes);
      stderrChunks.push(copy);
      if (onStderr) onStderr(copy);
      return copy.length;
    }
    const entry = fds.get(fd);
    if (!entry) throw posixError("EBADF", -9, "write", String(fd));
    const writePos = entry.append
      ? entry.data.length
      : pos === null || pos === undefined
        ? entry.pos
        : Number(pos);
    const endPos = writePos + bytes.length;
    if (endPos > entry.data.length) {
      const next = new Uint8Array(endPos);
      next.set(entry.data, 0);
      entry.data = next;
    }
    entry.data.set(bytes, writePos);
    if (pos === null || pos === undefined) entry.pos = endPos;
    entry.dirty = true;
    return bytes.length;
  }

  function vfsRead(fd, buf, offset, len, pos) {
    if (fd === 0) return 0;
    const entry = fds.get(fd);
    if (!entry) throw posixError("EBADF", -9, "read", String(fd));
    const readPos = pos === null || pos === undefined ? entry.pos : Number(pos);
    const avail = Math.max(0, entry.data.length - readPos);
    const n = Math.min(len, avail);
    if (n > 0) {
      buf.set(entry.data.subarray(readPos, readPos + n), offset);
      if (pos === null || pos === undefined) entry.pos = readPos + n;
    }
    return n;
  }

  function vfsFileSize(fd) {
    const entry = fds.get(fd);
    return entry ? BigInt(entry.data.length) : 0n;
  }

  const suspendFiber = WebAssembly?.Suspending
    ? new WebAssembly.Suspending((c, b) => new Promise((a) => c(a, b)))
    : (c, b) => new Promise((a) => c(a, b));

  const bindings = {
    jstag: WebAssembly.JSTag || new WebAssembly.Tag({ parameters: ["externref"], results: [] }),
    identity: (a) => a,
    from_bool: (a) => !!a,
    get: (a, b) => a[b],
    set: (a, b, c) => (a[b] = c),
    delete: (a, b) => delete a[b],
    instanceof: (a, b) => a instanceof b,
    typeof: (a) => typeof a,
    equals: (a, b) => a == b,
    strict_equals: (a, b) => a === b,
    fun_call: (a, b, c) => a.apply(b, c),
    meth_call: (a, b, c) => a[b].apply(a, c),
    new_array: (a) => new Array(a),
    new_obj: () => ({}),
    new: (a, b) => new a(...b),
    global_this: globalThis,
    iter_props: (a, b) => {
      for (const c in a) if (Object.hasOwn(a, c)) b(c);
    },
    array_length: (a) => a.length,
    array_get: (a, b) => a[b],
    array_set: (a, b, c) => (a[b] = c),
    read_string: (a) => textDecoder.decode(new Uint8Array(camlBufView, 0, a)),
    read_string_stream: (a, b) => textDecoder.decode(new Uint8Array(camlBufView, 0, a), { stream: b }),
    append_string: (a, b) => a + b,
    write_string: (a) => {
      let c = 0;
      let rem = a.length;
      for (;;) {
        const { read, written } = textEncoder.encodeInto(a.slice(c), camlBufArr);
        rem -= read;
        if (!rem) return written;
        caml_extract_string(written);
        c += read;
      }
    },
    ta_create: (a, b) => new TYPED_ARRAYS[a](b),
    ta_normalize: (a) => (a instanceof Uint32Array ? new Int32Array(a.buffer, a.byteOffset, a.length) : a),
    ta_kind: (b) => TYPED_ARRAYS.findIndex((a) => b instanceof a),
    ta_length: (a) => a.length,
    ta_get_f64: (a, b) => a[b],
    ta_get_f32: (a, b) => a[b],
    ta_get_i32: (a, b) => a[b],
    ta_get_i16: (a, b) => a[b],
    ta_get_ui16: (a, b) => a[b],
    ta_get_i8: (a, b) => a[b],
    ta_get_ui8: (a, b) => a[b],
    ta_get16_ui8: (a, b) => a[b] | (a[b + 1] << 8),
    ta_get32_ui8: (a, b) => a[b] | (a[b + 1] << 8) | (a[b + 2] << 16) | (a[b + 3] << 24),
    ta_set_f64: (a, b, c) => (a[b] = c),
    ta_set_f32: (a, b, c) => (a[b] = c),
    ta_set_i32: (a, b, c) => (a[b] = c),
    ta_set_i16: (a, b, c) => (a[b] = c),
    ta_set_ui16: (a, b, c) => (a[b] = c),
    ta_set_i8: (a, b, c) => (a[b] = c),
    ta_set_ui8: (a, b, c) => (a[b] = c),
    ta_set16_ui8: (a, b, c) => {
      a[b] = c;
      a[b + 1] = c >> 8;
    },
    ta_set32_ui8: (a, b, c) => {
      a[b] = c;
      a[b + 1] = c >> 8;
      a[b + 2] = c >> 16;
      a[b + 3] = c >> 24;
    },
    ta_fill: (a, b) => a.fill(b),
    ta_blit: (a, b) => b.set(a),
    ta_subarray: (a, b, c) => a.subarray(b, c),
    ta_set: (a, b, c) => a.set(b, c),
    ta_new: (a) => new Uint8Array(a),
    ta_copy: (a, b, c, d) => a.copyWithin(b, c, d),
    ta_bytes: (a) => new Uint8Array(a.buffer, a.byteOffset, a.length * a.BYTES_PER_ELEMENT),
    ta_blit_from_string: (a, b, c, d, e) => {
      for (let f = 0; f < e; f++) c[d + f] = string_get(a, b + f);
    },
    ta_blit_to_string: (a, b, c, d, e) => {
      for (let f = 0; f < e; f++) string_set(c, d + f, a[b + f]);
    },
    wrap_callback: (b) =>
      function (...a) {
        if (a.length === 0) a = [undefined];
        return caml_callback(b, a.length, a, 1);
      },
    wrap_callback_args: (b) =>
      function (...a) {
        return caml_callback(b, 1, [a], 0);
      },
    wrap_callback_strict: (c, b) =>
      function (...a) {
        a.length = c;
        return caml_callback(b, c, a, 0);
      },
    wrap_callback_unsafe: (b) =>
      function (...a) {
        return caml_callback(b, a.length, a, 2);
      },
    wrap_meth_callback: (b) =>
      function (...a) {
        a.unshift(this);
        return caml_callback(b, a.length, a, 1);
      },
    wrap_meth_callback_args: (b) =>
      function (...a) {
        return caml_callback(b, 2, [this, a], 0);
      },
    wrap_meth_callback_strict: (c, b) =>
      function (...a) {
        a.length = c;
        a.unshift(this);
        return caml_callback(b, c, a, 0);
      },
    wrap_meth_callback_unsafe: (b) =>
      function (...a) {
        a.unshift(this);
        return caml_callback(b, a.length, a, 2);
      },
    wrap_fun_arguments: (b) =>
      function (...a) {
        return b(a);
      },
    format_float: (prec, kind, sign, val) => {
      let out;
      if (kind === 0) out = val.toExponential(prec);
      else if (kind === 1) out = val.toFixed(prec);
      else out = val.toPrecision(prec || 1);
      return sign ? " " + out : out;
    },
    gettimeofday: () => Date.now() / 1000,
    gmtime: (a) => {
      const b = new Date(a * 1000);
      const d = Math.floor((b.getTime() - new Date(Date.UTC(b.getUTCFullYear(), 0, 1)).getTime()) / 86400000);
      return caml_alloc_tm(b.getUTCSeconds(), b.getUTCMinutes(), b.getUTCHours(), b.getUTCDate(), b.getUTCMonth(), b.getUTCFullYear() - 1900, b.getUTCDay(), d, false);
    },
    localtime: (a) => {
      const b = new Date(a * 1000);
      const d = Math.floor((b.getTime() - new Date(b.getFullYear(), 0, 1).getTime()) / 86400000);
      const e = new Date(b.getFullYear(), 0, 1);
      const g = new Date(b.getFullYear(), 6, 1);
      const h = Math.max(e.getTimezoneOffset(), g.getTimezoneOffset());
      return caml_alloc_tm(b.getSeconds(), b.getMinutes(), b.getHours(), b.getDate(), b.getMonth(), b.getFullYear() - 1900, b.getDay(), d, b.getTimezoneOffset() < h);
    },
    mktime: (a, b, c, d, e, f) => new Date(a, b, c, d, e, f).getTime(),
    random_seed: () => crypto.getRandomValues(new Int32Array(12)),
    open: vfsOpen,
    close: vfsClose,
    write: vfsWrite,
    read: vfsRead,
    file_size: vfsFileSize,
    register_channel: registerChannel,
    unregister_channel: unregisterChannel,
    channel_list: channelList,
    exit: (code) => {
      for (const entry of fds.values()) flushFd(entry);
      throw new MooncExit(code);
    },
    argv: () => ["moonc", ...args],
    on_windows: () => false,
    getenv: (k) => (Object.hasOwn(env, k) ? env[k] : undefined),
    system: () => 127,
    isatty: () => 0,
    time: () => performance.now(),
    getcwd: () => curCwd,
    chdir: (d) => {
      const next = normalizePath(d, curCwd);
      getAttrOrThrow(next, true, "chdir");
      curCwd = next;
    },
    mkdir: (p, mode) => {
      const abs = normalizePath(p, curCwd);
      const target = router.resolve(abs);
      if (!target) throw posixError("ENOENT", -2, "mkdir", abs);
      if (target.fs.exists(target.rel)) throw posixError("EEXIST", -17, "mkdir", abs);
      target.fs.mkdirp(target.rel, { mode: mode || 0o755 });
    },
    rmdir: (p) => {
      const abs = normalizePath(p, curCwd);
      const target = router.resolve(abs);
      if (!target || !target.fs.exists(target.rel)) throw posixError("ENOENT", -2, "rmdir", abs);
      target.fs.rm(target.rel);
    },
    unlink: (p) => {
      const abs = normalizePath(p, curCwd);
      if (captureWrites) {
        overlayWrites.delete(abs);
        overlayDeleted.add(abs);
        return;
      }
      const target = router.resolve(abs);
      if (!target || !target.fs.exists(target.rel)) throw posixError("ENOENT", -2, "unlink", abs);
      target.fs.rm(target.rel);
    },
    readdir: (p) => {
      const abs = normalizePath(p, curCwd);
      const target = router.resolveFollowingLinks(abs, true);
      if (!target) throw posixError("ENOENT", -2, "readdir", abs);
      return target.fs.list(target.rel);
    },
    stat: (p, large) => convertStat(getAttrOrThrow(normalizePath(p, curCwd), true, "stat"), large),
    lstat: (p, large) => convertStat(getAttrOrThrow(normalizePath(p, curCwd), false, "lstat"), large),
    fstat: (fd, large) => {
      const entry = fds.get(fd);
      if (!entry) throw posixError("EBADF", -9, "fstat", String(fd));
      flushFd(entry);
      return convertStat(getAttrOrThrow(entry.abs, true, "fstat"), large);
    },
    file_exists: (p) => {
      const abs = normalizePath(p, curCwd);
      if (captureWrites) {
        if (overlayDeleted.has(abs)) return 0;
        if (overlayWrites.has(abs)) return 1;
      }
      const target = router.resolveFollowingLinks(abs, true);
      if (!target) return +(abs === "/" || router.mounts.some((m) => m.prefix.startsWith(abs + "/")));
      return +target.fs.exists(target.rel);
    },
    is_directory: (p) => {
      const attr = getAttrOrThrow(normalizePath(p, curCwd), false, "lstat");
      return +(attr.type === "dir");
    },
    utimes: () => {},
    truncate: (p, len) => {
      const abs = normalizePath(p, curCwd);
      const n = Number(len);
      if (captureWrites) {
        const resolved = router.resolveFollowingLinks(abs, true);
        const cur = overlayWrites.get(abs) ?? (resolved ? resolved.fs.readFile(resolved.rel) : new Uint8Array(0));
        const next = new Uint8Array(n);
        next.set(cur.subarray(0, Math.min(cur.length, n)));
        overlayWrites.set(abs, next);
        return;
      }
      const target = router.resolveFollowingLinks(abs, true);
      if (!target || !target.fs.exists(target.rel)) throw posixError("ENOENT", -2, "truncate", abs);
      const cur = target.fs.readFile(target.rel);
      const next = new Uint8Array(n);
      next.set(cur.subarray(0, Math.min(cur.length, n)));
      target.fs.writeFile(target.rel, next);
    },
    ftruncate: (fd, len) => {
      const entry = fds.get(fd);
      if (!entry) throw posixError("EBADF", -9, "ftruncate", String(fd));
      const n = Number(len);
      const next = new Uint8Array(n);
      next.set(entry.data.subarray(0, Math.min(entry.data.length, n)));
      entry.data = next;
      entry.dirty = true;
    },
    rename: (from, to) => {
      const absFrom = normalizePath(from, curCwd);
      const absTo = normalizePath(to, curCwd);
      if (captureWrites) {
        const resolved = router.resolve(absFrom);
        const data = overlayWrites.has(absFrom)
          ? overlayWrites.get(absFrom)
          : resolved?.fs.readFile(resolved.rel);
        if (!data) throw posixError("ENOENT", -2, "rename", absFrom);
        overlayWrites.delete(absFrom);
        overlayDeleted.add(absFrom);
        overlayDeleted.delete(absTo);
        overlayWrites.set(absTo, data);
        return;
      }
      const tFrom = router.resolve(absFrom);
      const tTo = router.resolve(absTo);
      if (!tFrom || !tTo) throw posixError("ENOENT", -2, "rename", absFrom);
      if (tFrom.fs === tTo.fs) {
        tFrom.fs.move(tFrom.rel, tTo.rel);
      } else {
        tTo.fs.writeFile(tTo.rel, tFrom.fs.readFile(tFrom.rel));
        tFrom.fs.rm(tFrom.rel);
      }
    },
    throw: (a) => {
      throw a;
    },
    start_fiber: (a) => startFiberPromising(a),
    suspend_fiber: suspendFiber,
    resume_fiber: (a, b) => a(b),
    weak_new: (a) => new WeakRef(a),
    weak_deref: (a) => {
      const b = a.deref();
      return b === undefined ? null : b;
    },
    weak_map_new: () => new WeakMap(),
    map_new: () => new Map(),
    map_get: (a, b) => {
      const c = a.get(b);
      return c === undefined ? null : c;
    },
    map_set: (a, b, c) => a.set(b, c),
    map_delete: (a, b) => a.delete(b),
    log: (a) => {
      const bytes = textEncoder.encode(String(a) + "\n");
      stdoutChunks.push(bytes);
      if (onStdout) onStdout(bytes);
    },
  };

  const imports = {
    Math: MATH_IMPORTS,
    bindings,
    js: {},
    "wasm:js-string": STRING_BUILTINS_FALLBACK,
    wasm_js_string: STRING_BUILTINS_FALLBACK,
    "wasm:text-decoder": STRING_BUILTINS_FALLBACK,
    "wasm:text-encoder": STRING_BUILTINS_FALLBACK,
    env: {},
  };

  const instance = await WebAssembly.instantiate(module, imports);
  const exports = instance.exports;
  ({
    caml_callback,
    caml_alloc_tm,
    caml_alloc_stat,
    caml_start_fiber,
    caml_handle_uncaught_exception,
    caml_buffer,
    caml_extract_string,
    string_get,
    string_set,
  } = exports);

  camlBufView = caml_buffer?.buffer;
  camlBufArr = camlBufView && new Uint8Array(camlBufView, 0, camlBufView.length);
  startFiberPromising = WebAssembly?.promising && caml_start_fiber ? WebAssembly.promising(caml_start_fiber) : caml_start_fiber;
  const initFn = WebAssembly?.promising && exports._initialize ? WebAssembly.promising(exports._initialize) : exports._initialize;

  let exitCode = 0;
  try {
    await initFn();
  } catch (err) {
    if (err instanceof MooncExit) {
      exitCode = err.code;
    } else {
      try {
        caml_handle_uncaught_exception?.(err);
      } catch (err2) {
        if (err2 instanceof MooncExit) {
          exitCode = err2.code;
        } else {
          const msg = textEncoder.encode((err2?.stack || err?.stack || String(err)) + "\n");
          stderrChunks.push(msg);
          if (onStderr) onStderr(msg);
          exitCode = 1;
        }
      }
    }
  } finally {
    for (const entry of fds.values()) flushFd(entry);
    fds.clear();
  }

  const concat = (chunks) => {
    const total = chunks.reduce((s, c) => s + c.length, 0);
    const out = new Uint8Array(total);
    let off = 0;
    for (const c of chunks) {
      out.set(c, off);
      off += c.length;
    }
    return out;
  };

  return {
    exitCode,
    stdout: concat(stdoutChunks),
    stderr: concat(stderrChunks),
    durationMs: performance.now() - tStart,
    writtenFiles: overlayWrites,
  };
}

function parseTestArgs(argStr) {
  const specs = [];
  for (const part of argStr.split("/")) {
    if (!part) continue;
    const colon = part.lastIndexOf(":");
    if (colon === -1) continue;
    const file = part.slice(0, colon);
    const ranges = part.slice(colon + 1);
    const indices = [];
    for (const r of ranges.split(",")) {
      if (!r) continue;
      if (r.includes("-")) {
        const [a, b] = r.split("-").map(Number);
        for (let i = a; i < b; i++) indices.push(i);
      } else {
        indices.push(Number(r));
      }
    }
    specs.push({ file, indices });
  }
  return specs;
}

/**
 * Lightweight Wasm-GC host runner for `moon run/test --target wasm-gc` (Mode B).
 */
export async function runMoonrunHost({ args, cwd, router }) {
  if (args.includes("--version") || args.includes("-V")) {
    return { exitCode: 0, stdout: "moonrun-host-bridge 0.1.0 (Host Wasm-GC)\n", stderr: "" };
  }

  let testArgValue = null;
  let wasmPath = null;
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (a.startsWith("--test-args=")) {
      testArgValue = a.slice("--test-args=".length);
    } else if (a === "--test-args" && i + 1 < args.length) {
      testArgValue = args[++i];
    } else if (a.endsWith(".wasm") && !wasmPath) {
      wasmPath = a;
    }
  }

  if (!wasmPath) {
    return { exitCode: 1, stdout: "", stderr: `moonrun-host: no .wasm file in args: ${args.join(" ")}\n` };
  }

  const abs = normalizePath(wasmPath, cwd);
  const target = router.resolve(abs);
  if (!target || !target.fs.exists(target.rel)) {
    return { exitCode: 1, stdout: "", stderr: `moonrun-host: file not found: ${abs}\n` };
  }

  const bytes = target.fs.readFile(target.rel);
  const mod = await WebAssembly.compile(bytes);

  const outLines = [];
  let lineBuf = [];
  const flushChar = (ch) => {
    if (ch === 10) {
      outLines.push(String.fromCharCode(...lineBuf));
      lineBuf = [];
    } else {
      lineBuf.push(ch);
    }
  };

  const tag = new WebAssembly.Tag({ parameters: [] });
  let currentFileName = "";
  let fileNameBytes = new Uint8Array(0);
  let fileNamePos = 0;

  const imports = {
    spectest: { print_char: flushChar },
    exception: {
      tag,
      throw: () => {
        throw new WebAssembly.Exception(tag, []);
      },
    },
    __moonbit_fs_unstable: {
      begin_read_string: () => {
        fileNameBytes = textEncoder.encode(currentFileName);
        fileNamePos = 0;
        return fileNameBytes.length;
      },
      string_read_char: () => (fileNamePos < fileNameBytes.length ? fileNameBytes[fileNamePos++] : -1),
      finish_read_string: () => {},
    },
  };

  let exitCode = 0;
  let stderr = "";
  try {
    const instance = await WebAssembly.instantiate(mod, imports);
    if (typeof instance.exports._start === "function") {
      instance.exports._start();
    }
    if (testArgValue && typeof instance.exports.moonbit_test_driver_internal_execute === "function") {
      const specs = parseTestArgs(testArgValue);
      for (const spec of specs) {
        currentFileName = spec.file;
        for (const idx of spec.indices) {
          try {
            instance.exports.moonbit_test_driver_internal_execute(0, idx);
          } catch (e) {
            stderr += `Trap in ${spec.file}#${idx}: ${e?.message || e}\n`;
            exitCode = 1;
          }
        }
      }
      if (typeof instance.exports.moonbit_test_driver_finish === "function") {
        instance.exports.moonbit_test_driver_finish();
      }
    }
  } catch (e) {
    stderr += `moonrun-host error: ${e?.stack || e}\n`;
    exitCode = 1;
  }

  if (lineBuf.length) outLines.push(String.fromCharCode(...lineBuf));
  const stdout = outLines.length ? outLines.join("\n") + "\n" : "";
  return { exitCode, stdout, stderr };
}
