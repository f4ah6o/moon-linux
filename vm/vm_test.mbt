///|
test "with_machine runs oci image, binfmt_wasm, offload, and snapshot restore" {
  let alpine : @oci.Image = {
    name: "alpine",
    tag: "3.24",
    arch: "arm64",
    entrypoint: ["/bin/sh"],
    env: ["PATH=/bin:/usr/bin"],
    aot_cache: [],
    layers: [
      {
        files: [
          ("/etc/alpine-release", b"3.24.0\n"),
          ("/usr/bin/mbt-worker.wasm", b"\x00asm\x01\x00\x00\x00"),
          (
            "/bin/sh", b"\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00",
          ),
        ],
        whiteouts: [],
      },
    ],
  }
  let cfg : @vm.Config = {
    ..@vm.Config::default(),
    image: Some(alpine),
    memory_bytes: 1024 * 64,
    programs: [
      (
        "/usr/local/bin/host-sum",
        fn(_args, stdin) {
          let sum = @offload.crc32(stdin)
          if sum == 0xcbf43926U {
            @offload.ProgramResult::ok(b"3421780262")
          } else {
            @offload.ProgramResult::err(1, b"mismatch")
          }
        },
      ),
    ],
    wasm_bins: [
      (
        "/usr/bin/mbt-worker.wasm",
        fn(_bin, ctx) {
          let rel = ctx.vfs.read_file("/etc/alpine-release") catch { _ => b"" }
          { exit_code: 0, stdout: b"wasm-direct:" + rel, stderr: b"", }
        },
      ),
    ],
  }
  let snap = @vm.with_machine(cfg, fn(m) raise {
    assert_eq(m.read_file("/etc/alpine-release"), b"3.24.0\n")
    // Approach 1: Paravirtualized offload
    let r_offload = m.exec("/usr/local/bin/host-sum", stdin=b"123456789")
    assert_eq(r_offload.path_taken, @engine.ExecPath::ParavirtOffload)
    assert_eq(r_offload.stdout, b"3421780262")
    assert_eq(m.offload_crc32(b"123456789"), 0xcbf43926U)
    // Approach 3: binfmt_wasm direct execution
    let r_wasm = m.exec("/usr/bin/mbt-worker.wasm")
    assert_eq(r_wasm.path_taken, @engine.ExecPath::DirectWasm)
    assert_eq(r_wasm.stdout, b"wasm-direct:3.24.0\n")
    m.write_file("/tmp/state.txt", b"checkpoint-1")
    m.snapshot()
  })
  // Restore snapshot into a fresh machine
  let clone = @vm.Machine::restore(snap)
  assert_eq(clone.read_file("/tmp/state.txt"), b"checkpoint-1")
  clone.close()
}

///|
test "confined host mount blocks path traversal" {
  let host_dir = @fs.HostDir::new("/host/project", read_only=false)
  let cfg : @vm.Config = {
    ..@vm.Config::default(),
    memory_bytes: 4096,
    mounts: [("/work", host_dir)],
  }
  @vm.with_machine(cfg, fn(m) raise {
    m.write_file("/work/hello.txt", b"world")
    assert_eq(m.read_file("/work/hello.txt"), b"world")
    assert_eq(
      host_dir.resolve("../etc/passwd") catch {
        _ => "blocked"
      },
      "blocked",
    )
  })
}

///|
test "oci aot_cache accelerates aarch64 elf via binfmt_wasm" {
  let elf_bin = b"\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00"
  let elf_crc = @offload.crc32(elf_bin)
  let img : @oci.Image = {
    name: "alpine",
    tag: "3.24",
    arch: "arm64",
    entrypoint: ["/bin/busybox"],
    env: [],
    layers: [{ files: [("/bin/busybox", elf_bin)], whiteouts: [], }],
    aot_cache: [
      {
        guest_path: "/bin/busybox",
        elf_crc32: elf_crc,
        wasm_module: b"\x00asm\x01\x00\x00\x00",
      },
    ],
  }
  let restored = @oci.Image::read(img.save())
  let cfg : @vm.Config = {
    ..@vm.Config::default(),
    image: Some(restored),
    memory_bytes: 4096,
    wasm_bins: [
      (
        "/bin/busybox",
        fn(_bin, _ctx) {
          { exit_code: 0, stdout: b"aot-busybox-fast\n", stderr: b"", }
        },
      ),
    ],
  }
  @vm.with_machine(cfg, fn(m) raise {
    let res = m.exec("/bin/busybox")
    assert_eq(res.path_taken, @engine.ExecPath::AotCachedWasm)
    assert_eq(res.stdout, b"aot-busybox-fast\n")
  })
}
