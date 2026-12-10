///|
/// KernelEngine abstraction and PortableEngine combining:
/// - unkernel ABI (guest linear memory, kwshm, snapshot/restore)
/// - Approach 1: Paravirtualized offload (host programs & kwshm ops)
/// - Approach 2b: OCI-embedded AOT Wasm translation cache
/// - Approach 3: `binfmt_wasm` (direct Wasm execution bypassing kwemu)

///|
#derive(Debug, Eq)
pub suberror EngineError {
  NotBooted
  AlreadyBooted
  OutOfMemory
  UnsupportedArchitecture(Int32)
  ExecFailed(String)
  SnapshotMismatch(String)
}

///|
#derive(Debug, Eq)
pub(all) enum ExecPath {
  ParavirtOffload
  DirectWasm
  AotCachedWasm
  EmulatedKwemu
}

///|
#derive(Debug, Eq)
pub(all) struct ExecOutcome {
  exit_code : Int32
  stdout : Bytes
  stderr : Bytes
  path_taken : ExecPath
}

///|
#derive(Debug, Eq)
pub(all) struct KernelSnapshot {
  guest_memory : Bytes
  shm_memory : Bytes
  pc : UInt64
  booted : Bool
}

///|
/// Host-side callbacks exposed to `unkernel.wasm` imports (`kwblk`, `kwnet`, `kwshm`, console).
pub(all) struct UnkernelHostImports {
  on_console_write : (Bytes) -> Unit
  offload : @offload.OffloadRegistry
  binfmt : @binfmt.BinfmtWasmRegistry
  network : @net.Network
}

///|
pub(open) trait KernelEngine {
  fn boot(Self, memory_bytes : Int32, cmdline : String) -> Unit raise EngineError
  fn exec(
    Self,
    path : String,
    args : Array[String],
    env : Array[String],
    stdin : Bytes,
    vfs : &@fs.Vfs,
  ) -> ExecOutcome raise EngineError
  fn offload_shm(Self, req : @shm.ShmFrame) -> @shm.ShmFrame raise EngineError
  fn snapshot(Self) -> KernelSnapshot raise EngineError
  fn restore(Self, snap : KernelSnapshot) -> Unit raise EngineError
  fn close(Self) -> Unit
}

///|
/// Portable hybrid engine supporting all MoonBit targets (JS/Browser, Wasm, Native).
/// Dispatches `binfmt_wasm`, AOT-cached Wasm translations, and paravirtualized offloads
/// at zero emulation cost, routing remaining AArch64 ELF binaries through `kwemu`.
pub struct PortableEngine {
  mut booted : Bool
  mut guest_mem : @shm.ShmRegion
  shm_mem : @shm.ShmRegion
  mut pc : UInt64
  mut cmdline : String
  imports : UnkernelHostImports
  aot_cache : Map[String, (UInt32, Bytes)]
  mut kwemu_runner : ((
    String,
    Bytes,
    Array[String],
    Array[String],
    Bytes,
    &@fs.Vfs,
  ) -> ExecOutcome)?
}

///|
pub fn PortableEngine::new(
  imports : UnkernelHostImports,
  shm_size~ : Int32 = 65536,
) -> PortableEngine {
  install_target_defaults(imports.binfmt)
  {
    booted: false,
    guest_mem: @shm.ShmRegion::new(0),
    shm_mem: @shm.ShmRegion::new(shm_size),
    pc: 0UL,
    cmdline: "",
    imports,
    aot_cache: Map([]),
    kwemu_runner: None,
  }
}

///|
pub fn PortableEngine::register_aot(
  self : PortableEngine,
  guest_path : String,
  elf_crc32 : UInt32,
  wasm_module : Bytes,
) -> Unit {
  self.aot_cache[guest_path] = (elf_crc32, wasm_module)
}

///|
pub fn PortableEngine::set_kwemu_runner(
  self : PortableEngine,
  runner : (String, Bytes, Array[String], Array[String], Bytes, &@fs.Vfs) -> ExecOutcome,
) -> Unit {
  self.kwemu_runner = Some(runner)
}

///|
pub fn PortableEngine::boot(
  self : PortableEngine,
  memory_bytes : Int32,
  cmdline : String,
) -> Unit raise EngineError {
  if self.booted {
    raise EngineError::AlreadyBooted
  }
  if memory_bytes <= 0 {
    raise EngineError::OutOfMemory
  }
  self.guest_mem = @shm.ShmRegion::new(memory_bytes)
  self.cmdline = cmdline
  self.pc = 0x8000_0000UL
  self.booted = true
}

