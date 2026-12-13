///|
/// Real MoonBit host-command exports invoked directly from inside the live Linux 7.x
/// kernel (`wasm2moon` Split-ESM / `unkernel`) via `createKernel({ shm: true, commands })` over AF_VSOCK.

///|
/// Real 41-byte WebAssembly module: (module (func (export "main") (result i32) (i32.const 42)))
fn sample_wasm_pod() -> Bytes {
  [
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x05, 0x01, 0x60, 0x00,
    0x01, 0x7f, 0x03, 0x02, 0x01, 0x00, 0x07, 0x08, 0x01, 0x04, 0x6d, 0x61, 0x69,
    0x6e, 0x00, 0x00, 0x0a, 0x06, 0x01, 0x04, 0x00, 0x41, 0x2a, 0x0b,
  ]
}

///|
/// Streaming CRC32 initializer (called once per `moon-crc32` invocation).
pub fn demo_crc32_init() -> UInt32 {
  @offload.crc32_init()
}

///|
/// Streaming CRC32 chunk update (called per `ctx.stdin` chunk without full-buffer copy).
pub fn demo_crc32_update(state : UInt32, chunk : Bytes) -> UInt32 {
  @offload.crc32_update(state, chunk)
}

///|
/// Streaming CRC32 finalizer returning the guest stdout line.
pub fn demo_crc32_finish(state : UInt32, total_bytes : Int32) -> String {
  let sum = @offload.crc32_finish(state)
  sum.to_string() +
  " " +
  total_bytes.to_string() +
  " bytes (moon-linux streaming offload)"
}

///|
/// One-shot CRC32 (kept for backward compatibility).
pub fn demo_crc32_bytes(data : Bytes) -> String {
  let sum = @offload.crc32(data)
  sum.to_string() +
  " " +
  data.length().to_string() +
  " bytes (moon-linux offload)"
}

///|
/// Called by the guest Linux command `moon-rle` (compresses stdin bytes on the host in MoonBit).
pub fn demo_rle_bytes(data : Bytes) -> String {
  let comp = @offload.rle_compress(data)
  "rle: " +
  data.length().to_string() +
  " B -> " +
  comp.length().to_string() +
  " B (moon-linux offload)"
}

///|
/// Called by the guest Linux command `moon-wasm`: executes a real `.wasm` binary directly via
/// `binfmt_wasm` (`WebAssembly.Instance` with compiled `WebAssembly.Module` cache).
pub fn demo_run_wasm_pod() -> String {
  let img : @oci.Image = {
    name: "moon-wasm-pod",
    tag: "0.1",
    arch: "arm64",
    entrypoint: ["/usr/bin/pod.wasm"],
    env: [],
    layers: [
      { files: [("/usr/bin/pod.wasm", sample_wasm_pod())], whiteouts: [], },
    ],
    aot_cache: [],
  }
  let cfg : @vm.Config = {
    ..@lib.default_config(),
    image: Some(img),
    memory_bytes: 16384,
  }
  let res = @lib.with_machine(cfg, fn(m) raise {
    let r = m.exec("/usr/bin/pod.wasm")
    let tag = match r.path_taken {
      @engine.ExecPath::DirectWasm => "DirectWasm"
      @engine.ExecPath::AotCachedWasm => "AotCachedWasm"
      @engine.ExecPath::ParavirtOffload => "ParavirtOffload"
      @engine.ExecPath::EmulatedKwemu => "EmulatedKwemu"
    }
    "binfmt_wasm executed /usr/bin/pod.wasm -> exit=" +
    r.exit_code.to_string() +
    " path=" +
    tag
  }) catch {
    _ => "binfmt_wasm error"
  }
  res
}

///|
/// Benchmark helper: computes CRC32 over `kb` KiB of zero bytes using the target-optimized kernel.
pub fn demo_bench_crc32_kb(kb : Int32) -> UInt32 {
  let buf = Bytes::make(kb * 1024, b'\x00')
  @offload.crc32(buf)
}

///|
/// Benchmark helper: executes `sample_wasm_pod` `runs` times through `binfmt_wasm` (hitting Module cache).
pub fn demo_bench_wasm_runs(runs : Int32) -> Int32 {
  let img : @oci.Image = {
    name: "moon-wasm-bench",
    tag: "0.1",
    arch: "arm64",
    entrypoint: ["/usr/bin/pod.wasm"],
    env: [],
    layers: [
      { files: [("/usr/bin/pod.wasm", sample_wasm_pod())], whiteouts: [], },
    ],
    aot_cache: [],
  }
  let cfg : @vm.Config = {
    ..@lib.default_config(),
    image: Some(img),
    memory_bytes: 16384,
  }
  @lib.with_machine(cfg, fn(m) raise {
    let mut total = 0
    for _i = 0; _i < runs; _i = _i + 1 {
      let r = m.exec("/usr/bin/pod.wasm")
      total = total + r.exit_code
    }
    total
  }) catch {
    _ => -1
  }
}

///|
pub fn demo_k3s_snapshot_info() -> String {
  let _ = @utf8.encode("ok")
  let _ = @fs.MemFs::new()
  let _ = @net.Network::new()
  "k3s server --disable=traefik,servicelb,metrics-server --flannel-backend=none"
}

///|
/// Transpiles the sample Wasm pod into Pure MoonBit source via `f4ah6o/wasm2moon`
/// right inside the browser/JS demo bundle.
pub fn demo_transpile_wasm_pod() -> String {
  let bundle = @aot.transpile_wasm_module(
    sample_wasm_pod(),
    mod_name="f4ah6o/moon-wasm-pod-aot",
  ) catch {
    err => return "wasm2moon error: " + err.to_string()
  }
  "wasm2moon AOT: " +
  bundle.summary +
  " -> " +
  bundle.files.length().to_string() +
  " MoonBit files (" +
  bundle.stats.num_chunks.to_string() +
  " chunk)"
}
