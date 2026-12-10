///|
test "detect_format classifies wasm, aarch64 elf, amd64 elf, and shebang" {
  let wasm_hdr = b"\x00asm\x01\x00\x00\x00"
  assert_eq(@binfmt.detect_format(wasm_hdr), @binfmt.BinaryFormat::Wasm)
  // Minimal 20-byte ELF header with e_machine = 183 (0xB7, AArch64)
  let elf_arm64 = b"\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00"
  assert_eq(@binfmt.detect_format(elf_arm64), @binfmt.BinaryFormat::ElfArm64)
  // Minimal 20-byte ELF header with e_machine = 62 (0x3E, x86_64)
  let elf_x64 = b"\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x3e\x00"
  assert_eq(@binfmt.detect_format(elf_x64), @binfmt.BinaryFormat::ElfOther(62))
  let shebang = b"#!/bin/sh\necho hi\n"
  assert_eq(
    @binfmt.detect_format(shebang),
    @binfmt.BinaryFormat::Shebang("/bin/sh"),
  )
}

///|
test "binfmt_wasm executes registered wasm binary bypassing kwemu" {
  let vfs = @fs.MemFs::new()
  vfs.write_file("/data/msg.txt", b"from vfs", mode=0o644)
  let reg = @binfmt.BinfmtWasmRegistry::new()
  reg.register("/usr/bin/my-mbt-tool.wasm", fn(_bin, ctx) {
    let content = ctx.vfs.read_file("/data/msg.txt") catch { _ => b"" }
    { exit_code: 0, stdout: content, stderr: b"", }
  })
  let res = reg.exec_wasm(b"\x00asm\x01\x00\x00\x00", {
    path: "/usr/bin/my-mbt-tool.wasm",
    args: [],
    env: [],
    stdin: b"",
    vfs,
  })
  assert_eq(res.exit_code, 0)
  assert_eq(res.stdout, b"from vfs")
}
