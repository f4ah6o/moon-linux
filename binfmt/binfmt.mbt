///|
/// `binfmt_wasm` (Approach 3):
/// Distinguishes native AArch64 ELF binaries (executed by kwemu) from WebAssembly
/// modules (executed directly by the host Wasm runtime without CPU emulation).

///|
#derive(Debug, Eq)
pub(all) enum BinaryFormat {
  ElfArm64
  ElfOther(Int32)
  Wasm
  Shebang(String)
  Unknown
}

///|
#derive(Debug, Eq)
pub suberror BinfmtError {
  ModuleNotRegistered(String)
}

///|
/// Inspects binary magic headers to classify ELF (AArch64), Wasm, or `#!` scripts.
pub fn detect_format(data : Bytes) -> BinaryFormat {
  // WebAssembly magic: \0asm + version 1 (01 00 00 00)
  if data.length() >= 8 &&
    data[0] == b'\x00' &&
    data[1] == b'a' &&
    data[2] == b's' &&
    data[3] == b'm' &&
    data[4] == b'\x01' &&
    data[5] == b'\x00' &&
    data[6] == b'\x00' &&
    data[7] == b'\x00' {
    return BinaryFormat::Wasm
  }
  // ELF magic: \x7fELF, e_machine at offset 18..20 (LE). EM_AARCH64 == 183 (0xB7).
  if data.length() >= 20 &&
    data[0] == b'\x7f' &&
    data[1] == b'E' &&
    data[2] == b'L' &&
    data[3] == b'F' {
    let e_machine = data[18].to_int() | (data[19].to_int() << 8)
    if e_machine == 183 {
      return BinaryFormat::ElfArm64
    } else {
      return BinaryFormat::ElfOther(e_machine)
    }
  }
  // Shebang script: #!...
  if data.length() >= 2 && data[0] == b'#' && data[1] == b'!' {
    let buf = StringBuilder()
    let mut i = 2
    while i < data.length() && data[i] == b' ' {
      i = i + 1
    }
    while i < data.length() && data[i] != b'\n' && data[i] != b'\r' {
      buf.write_char(data[i].to_int().unsafe_to_char())
      i = i + 1
    }
    return BinaryFormat::Shebang(buf.to_string())
  }
  BinaryFormat::Unknown
}

///|
pub(all) struct WasmExecContext {
  path : String
  args : Array[String]
  env : Array[String]
  stdin : Bytes
  vfs : &@fs.Vfs
}

///|
#derive(Debug, Eq)
pub(all) struct WasmExecResult {
  exit_code : Int32
  stdout : Bytes
  stderr : Bytes
}

///|
pub type WasmModuleHandler = (Bytes, WasmExecContext) -> WasmExecResult

///|
/// Registry of `binfmt_wasm` executors. On JS/Browser hosts, unknown `.wasm` binaries
/// can fall back to `WebAssembly.instantiate`; on Native or test hosts, registered
/// handlers or embedded runtimes execute them directly.
pub struct BinfmtWasmRegistry {
  handlers : Map[String, WasmModuleHandler]
  mut fallback_executor : WasmModuleHandler?
}

///|
pub fn BinfmtWasmRegistry::new() -> BinfmtWasmRegistry {
  { handlers: Map([]), fallback_executor: None, }
}

///|
pub fn BinfmtWasmRegistry::register(
  self : BinfmtWasmRegistry,
  guest_path : String,
  handler : WasmModuleHandler,
) -> Unit {
  self.handlers[guest_path] = handler
}

///|
pub fn BinfmtWasmRegistry::set_fallback(
  self : BinfmtWasmRegistry,
  handler : WasmModuleHandler,
) -> Unit {
  self.fallback_executor = Some(handler)
}

///|
pub fn BinfmtWasmRegistry::exec_wasm(
  self : BinfmtWasmRegistry,
  binary : Bytes,
  ctx : WasmExecContext,
) -> WasmExecResult raise BinfmtError {
  match self.handlers.get(ctx.path) {
    Some(h) => h(binary, ctx)
    None =>
      match self.fallback_executor {
        Some(fb) => fb(binary, ctx)
        None => raise BinfmtError::ModuleNotRegistered(ctx.path)
      }
  }
}
