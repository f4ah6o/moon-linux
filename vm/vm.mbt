///|
/// High-level Linux machine API (`Machine`, `Config`, `with_machine`, `Snapshot`, `restore`)
/// modeled after `goccy/go-linux` and built on `unkernel` + paravirtualized offload + `binfmt_wasm`.

///|
#derive(Debug, Eq)
pub suberror VmError {
  Oci(@oci.OciError)
  Engine(@engine.EngineError)
  Fs(@fs.FsError)
  Net(@net.NetError)
  Closed
}

///|
pub(all) struct Config {
  image : @oci.Image?
  memory_bytes : Int32
  net_policy : @net.NetPolicy
  network : @net.Network?
  network_name : String
  network_aliases : Array[String]
  mounts : Array[(String, @fs.HostDir)]
  programs : Array[(String, @offload.HostProgram)]
  wasm_bins : Array[(String, @binfmt.WasmModuleHandler)]
  env : Array[String]
  work_dir : String
}

///|
/// Secure-by-default zero-trust machine configuration (64 KiB test / 64 MiB default).
pub fn Config::default() -> Config {
  {
    image: None,
    memory_bytes: 64 * 1024 * 1024,
    net_policy: @net.NetPolicy::Isolated,
    network: None,
    network_name: "moon-linux",
    network_aliases: [],
    mounts: [],
    programs: [],
    wasm_bins: [],
    env: ["PATH=/usr/local/bin:/usr/bin:/bin"],
    work_dir: "/",
  }
}

///|
pub struct MachineSnapshot {
  kernel : @engine.KernelSnapshot
  rootfs : @fs.OverlayFs
  config : Config
}

///|
pub struct Machine {
  config : Config
  engine : @engine.PortableEngine
  rootfs : @fs.OverlayFs
  offload : @offload.OffloadRegistry
  binfmt : @binfmt.BinfmtWasmRegistry
  network : @net.Network
  mut closed : Bool
}

///|
pub fn Machine::new(config : Config) -> Machine raise VmError {
  let lower = match config.image {
    Some(img) => img.build_rootfs() catch { e => raise VmError::Oci(e) }
    None => @fs.MemFs::new()
  }
  let rootfs = @fs.OverlayFs::new(lower)
  let offload = @offload.OffloadRegistry::new()
  for prog in config.programs {
    offload.register_program(prog.0, prog.1)
  }
  let binfmt = @binfmt.BinfmtWasmRegistry::new()
  for wb in config.wasm_bins {
    binfmt.register(wb.0, wb.1)
  }
  let network = match config.network {
    Some(n) => n
    None => @net.Network::new()
  }
  let _ = network.register(config.network_name, aliases=config.network_aliases)
  let eng = @engine.PortableEngine::new({
    on_console_write: fn(_b) { () },
    offload,
    binfmt,
    network,
  })
  match config.image {
    Some(img) =>
      for entry in img.aot_cache {
        eng.register_aot(entry.guest_path, entry.elf_crc32, entry.wasm_module)
      }
    None => ()
  }
  eng.boot(config.memory_bytes, "console=ttyS0 quiet") catch {
    e => raise VmError::Engine(e)
  }
  { config, engine: eng, rootfs, offload, binfmt, network, closed: false, }
}

///|
fn Machine::resolve_mount(
  self : Machine,
  guest_path : String,
) -> (&@fs.Vfs, String)? {
  let norm = @fs.normalize_path(guest_path)
  for m in self.config.mounts {
    let mp = @fs.normalize_path(m.0)
    if norm == mp {
      return Some((m.1, "/"))
    }
    let prefix = if mp == "/" { "/" } else { mp + "/" }
    if norm.has_prefix(prefix) {
      let chars = norm.to_array()
      let plen = prefix.to_array().length()
      let rel = StringBuilder()
      for i = plen; i < chars.length(); i = i + 1 {
        rel.write_char(chars[i])
      }
      return Some((m.1, rel.to_string()))
    }
  }
  None
}

