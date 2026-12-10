///|
/// JS/Browser target bridge for `unkernel.wasm` + JSPI (`WebAssembly.Suspending`).
/// Provides the host capability check and Wasm instantiation entrypoints.

///|
pub extern "js" fn js_supports_jspi() -> Bool =
  #| () => typeof WebAssembly !== "undefined" && typeof WebAssembly.Suspending === "function"

///|
pub extern "js" fn js_console_write(text : String) -> Unit =
  #| (s) => { if (typeof process !== "undefined" && process.stdout) process.stdout.write(s); else console.log(s); }