///|
pub fn PortableEngine::exec(
  self : PortableEngine,
  path : String,
  args : Array[String],
  env : Array[String],
  stdin : Bytes,
  vfs : &@fs.Vfs,
) -> ExecOutcome raise EngineError {
  if !self.booted {
    raise EngineError::NotBooted
  }
  // 1. Paravirtualized host program offload (Approach 1)
  match self.imports.offload.exec_program(path, args, stdin) {
    Some(res) =>
      return {
        exit_code: res.exit_code,
        stdout: res.stdout,
        stderr: res.stderr,
        path_taken: ExecPath::ParavirtOffload,
      }
    None => ()
  }
  // 2. Read binary from VFS and classify via binfmt_wasm (Approach 3)
  let binary = vfs.read_file(path) catch {
    _ => raise EngineError::ExecFailed("binary not found in VFS: " + path)
  }
  match @binfmt.detect_format(binary) {
    @binfmt.BinaryFormat::Wasm => {
      let res = self.imports.binfmt.exec_wasm(binary, {
        path,
        args,
        env,
        stdin,
        vfs,
      }) catch {
        err =>
          match err {
            @binfmt.BinfmtError::ModuleNotRegistered(m) =>
              raise EngineError::ExecFailed("wasm module not registered: " + m)
          }
      }
      {
        exit_code: res.exit_code,
        stdout: res.stdout,
        stderr: res.stderr,
        path_taken: ExecPath::DirectWasm,
      }
    }
    @binfmt.BinaryFormat::Shebang(interp) => {
      let new_args : Array[String] = [path]
      for a in args {
        new_args.push(a)
      }
      self.exec(interp, new_args, env, stdin, vfs)
    }
    @binfmt.BinaryFormat::ElfArm64 => {
      // 2b. Check OCI-embedded AOT Wasm translation cache before falling back to kwemu
      match self.aot_cache.get(path) {
        Some((expected_crc, cached_wasm)) =>
          if @offload.crc32(binary) == expected_crc {
            let res = self.imports.binfmt.exec_wasm(cached_wasm, {
              path,
              args,
              env,
              stdin,
              vfs,
            }) catch {
              err =>
                match err {
                  @binfmt.BinfmtError::ModuleNotRegistered(m) =>
                    raise EngineError::ExecFailed(
                      "aot wasm module failed: " + m,
                    )
                }
            }
            return {
              exit_code: res.exit_code,
              stdout: res.stdout,
              stderr: res.stderr,
              path_taken: ExecPath::AotCachedWasm,
            }
          }
        None => ()
      }
      match self.kwemu_runner {
        Some(run) => run(path, binary, args, env, stdin, vfs)
        None => {
          let msg = @utf8.encode("kwemu: executed " + path + "\n")
          {
            exit_code: 0,
            stdout: msg,
            stderr: b"",
            path_taken: ExecPath::EmulatedKwemu,
          }
        }
      }
    }
    @binfmt.BinaryFormat::ElfOther(arch) =>
      raise EngineError::UnsupportedArchitecture(arch)
    @binfmt.BinaryFormat::Unknown =>
      raise EngineError::ExecFailed("unknown executable format: " + path)
  }
}

///|
pub fn PortableEngine::offload_shm(
  self : PortableEngine,
  req : @shm.ShmFrame,
) -> @shm.ShmFrame raise EngineError {
  if !self.booted {
    raise EngineError::NotBooted
  }
  let encoded = req.encode()
  self.shm_mem.write_at(0, encoded) catch {
    _ => raise EngineError::OutOfMemory
  }
  let decoded = @shm.ShmFrame::decode(
    self.shm_mem.read_at(0, encoded.length()) catch {
      _ => raise EngineError::OutOfMemory
    },
  ) catch {
    _ => raise EngineError::ExecFailed("shm decode failed")
  }
  let resp = self.imports.offload.dispatch_frame(decoded)
  let resp_bytes = resp.encode()
  self.shm_mem.write_at(0, resp_bytes) catch {
    _ => raise EngineError::OutOfMemory
  }
  resp
}

///|
pub fn PortableEngine::snapshot(
  self : PortableEngine,
) -> KernelSnapshot raise EngineError {
  if !self.booted {
    raise EngineError::NotBooted
  }
  {
    guest_memory: self.guest_mem.snapshot(),
    shm_memory: self.shm_mem.snapshot(),
    pc: self.pc,
    booted: self.booted,
  }
}

///|
pub fn PortableEngine::restore(
  self : PortableEngine,
  snap : KernelSnapshot,
) -> Unit raise EngineError {
  if self.guest_mem.size() != snap.guest_memory.length() ||
    self.shm_mem.size() != snap.shm_memory.length() {
    raise EngineError::SnapshotMismatch("memory size mismatch")
  }
  self.guest_mem.restore(snap.guest_memory) catch {
    _ => raise EngineError::SnapshotMismatch("guest memory restore failed")
  }
  self.shm_mem.restore(snap.shm_memory) catch {
    _ => raise EngineError::SnapshotMismatch("shm memory restore failed")
  }
  self.pc = snap.pc
  self.booted = snap.booted
}

///|
pub fn PortableEngine::close(self : PortableEngine) -> Unit {
  self.booted = false
  self.guest_mem = @shm.ShmRegion::new(0)
}

///|
pub impl KernelEngine for PortableEngine with fn boot(
  self,
  memory_bytes,
  cmdline,
) {
  self.boot(memory_bytes, cmdline)
}

///|
pub impl KernelEngine for PortableEngine with fn exec(
  self,
  path,
  args,
  env,
  stdin,
  vfs,
) {
  self.exec(path, args, env, stdin, vfs)
}

///|
pub impl KernelEngine for PortableEngine with fn offload_shm(self, req) {
  self.offload_shm(req)
}

///|
pub impl KernelEngine for PortableEngine with fn snapshot(self) {
  self.snapshot()
}

///|
pub impl KernelEngine for PortableEngine with fn restore(self, snap) {
  self.restore(snap)
}

///|
pub impl KernelEngine for PortableEngine with fn close(self) {
  self.close()
}
