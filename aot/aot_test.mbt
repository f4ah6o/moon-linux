///|
/// Minimal valid Wasm module: (module (func (export "main") (result i32) (i32.const 42)))
fn sample_wasm_bin() -> Bytes {
  [
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x05, 0x01, 0x60, 0x00,
    0x01, 0x7f, 0x03, 0x02, 0x01, 0x00, 0x07, 0x08, 0x01, 0x04, 0x6d, 0x61, 0x69,
    0x6e, 0x00, 0x00, 0x0a, 0x06, 0x01, 0x04, 0x00, 0x41, 0x2a, 0x0b,
  ]
}

///|
fn write_vsock_hdr(
  mem : FixedArray[Byte],
  off : Int32,
  src_port : Int32,
  dst_port : Int32,
  len : Int32,
  op : Int32,
  flags : Int32,
) -> Unit {
  for i = 0; i < 44; i = i + 1 {
    mem[off + i] = b'\x00'
  }
  // src_port @ +16, dst_port @ +20, len @ +24, type @ +28, op @ +30, flags @ +32
  mem[off + 16] = (src_port & 0xFF).to_byte()
  mem[off + 17] = ((src_port >> 8) & 0xFF).to_byte()
  mem[off + 20] = (dst_port & 0xFF).to_byte()
  mem[off + 21] = ((dst_port >> 8) & 0xFF).to_byte()
  mem[off + 24] = (len & 0xFF).to_byte()
  mem[off + 25] = ((len >> 8) & 0xFF).to_byte()
  mem[off + 28] = b'\x01'
  mem[off + 30] = (op & 0xFF).to_byte()
  mem[off + 31] = ((op >> 8) & 0xFF).to_byte()
  mem[off + 32] = (flags & 0xFF).to_byte()
}

///|
fn read_le_u16(mem : FixedArray[Byte], off : Int32) -> Int32 {
  mem[off].to_int() | (mem[off + 1].to_int() << 8)
}

///|
fn read_le_i32(mem : FixedArray[Byte], off : Int32) -> Int32 {
  mem[off].to_int() |
  (mem[off + 1].to_int() << 8) |
  (mem[off + 2].to_int() << 16) |
  (mem[off + 3].to_int() << 24)
}

///|
test "wasm2moon inspect_wasm and transpile_kernel end-to-end" {
  let summary = @aot.inspect_wasm(sample_wasm_bin())
  assert_true(summary.contains("defined_funcs=1"))
  assert_true(summary.contains("exports=1"))

  let bundle = @aot.transpile_kernel(
    sample_wasm_bin(),
    config=@aot.KernelAotConfig::default(mod_name="f4ah6o/test-kernel"),
    force_boot_harness=true,
  )
  assert_eq(bundle.is_unkernel_kernel, false)
  assert_eq(bundle.stats.num_defined_funcs, 1)
  assert_eq(bundle.stats.num_chunks, 1)

  let mut has_rt = false
  let mut has_chunk = false
  let mut has_boot_main = false
  let mut has_boot_ffi = false
  for f in bundle.files {
    if f.path == "rt/runtime.mbt" {
      has_rt = true
    } else if f.path == "chunk_000/funcs.mbt" {
      has_chunk = true
    } else if f.path == "cmd/boot/main.mbt" {
      has_boot_main = true
    } else if f.path == "cmd/boot/ffi.c" {
      has_boot_ffi = true
    }
  }
  assert_true(has_rt)
  assert_true(has_chunk)
  assert_true(has_boot_main)
  assert_true(has_boot_ffi)
}

