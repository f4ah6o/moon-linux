///|
fn main {
  let net = @lib.new_network()
  net.listen("db", 5432, fn(q) { b"OK:" + q }) catch {
    _ => ()
  }
  let image : @oci.Image = {
    name: "alpine",
    tag: "3.24",
    arch: "arm64",
    entrypoint: ["/bin/sh"],
    env: ["PATH=/usr/local/bin:/usr/bin:/bin"],
    aot_cache: [],
    layers: [
      {
        files: [
          ("/etc/alpine-release", b"3.24.0\n"),
          ("/usr/bin/worker.wasm", b"\x00asm\x01\x00\x00\x00"),
          (
            "/bin/sh", b"\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00",
          ),
        ],
        whiteouts: [],
      },
    ],
  }
  let cfg : @vm.Config = {
    ..@lib.default_config(),
    image: Some(image),
    memory_bytes: 65536,
    network: Some(net),
    network_name: "app",
    programs: [
      (
        "/usr/local/bin/fast-crc32",
        fn(_args, stdin) {
          let sum = @lib.crc32(stdin)
          @offload.ProgramResult::ok(@utf8.encode(sum.to_string()))
        },
      ),
    ],
    wasm_bins: [
      (
        "/usr/bin/worker.wasm",
        fn(_bin, ctx) {
          let ver = ctx.vfs.read_file("/etc/alpine-release") catch { _ => b"" }
          {
            exit_code: 0,
            stdout: b"binfmt_wasm on Alpine " + ver,
            stderr: b"",
          }
        },
      ),
    ],
  }
  @lib.with_machine(cfg, fn(vm) raise {
    let r1 = vm.exec("/usr/local/bin/fast-crc32", stdin=b"moon-linux")
    let r2 = vm.exec("/usr/bin/worker.wasm")
    let r3 = vm.exec("/bin/sh")
    let db_res = vm.dial("db", 5432, b"SELECT 1")
    println("1. Offload: " + path_label(r1.path_taken))
    println("2. Binfmt : " + path_label(r2.path_taken))
    println("3. Kwemu  : " + path_label(r3.path_taken))
    println("DB reply len = " + db_res.length().to_string())
  }) catch {
    err => println("vm error: " + err.to_string())
  }
}

///|
fn path_label(p : @engine.ExecPath) -> String {
  match p {
    @engine.ExecPath::ParavirtOffload => "ParavirtOffload (host speed)"
    @engine.ExecPath::DirectWasm => "DirectWasm (binfmt_wasm, no emulation)"
    @engine.ExecPath::AotCachedWasm => "AotCachedWasm (OCI pre-translated)"
    @engine.ExecPath::EmulatedKwemu => "EmulatedKwemu (aarch64)"
  }
}
