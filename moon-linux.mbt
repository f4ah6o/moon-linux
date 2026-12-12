///|
/// `moon-linux`: A portable Linux machine in MoonBit powered by `wasm2moon` AOT
/// transpilation, combining:
/// - `wasm2moon` AOT WebAssembly-to-Pure-MoonBit kernel transpilation (`aot/`)
/// - Pure MoonBit `AF_VSOCK` & `kwblk` host runtime (Native + Split-ESM JS)
/// - Paravirtualized offload over `kwshm` shared memory
/// - `binfmt_wasm` direct Wasm execution bypassing CPU emulation

///|
pub fn default_config() -> @vm.Config {
  @vm.Config::default()
}

///|
pub fn new_machine(config : @vm.Config) -> @vm.Machine raise @vm.VmError {
  @vm.Machine::new(config)
}

///|
pub fn[T] with_machine(
  config : @vm.Config,
  f : (@vm.Machine) -> T raise,
) -> T raise {
  @vm.with_machine(config, f)
}

///|
pub fn restore(snap : @vm.MachineSnapshot) -> @vm.Machine raise @vm.VmError {
  @vm.Machine::restore(snap)
}

///|
pub fn new_network() -> @net.Network {
  @net.Network::new()
}

///|
pub fn open_host_dir(
  host_root : String,
  read_only~ : Bool = false,
) -> @fs.HostDir {
  @fs.HostDir::new(host_root, read_only~)
}

///|
pub fn read_image(blob : Bytes) -> @oci.Image raise @oci.OciError {
  @oci.Image::read(blob)
}

///|
pub fn crc32(data : Bytes) -> UInt32 {
  @offload.crc32(data)
}

///|
pub fn detect_binary_format(data : Bytes) -> @binfmt.BinaryFormat {
  @binfmt.detect_format(data)
}

///|
pub fn is_direct_wasm(outcome : @engine.ExecOutcome) -> Bool {
  outcome.path_taken == @engine.ExecPath::DirectWasm
}

///|
pub fn is_paravirt_offload(outcome : @engine.ExecOutcome) -> Bool {
  outcome.path_taken == @engine.ExecPath::ParavirtOffload
}

///|
pub fn inspect_wasm(wasm_bytes : Bytes) -> String raise @aot.AotError {
  @aot.inspect_wasm(wasm_bytes)
}

///|
pub fn transpile_kernel(
  wasm_bytes : Bytes,
  config~ : @aot.KernelAotConfig = @aot.KernelAotConfig::default(),
  force_boot_harness~ : Bool = false,
) -> @aot.KernelAotBundle raise @aot.AotError {
  @aot.transpile_kernel(wasm_bytes, config~, force_boot_harness~)
}

///|
pub fn transpile_wasm_module(
  wasm_bytes : Bytes,
  mod_name~ : String = "f4ah6o/moon-linux-mod",
  inline_data~ : Bool = true,
) -> @aot.KernelAotBundle raise @aot.AotError {
  @aot.transpile_wasm_module(wasm_bytes, mod_name~, inline_data~)
}

///|
pub fn new_vsock_host(
  runtime_label~ : String = "moon-linux Pure MoonBit AOT (wasm2moon)",
) -> @aot.VsockHost {
  @aot.VsockHost::new(runtime_label~)
}

///|
pub fn new_wasi_boot_state(
  initrd : Bytes,
  cmdline~ : String = "console=hvc0 rdinit=/init",
) -> @aot.WasiBootState {
  @aot.WasiBootState::new(initrd, cmdline~)
}
