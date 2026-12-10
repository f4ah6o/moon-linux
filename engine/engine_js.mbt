///|
/// JS/Browser target bridge for `unkernel.wasm` + JSPI (`WebAssembly.Suspending`)
/// and live `WebAssembly.Instance` execution for `binfmt_wasm` with compiled
/// `WebAssembly.Module` caching.

///|
pub extern "js" fn js_supports_jspi() -> Bool =
  #| () => typeof WebAssembly !== "undefined" && typeof WebAssembly.Suspending === "function"

///|
pub extern "js" fn js_console_write(text : String) -> Unit =
  #| (s) => { if (typeof process !== "undefined" && process.stdout) process.stdout.write(s); else console.log(s); }

///|
/// Returns the number of cached compiled `WebAssembly.Module` entries on the JS host.
pub extern "js" fn js_wasm_module_cache_size() -> Int32 =
  #| () => (globalThis.__mbtWasmModCache ? globalThis.__mbtWasmModCache.size : 0)

///|
/// Synchronously instantiates a WebAssembly module in JS/Node/Browser and invokes
/// `main()` or `_start()`, capturing `env.write_stdout` bytes into the returned buffer.
/// Caches compiled `WebAssembly.Module` instances keyed by byte length + FNV-1a hash
/// (with full byte verification) to eliminate repeated Wasm compilation latency.
extern "js" fn js_exec_wasm_sync(
  wasm_bytes : Bytes,
  stdin_bytes : Bytes,
) -> (Int32, Bytes) =
  #| (wasmBytes, stdinBytes) => {
  #|   const u8 = wasmBytes instanceof Uint8Array ? wasmBytes : new Uint8Array(wasmBytes);
  #|   let cache = globalThis.__mbtWasmModCache;
  #|   if (!cache) {
  #|     cache = new Map();
  #|     globalThis.__mbtWasmModCache = cache;
  #|   }
  #|   let h = 2166136261;
  #|   const len = u8.length;
  #|   for (let i = 0; i < len; i++) {
  #|     h ^= u8[i];
  #|     h = Math.imul(h, 16777619) >>> 0;
  #|   }
  #|   const key = `${len}:${h}`;
  #|   let entry = cache.get(key);
  #|   let mod = null;
  #|   if (entry && entry.bytes.length === len) {
  #|     let same = true;
  #|     for (let i = 0; i < len; i++) {
  #|       if (entry.bytes[i] !== u8[i]) { same = false; break; }
  #|     }
  #|     if (same) mod = entry.mod;
  #|   }
  #|   if (!mod) {
  #|     mod = new WebAssembly.Module(u8);
  #|     if (cache.size >= 64) {
  #|       const firstKey = cache.keys().next().value;
  #|       cache.delete(firstKey);
  #|     }
  #|     cache.set(key, { bytes: new Uint8Array(u8), mod });
  #|   }
  #|   const chunks = [];
  #|   let mem = null;
  #|   const imports = {
  #|     env: {
  #|       write_stdout: (ptr, len) => {
  #|         if (mem) {
  #|           const slice = new Uint8Array(mem.buffer, ptr, len);
  #|           chunks.push(new Uint8Array(slice));
  #|         }
  #|       },
  #|       read_stdin_len: () => stdinBytes.length,
  #|       read_stdin_byte: (idx) => (idx >= 0 && idx < stdinBytes.length) ? stdinBytes[idx] : -1,
  #|     },
  #|   };
  #|   const inst = new WebAssembly.Instance(mod, imports);
  #|   if (inst.exports.memory) {
  #|     mem = inst.exports.memory;
  #|   }
  #|   let code = 0;
  #|   if (typeof inst.exports._start === "function") {
  #|     const ret = inst.exports._start();
  #|     if (typeof ret === "number") code = ret | 0;
  #|   } else if (typeof inst.exports.main === "function") {
  #|     const ret = inst.exports.main();
  #|     if (typeof ret === "number") code = ret | 0;
  #|   }
  #|   let out;
  #|   if (chunks.length === 0) {
  #|     out = new Uint8Array(0);
  #|   } else if (chunks.length === 1) {
  #|     out = chunks[0];
  #|   } else {
  #|     let totalLen = 0;
  #|     for (let i = 0; i < chunks.length; i++) totalLen += chunks[i].length;
  #|     out = new Uint8Array(totalLen);
  #|     let offset = 0;
  #|     for (let i = 0; i < chunks.length; i++) {
  #|       out.set(chunks[i], offset);
  #|       offset += chunks[i].length;
  #|     }
  #|   }
  #|   return { _0: code, _1: out };
  #| }

///|
/// Builds a JSPI-capable `unkernel.wasm` import object and instantiates the kernel asynchronously.
/// Callers in browser/Node async contexts can pass `unkernel.wasm` bytes and host callbacks.
pub extern "js" fn js_instantiate_unkernel_jspi(
  wasm_bytes : Bytes,
  on_console : (Bytes) -> Unit,
  on_blk_read : (Int32, Int32, Int32) -> Bytes,
  on_net_tx : (Bytes) -> Unit,
  on_shm_notify : (Int32) -> Int32,
) -> Unit =
  #| (wasmBytes, onConsole, onBlkRead, onNetTx, onShmNotify) => {
  #|   if (typeof WebAssembly.Suspending !== "function") {
  #|     throw new Error("JSPI (WebAssembly.Suspending) is required for unkernel");
  #|   }
  #|   const suspBlkRead = new WebAssembly.Suspending((sector, ptr, len) => Promise.resolve(onBlkRead(sector, ptr, len)));
  #|   const suspShmNotify = new WebAssembly.Suspending((op) => Promise.resolve(onShmNotify(op)));
  #|   const imports = {
  #|     env: {
  #|       kw_console_write: (ptr, len) => { /* read from kernel memory & call onConsole */ void onConsole; void ptr; void len; },
  #|       kw_blk_read: suspBlkRead,
  #|       kw_net_tx: (ptr, len) => { void onNetTx; void ptr; void len; },
  #|       kw_shm_notify: suspShmNotify,
  #|     },
  #|   };
  #|   void WebAssembly.instantiate(new Uint8Array(wasmBytes), imports);
  #| }

///|
pub fn install_target_defaults(binfmt : @binfmt.BinfmtWasmRegistry) -> Unit {
  binfmt.set_fallback(fn(wasm_bytes, ctx) {
    let (exit_code, stdout) = js_exec_wasm_sync(wasm_bytes, ctx.stdin)
    { exit_code, stdout, stderr: b"", }
  })
}
