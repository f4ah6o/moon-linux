///|
/// `moon-linux`: A portable Linux machine in MoonBit combining:
/// - `unkernel` ABI (real Linux kernel + kwemu AArch64 user space)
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