///|
test "VsockHost handles echo, streaming moon-crc32, moon-info, moon-rle, and custom port" {
  let mem = FixedArray::make(65536, b'\x00')
  let irq_addr = 16
  let hdr_addr = 64
  let data_addr = 128
  let rx_addr = 512
  let host = @aot.VsockHost::new()
  host.register_service(2000, fn(req) { b"PONG:" + req })

  // 1. Port 1001 (moon-crc32): streaming "12345" + "6789" -> cbf43926\n
  write_vsock_hdr(
    mem,
    hdr_addr,
    40001,
    @aot.VSOCK_PORT_CRC32,
    0,
    @aot.VSOCK_OP_REQUEST,
    0,
  )
  assert_eq(host.send(mem, irq_addr, hdr_addr, 0, 0), 0)
  assert_true((read_le_i32(mem, irq_addr) & @aot.VSOCK_IRQ_BIT) != 0)
  let n_resp = host.recv(mem, rx_addr, 256)
  assert_eq(n_resp, 44)
  assert_eq(read_le_u16(mem, rx_addr + 30), @aot.VSOCK_OP_RESPONSE)

  let part1 = b"12345"
  for i = 0; i < part1.length(); i = i + 1 {
    mem[data_addr + i] = part1[i]
  }
  write_vsock_hdr(
    mem,
    hdr_addr,
    40001,
    @aot.VSOCK_PORT_CRC32,
    5,
    @aot.VSOCK_OP_RW,
    0,
  )
  assert_eq(host.send(mem, irq_addr, hdr_addr, data_addr, 5), 0)
  ignore(host.recv(mem, rx_addr, 256))

  let part2 = b"6789"
  for i = 0; i < part2.length(); i = i + 1 {
    mem[data_addr + i] = part2[i]
  }
  write_vsock_hdr(
    mem,
    hdr_addr,
    40001,
    @aot.VSOCK_PORT_CRC32,
    4,
    @aot.VSOCK_OP_RW,
    0,
  )
  assert_eq(host.send(mem, irq_addr, hdr_addr, data_addr, 4), 0)
  ignore(host.recv(mem, rx_addr, 256))

  write_vsock_hdr(
    mem,
    hdr_addr,
    40001,
    @aot.VSOCK_PORT_CRC32,
    0,
    @aot.VSOCK_OP_SHUTDOWN,
    @aot.VSOCK_SHUTDOWN_SEND,
  )
  assert_eq(host.send(mem, irq_addr, hdr_addr, 0, 0), 0)
  let n_crc = host.recv(mem, rx_addr, 256)
  assert_eq(n_crc, 44 + 9)
  assert_eq(read_le_u16(mem, rx_addr + 30), @aot.VSOCK_OP_RW)
  let expected = b"cbf43926\n"
  for i = 0; i < expected.length(); i = i + 1 {
    assert_eq(mem[rx_addr + 44 + i], expected[i])
  }
  ignore(host.recv(mem, rx_addr, 256)) // shutdown packet

  // 2. Port 1002 (moon-info)
  write_vsock_hdr(
    mem,
    hdr_addr,
    40002,
    @aot.VSOCK_PORT_INFO,
    0,
    @aot.VSOCK_OP_REQUEST,
    0,
  )
  assert_eq(host.send(mem, irq_addr, hdr_addr, 0, 0), 0)
  ignore(host.recv(mem, rx_addr, 512)) // RESPONSE
  let n_info = host.recv(mem, rx_addr, 512)
  assert_true(n_info > 44)
  ignore(host.recv(mem, rx_addr, 512)) // SHUTDOWN

  // 3. Port 2000 (custom service)
  write_vsock_hdr(mem, hdr_addr, 40003, 2000, 0, @aot.VSOCK_OP_REQUEST, 0)
  assert_eq(host.send(mem, irq_addr, hdr_addr, 0, 0), 0)
  ignore(host.recv(mem, rx_addr, 256))
  let ping = b"HI"
  mem[data_addr] = ping[0]
  mem[data_addr + 1] = ping[1]
  write_vsock_hdr(mem, hdr_addr, 40003, 2000, 2, @aot.VSOCK_OP_RW, 0)
  assert_eq(host.send(mem, irq_addr, hdr_addr, data_addr, 2), 0)
  ignore(host.recv(mem, rx_addr, 256))
  write_vsock_hdr(
    mem,
    hdr_addr,
    40003,
    2000,
    0,
    @aot.VSOCK_OP_SHUTDOWN,
    @aot.VSOCK_SHUTDOWN_SEND,
  )
  assert_eq(host.send(mem, irq_addr, hdr_addr, 0, 0), 0)
  let n_custom = host.recv(mem, rx_addr, 256)
  assert_eq(n_custom, 44 + 7)
  let pong = b"PONG:HI"
  for i = 0; i < pong.length(); i = i + 1 {
    assert_eq(mem[rx_addr + 44 + i], pong[i])
  }
  ignore(host.recv(mem, rx_addr, 256))

  // 4. Unknown port -> RST
  write_vsock_hdr(mem, hdr_addr, 40004, 9999, 0, @aot.VSOCK_OP_REQUEST, 0)
  assert_eq(host.send(mem, irq_addr, hdr_addr, 0, 0), 0)
  assert_eq(host.recv(mem, rx_addr, 256), 44)
  assert_eq(read_le_u16(mem, rx_addr + 30), @aot.VSOCK_OP_RST)
}

///|
test "WasiBootState serves argv, initrd open/stat/read/close, and random_get" {
  let mem = FixedArray::make(4096, b'\x00')
  let wasi = @aot.WasiBootState::new(b"INITRD_PAYLOAD")
  assert_eq(wasi.args_sizes_get(mem, 0, 4), @aot.WASI_ESUCCESS)
  assert_eq(read_le_i32(mem, 0), 2)
  assert_eq(wasi.args_get(mem, 16, 32), @aot.WASI_ESUCCESS)
  assert_eq(mem[32], b'v')

  assert_eq(wasi.fd_prestat_get(mem, 3, 128), @aot.WASI_ESUCCESS)
  assert_eq(wasi.fd_prestat_get(mem, 9, 128), @aot.WASI_EBADF)

  let name = b"initrd"
  for i = 0; i < name.length(); i = i + 1 {
    mem[200 + i] = name[i]
  }
  assert_eq(wasi.path_open_initrd(mem, 3, 200, 6, 220), @aot.WASI_ESUCCESS)
  assert_eq(read_le_i32(mem, 220), 4)
  assert_eq(wasi.fd_filestat_get(mem, 4, 256), @aot.WASI_ESUCCESS)
  assert_eq(read_le_i32(mem, 256 + 32), 14)

  // iov: ptr=512, len=6
  mem[400] = b'\x00'
  mem[401] = b'\x02' // 512
  mem[404] = b'\x06'
  assert_eq(wasi.fd_read_initrd(mem, 4, 400, 1, 420), @aot.WASI_ESUCCESS)
  assert_eq(read_le_i32(mem, 420), 6)
  assert_eq(mem[512], b'I')
  assert_eq(mem[517], b'D')
  assert_eq(wasi.fd_close(4), @aot.WASI_ESUCCESS)
  assert_eq(wasi.random_get(mem, 600, 16), @aot.WASI_ESUCCESS)
}
