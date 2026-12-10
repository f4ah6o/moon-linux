///|
test "portable engine dispatches offload, binfmt_wasm, and elf_arm64" {
  let offload = @offload.OffloadRegistry::new()
  offload.register_program("/usr/local/bin/fast-hash", fn(_args, stdin) {
    let sum = @offload.crc32(stdin)
    @offload.ProgramResult::ok(@utf8.encode(sum.to_string()))
  })
  let binfmt = @binfmt.BinfmtWasmRegistry::new()
  binfmt.register("/bin/app.wasm", fn(_bin, ctx) {
    { exit_code: 0, stdout: b"wasm:" + ctx.stdin, stderr: b"", }
  })
  let eng = @engine.PortableEngine::new({
    on_console_write: fn(_b) { () },
    offload,
    binfmt,
    network: @net.Network::new(),
  })
  eng.boot(1024 * 64, "console=ttyS0")
  let vfs = @fs.MemFs::new()
  vfs.write_file("/bin/app.wasm", b"\x00asm\x01\x00\x00\x00", mode=0o755)
  vfs.write_file(
    "/bin/busybox",
    b"\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00",
    mode=0o755,
  )
  let r1 = eng.exec("/usr/local/bin/fast-hash", [], [], b"123456789", vfs)
  assert_eq(r1.path_taken, @engine.ExecPath::ParavirtOffload)
  assert_eq(r1.stdout, b"3421780262")
  let r2 = eng.exec("/bin/app.wasm", [], [], b"ok", vfs)
  assert_eq(r2.path_taken, @engine.ExecPath::DirectWasm)
  assert_eq(r2.stdout, b"wasm:ok")
  let r3 = eng.exec("/bin/busybox", [], [], b"", vfs)
  assert_eq(r3.path_taken, @engine.ExecPath::EmulatedKwemu)
}