///|
pub fn Machine::read_file(self : Machine, path : String) -> Bytes raise VmError {
  if self.closed {
    raise VmError::Closed
  }
  match self.resolve_mount(path) {
    Some((host_dir, rel)) =>
      host_dir.read_file(rel) catch {
        e => raise VmError::Fs(e)
      }
    None => self.rootfs.read_file(path) catch { e => raise VmError::Fs(e) }
  }
}

///|
pub fn Machine::write_file(
  self : Machine,
  path : String,
  data : Bytes,
  mode~ : Int32 = 0o644,
) -> Unit raise VmError {
  if self.closed {
    raise VmError::Closed
  }
  match self.resolve_mount(path) {
    Some((host_dir, rel)) =>
      host_dir.write_file(rel, data, mode~) catch {
        e => raise VmError::Fs(e)
      }
    None =>
      self.rootfs.write_file(path, data, mode~) catch {
        e => raise VmError::Fs(e)
      }
  }
}

///|
pub fn Machine::exec(
  self : Machine,
  path : String,
  args~ : Array[String] = [],
  stdin~ : Bytes = b"",
) -> @engine.ExecOutcome raise VmError {
  if self.closed {
    raise VmError::Closed
  }
  self.engine.exec(path, args, self.config.env, stdin, self.rootfs) catch {
    e => raise VmError::Engine(e)
  }
}

///|
/// Executes a paravirtualized CRC32 calculation over `kwshm` shared memory.
pub fn Machine::offload_crc32(
  self : Machine,
  data : Bytes,
) -> UInt32 raise VmError {
  if self.closed {
    raise VmError::Closed
  }
  let req = @shm.ShmFrame::new(@offload.OP_CRC32, 0, 1U, data)
  let resp = self.engine.offload_shm(req) catch {
    e => raise VmError::Engine(e)
  }
  @shm.read_u32_le(resp.payload, 0)
}

///|
/// Executes a paravirtualized RLE compression over `kwshm` shared memory.
pub fn Machine::offload_compress(
  self : Machine,
  data : Bytes,
) -> Bytes raise VmError {
  if self.closed {
    raise VmError::Closed
  }
  let req = @shm.ShmFrame::new(@offload.OP_RLE_COMPRESS, 0, 2U, data)
  let resp = self.engine.offload_shm(req) catch {
    e => raise VmError::Engine(e)
  }
  resp.payload
}

///|
pub fn Machine::dial(
  self : Machine,
  host : String,
  port : Int32,
  payload : Bytes,
) -> Bytes raise VmError {
  if self.closed {
    raise VmError::Closed
  }
  self.network.dial(host, port, payload, policy=self.config.net_policy) catch {
    e => raise VmError::Net(e)
  }
}

///|
pub fn Machine::snapshot(self : Machine) -> MachineSnapshot raise VmError {
  if self.closed {
    raise VmError::Closed
  }
  let k = self.engine.snapshot() catch { e => raise VmError::Engine(e) }
  { kernel: k, rootfs: self.rootfs.clone(), config: self.config, }
}

///|
pub fn Machine::restore(snap : MachineSnapshot) -> Machine raise VmError {
  let vm = Machine::new(snap.config)
  vm.engine.restore(snap.kernel) catch {
    e => raise VmError::Engine(e)
  }
  let cloned_upper = snap.rootfs.upper.clone()
  cloned_upper.entries.each(fn(k, v) { vm.rootfs.upper.entries[k] = v })
  snap.rootfs.whiteouts.each(fn(k, v) { vm.rootfs.whiteouts[k] = v })
  vm
}

///|
pub fn Machine::close(self : Machine) -> Unit {
  if !self.closed {
    self.engine.close()
    self.closed = true
  }
}

///|
/// Scoped machine runner that guarantees cleanup even when errors occur.
pub fn[T] with_machine(config : Config, f : (Machine) -> T raise) -> T raise {
  let vm = Machine::new(config)
  errdefer vm.close()
  let res = f(vm)
  vm.close()
  res
}
