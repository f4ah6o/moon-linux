///|
/// Unified `wasm2moon` AOT transpilation pipeline integrated into `moon-linux`.
/// Decodes WebAssembly modules (including `unkernel-up.wasm` Linux 7.x kernels)
/// and emits multi-package Pure MoonBit projects + optional `cmd/boot/` native
/// boot harness wired to `kwblk` and `AF_VSOCK` (`moon-echo`, `moon-crc32`,
/// `moon-info`, `moon-rle`).

///|
#derive(Debug, Eq)
pub suberror AotError {
  DecodeFailed(String)
  TranspileFailed(String)
}

///|
pub fn AotError::to_string(self : AotError) -> String {
  match self {
    DecodeFailed(msg) => "DecodeFailed(" + msg + ")"
    TranspileFailed(msg) => "TranspileFailed(" + msg + ")"
  }
}

///|
pub(all) struct KernelAotConfig {
  mod_name : String
  chunk_size : Int32
  external_data_threshold : Int32
  enable_dce : Bool
  enable_opt : Bool
  enable_recover : Bool
  override_funcs : Array[String]
  drop_overridden_bodies : Bool
  emit_boot_harness : Bool
}

///|
pub fn KernelAotConfig::default(
  mod_name~ : String = "f4ah6o/moon-linux-kernel",
) -> KernelAotConfig {
  {
    mod_name,
    chunk_size: 250,
    external_data_threshold: 65536,
    enable_dce: true,
    enable_opt: true,
    enable_recover: true,
    override_funcs: [],
    drop_overridden_bodies: false,
    emit_boot_harness: true,
  }
}

///|
pub(all) struct KernelAotBundle {
  summary : String
  stats : @w2m.TranspileStats
  files : Array[@w2m.GeneratedFile]
  data_bin : Bytes?
  is_unkernel_kernel : Bool
}

///|
/// Returns true if the decoded Wasm module looks like an `unkernel` Linux kernel
/// (imports from `"unkernel"` or exports `kw_abi_version` / `ret_from_fork`).
pub fn is_unkernel_module(m : @w2m.WasmModule) -> Bool {
  for imp in m.imports {
    if imp.module_name == "unkernel" {
      return true
    }
  }
  for exp in m.exports {
    if exp.name == "kw_abi_version" || exp.name == "ret_from_fork" {
      return true
    }
  }
  false
}

///|
/// Decodes a WebAssembly binary and returns a concise structural summary.
pub fn inspect_wasm(wasm_bytes : Bytes) -> String raise AotError {
  let m = @w2m.decode(wasm_bytes) catch {
    @w2m.DecodeError::DecodeError(msg) => raise AotError::DecodeFailed(msg)
  }
  @w2m.summarize(m)
}

///|
/// Transpiles a WebAssembly binary (e.g. `unkernel-up.wasm`) into a Pure MoonBit
/// multi-package project using `f4ah6o/wasm2moon`. When `config.emit_boot_harness`
/// is true and the module is an `unkernel` kernel (or explicitly requested via
/// `force_boot_harness`), also attaches `cmd/boot/` (`main.mbt`, `vsock.mbt`,
/// `kwblk.mbt`, `ffi.c`, `moon.pkg`).
pub fn transpile_kernel(
  wasm_bytes : Bytes,
  config~ : KernelAotConfig = KernelAotConfig::default(),
  force_boot_harness~ : Bool = false,
) -> KernelAotBundle raise AotError {
  let m = @w2m.decode(wasm_bytes) catch {
    @w2m.DecodeError::DecodeError(msg) => raise AotError::DecodeFailed(msg)
  }
  let summary = @w2m.summarize(m)
  let is_unkernel = is_unkernel_module(m)
  let w2m_cfg : @w2m.TranspileConfig = {
    mod_name: config.mod_name,
    chunk_size: config.chunk_size,
    external_data_threshold: config.external_data_threshold,
    enable_dce: config.enable_dce,
    enable_opt: config.enable_opt,
    enable_recover: config.enable_recover,
    override_funcs: config.override_funcs,
    drop_overridden_bodies: config.drop_overridden_bodies,
  }
  let out = @w2m.transpile(m, w2m_cfg) catch {
    @w2m.TranspileError::TranspileError(msg) =>
      raise AotError::TranspileFailed(msg)
  }
  let files : Array[@w2m.GeneratedFile] = []
  for f in out.files {
    files.push(f)
  }
  if config.emit_boot_harness && (is_unkernel || force_boot_harness) {
    let harness = emit_unkernel_boot_harness(config.mod_name)
    for hf in harness {
      files.push(hf)
    }
  }
  {
    summary,
    stats: out.stats,
    files,
    data_bin: out.data_bin,
    is_unkernel_kernel: is_unkernel,
  }
}

///|
/// Transpiles a general WebAssembly binary (such as a `binfmt_wasm` guest module)
/// into a Pure MoonBit module without emitting the Linux kernel boot harness.
pub fn transpile_wasm_module(
  wasm_bytes : Bytes,
  mod_name~ : String = "f4ah6o/moon-linux-mod",
  inline_data~ : Bool = true,
) -> KernelAotBundle raise AotError {
  let cfg : KernelAotConfig = {
    ..KernelAotConfig::default(mod_name~),
    external_data_threshold: if inline_data {
      2147483647
    } else {
      65536
    },
    emit_boot_harness: false,
  }
  transpile_kernel(wasm_bytes, config=cfg)
}
