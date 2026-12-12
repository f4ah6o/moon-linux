///|
test "KwBlkRegistry multi-disk wda/wdb write-through persistence and flush" {
  let reg = @fs.KwBlkRegistry::new()
  // Simulated persistent backing store for /dev/wdb (kwdata)
  let backing = FixedArray::make(2048, b'\x00')
  let flush_calls : Ref[Int32] = Ref(0)
  let hooks : @fs.KwBlkPersistHooks = {
    on_write: fn(disk_off, data, src_off, len) {
      let base = disk_off.to_int()
      for i = 0; i < len; i = i + 1 {
        backing[base + i] = data[src_off + i]
      }
      len
    },
    on_zero: fn(disk_off, len) {
      let base = disk_off.to_int()
      for i = 0; i < len; i = i + 1 {
        backing[base + i] = b'\x00'
      }
      0
    },
    on_flush: fn() {
      flush_calls.val = flush_calls.val + 1
      0
    },
  }
  let root_img = Bytes::from_array(FixedArray::make(1024, b'\xAA'))
  let data_img = Bytes::from_array(FixedArray::make(2048, b'\x00'))
  let wda = reg.attach("kwroot", root_img, read_only=true)
  let wdb = reg.attach("kwdata", data_img, hooks~)
  assert_eq(wda, 0)
  assert_eq(wdb, 1)
  assert_eq(reg.count(), 2)
  assert_eq(
    reg.info(0),
    Some({ size_bytes: 1024L, flags: 1, block_size: 512, }),
  )
  assert_eq(
    reg.info(1),
    Some({ size_bytes: 2048L, flags: 0, block_size: 512, }),
  )
  assert_eq(reg.info(2), None)

  // Scatter-gather write to /dev/wdb sector 1 (offset 512)
  let mem = FixedArray::make(1024, b'\x00')
  mem[0] = b'M'
  mem[1] = b'O'
  mem[2] = b'O'
  mem[3] = b'N'
  mem[100] = b'!'
  let rc = reg.submit(
    wdb,
    @fs.KWBLK_OP_WRITE,
    1L,
    5,
    [{ addr: 0, len: 4, }, { addr: 100, len: 1, }],
    mem,
  )
  assert_eq(rc, 0)
  assert_eq(reg.submit(wdb, @fs.KWBLK_OP_FLUSH, 0L, 0, [], mem), 0)
  assert_eq(flush_calls.val, 1)
  // Verify write-through reached backing store
  assert_eq(backing[512], b'M')
  assert_eq(backing[515], b'N')
  assert_eq(backing[516], b'!')

  // Read-only wda rejects writes with -EIO
  assert_eq(
    reg.submit(wda, @fs.KWBLK_OP_WRITE, 0L, 4, [{ addr: 0, len: 4, }], mem),
    @fs.KWBLK_ERR_EIO,
  )

  // Re-attach from persisted backing (simulating VM reboot) and read back
  let reg2 = @fs.KwBlkRegistry::new()
  let wdb2 = reg2.attach("kwdata", Bytes::from_array(backing))
  let read_buf = FixedArray::make(16, b'\x00')
  assert_eq(
    reg2.submit(
      wdb2,
      @fs.KWBLK_OP_READ,
      1L,
      5,
      [{ addr: 0, len: 5, }],
      read_buf,
    ),
    0,
  )
  assert_eq(read_buf[0], b'M')
  assert_eq(read_buf[1], b'O')
  assert_eq(read_buf[2], b'O')
  assert_eq(read_buf[3], b'N')
  assert_eq(read_buf[4], b'!')

  // WRITE_ZEROES clears both memory and backing store
  assert_eq(reg.submit(wdb, @fs.KWBLK_OP_WRITE_ZEROES, 1L, 5, [], mem), 0)
  assert_eq(backing[512], b'\x00')
  assert_eq(backing[516], b'\x00')
}

///|
test "KwBlkRegistry error handling for invalid device, bounds, and op" {
  let reg = @fs.KwBlkRegistry::new()
  assert_eq(reg.attach("too-small", b"abc"), -1)
  let idx = reg.attach(
    "disk",
    Bytes::from_array(FixedArray::make(512, b'\x00')),
  )
  let mem = FixedArray::make(64, b'\x00')
  assert_eq(
    reg.submit(9, @fs.KWBLK_OP_READ, 0L, 4, [{ addr: 0, len: 4, }], mem),
    @fs.KWBLK_ERR_ENODEV,
  )
  assert_eq(
    reg.submit(idx, @fs.KWBLK_OP_READ, 2L, 4, [{ addr: 0, len: 4, }], mem),
    @fs.KWBLK_ERR_EIO,
  )
  assert_eq(reg.submit(idx, 99, 0L, 0, [], mem), @fs.KWBLK_ERR_EOPNOTSUPP)
}
