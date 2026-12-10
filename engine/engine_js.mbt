///|
/// JS/Browser target bridge for `unkernel.wasm` + JSPI (`WebAssembly.Suspending`)
/// and live `WebAssembly.Instance` execution for `binfmt_wasm`.

///|
pub extern "js" fn js_supports_jspi() -> Bool =
  #| () => typeof WebAssembly !== "undefined" && typeof WebAssembly.Suspending === "function"

///|
pub extern "js" fn js_console_write(text : String) -> Unit =
  #| (s) => { if (typeof process !== "undefined" && process.stdout) process.stdout.write(s); else console.log(s); }

///|
/// Synchronously instantiates a WebAssembly module in JS/Node/Browser and invokes
/// `main()` or `_start()`, capturing `env.write_stdout` bytes into the returned buffer.
extern "js" fn js_exec_wasm_sync(
  wasm_bytes : Bytes,
  stdin_bytes : Bytes,
) -> (Int32, Bytes) =
  #| (wasmBytes, stdinBytes) => {
  #|   const chunks = [];
  #|   const mod = new WebAssembly.Module(new Uint8Array(wasmBytes));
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
  #|   const totalLen = chunks.reduce((acc, c) => acc + c.length, 0);
  #|   const out = new Uint8Array(totalLen);
  #|   let offset = 0;
  #|   for (const c of chunks) {
  #|     out.set(c, offset);
  #|     offset += c.length;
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
