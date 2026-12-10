///|
test "offload crc32 and rle roundtrip via shm frame" {
  let reg = @offload.OffloadRegistry::new()
  let crc_req = @shm.ShmFrame::new(@offload.OP_CRC32, 0, 1U, b"123456789")
  let crc_res = reg.dispatch_frame(crc_req)
  assert_eq(crc_res.flags, @offload.FLAG_OK)
  // Standard CRC32("123456789") == 0xCBF43926
  assert_eq(@shm.read_u32_le(crc_res.payload, 0), 0xcbf43926U)
  let raw = b"AAAAAAABBBBCCCCCC"
  let comp_res = reg.dispatch_frame(
    @shm.ShmFrame::new(@offload.OP_RLE_COMPRESS, 0, 2U, raw),
  )
  assert_true(comp_res.payload.length() < raw.length())
  let decomp_res = reg.dispatch_frame(
    @shm.ShmFrame::new(@offload.OP_RLE_DECOMPRESS, 0, 3U, comp_res.payload),
  )
  assert_eq(decomp_res.payload, raw)
}

///|
test "offload streaming crc32 matches one-shot across chunk boundaries" {
  let mut st = @offload.crc32_init()
  st = @offload.crc32_update(st, b"1234")
  st = @offload.crc32_update(st, b"56789")
  assert_eq(@offload.crc32_finish(st), 0xcbf43926U)
  // Larger 4096-byte buffer split into uneven chunks
  let full = FixedArray::make(4096, b'\x00')
  for i = 0; i < 4096; i = i + 1 {
    full[i] = ((i * 31 + 7) & 0xff).to_byte()
  }
  let full_bytes = Bytes::from_array(full)
  let expected = @offload.crc32(full_bytes)
  let c1 = FixedArray::make(13, b'\x00')
  let c2 = FixedArray::make(1021, b'\x00')
  let c3 = FixedArray::make(4096 - 1034, b'\x00')
  for i = 0; i < 13; i = i + 1 {
    c1[i] = full[i]
  }
  for i = 0; i < 1021; i = i + 1 {
    c2[i] = full[13 + i]
  }
  for i = 0; i < c3.length(); i = i + 1 {
    c3[i] = full[1034 + i]
  }
  let mut st2 = @offload.crc32_init()
  st2 = @offload.crc32_update(st2, Bytes::from_array(c1))
  st2 = @offload.crc32_update(st2, Bytes::from_array(c2))
  st2 = @offload.crc32_update(st2, Bytes::from_array(c3))
  assert_eq(@offload.crc32_finish(st2), expected)
}

///|
test "offload host program execution" {
  let reg = @offload.OffloadRegistry::new()
  reg.register_program("/usr/local/bin/upper", fn(_args, stdin) {
    let out = FixedArray::make(stdin.length(), b'\x00')
    for i = 0; i < stdin.length(); i = i + 1 {
      let c = stdin[i].to_int()
      if c >= 97 && c <= 122 {
        out[i] = (c - 32).to_byte()
      } else {
        out[i] = stdin[i]
      }
    }
    @offload.ProgramResult::ok(Bytes::from_array(out))
  })
  let req = @shm.ShmFrame::new(
    @offload.OP_HOST_PROGRAM,
    0,
    99U,
    b"/usr/local/bin/upper\x00hello",
  )
  let res = reg.dispatch_frame(req)
  assert_eq(res.flags, @offload.FLAG_OK)
  assert_eq(res.payload, b"HELLO")
}
