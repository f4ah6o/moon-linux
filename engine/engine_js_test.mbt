///|
test "js target executes raw WebAssembly binary via WebAssembly.Instance" {
  // Valid 41-byte Wasm module: (module (func (export "main") (result i32) (i32.const 42)))
  let wasm_ret42 : Bytes = [
    0x00, 0x61, 0x73, 0x6d, // \0asm
     0x01, 0x00, 0x00, 0x00, // version 1
     0x01, 0x05, 0x01, 0x60, 0x00, 0x01, 0x7f, // type: () -> i32
     0x03, 0x02, 0x01, 0x00, // func 0 -> type 0
     0x07, 0x08, 0x01, 0x04, 0x6d, 0x61, 0x69, 0x6e, 0x00, 0x00, // export "main"
     0x0a, 0x06, 0x01, 0x04, 0x00, 0x41, 0x2a, 0x0b, // code: i32.const 42; end
  ]
  let eng = @engine.PortableEngine::new({
    on_console_write: fn(_b) { () },
    offload: @offload.OffloadRegistry::new(),
    binfmt: @binfmt.BinfmtWasmRegistry::new(),
    network: @net.Network::new(),
  })
  eng.boot(4096, "")
  let vfs = @fs.MemFs::new()
  vfs.write_file("/bin/real.wasm", wasm_ret42, mode=0o755)
  // No explicit handler registered: executes via real WebAssembly.Instance fallback!
  let res = eng.exec("/bin/real.wasm", [], [], b"", vfs)
  assert_eq(res.path_taken, @engine.ExecPath::DirectWasm)
  assert_eq(res.exit_code, 42)
  let cached = @engine.js_wasm_module_cache_size()
  assert_true(cached > 0)
  let repeated = eng.exec("/bin/real.wasm", [], [], b"", vfs)
  assert_eq(repeated.exit_code, 42)
  assert_eq(@engine.js_wasm_module_cache_size(), cached)
}

///|
test "js AOT takes the real Wasm path only for the matching ELF" {
  let elf = b"\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00"
  let wasm = b"\x00asm\x01\x00\x00\x00\x01\x05\x01\x60\x00\x01\x7f\x03\x02\x01\x00\x07\x08\x01\x04main\x00\x00\x0a\x06\x01\x04\x00\x41\x2a\x0b"
  let eng = @engine.PortableEngine::new({
    on_console_write: fn(_) { () },
    offload: @offload.OffloadRegistry::new(),
    binfmt: @binfmt.BinfmtWasmRegistry::new(),
    network: @net.Network::new(),
  })
  eng.boot(4096, "")
  eng.set_kwemu_runner(fn(_, _, _, _, _, _) {
    {
      exit_code: 23,
      stdout: b"",
      stderr: b"",
      path_taken: @engine.ExecPath::EmulatedKwemu,
    }
  })
  eng.register_aot("/bin/elf", @offload.crc32(elf), wasm)
  let vfs = @fs.MemFs::new()
  vfs.write_file("/bin/elf", elf, mode=0o755)
  let hit = eng.exec("/bin/elf", [], [], b"", vfs)
  assert_eq(hit.path_taken, @engine.ExecPath::AotCachedWasm)
  assert_eq(hit.exit_code, 42)
  vfs.write_file("/bin/elf", elf + b"\x00", mode=0o755)
  let miss = eng.exec("/bin/elf", [], [], b"", vfs)
  assert_eq(miss.path_taken, @engine.ExecPath::EmulatedKwemu)
  assert_eq(miss.exit_code, 23)
}
