///|
test "native guarded linear memory mmap and zero-copy crc32" {
  match @engine.GuardedLinearMemory::alloc(65536) {
    Some(mem) => {
      let wrote = mem.write(16, b"123456789")
      assert_eq(wrote, 9)
      let got = mem.read(16, 9)
      assert_eq(got, b"123456789")
      // Zero-copy in-place CRC32("123456789") == 0xCBF43926
      assert_eq(mem.crc32_inplace(16, 9), 0xcbf43926U)
      assert_eq(mem.write(65536, b"x"), -1)
      assert_eq(mem.read(65536, 1), b"")
      mem.free()
      assert_eq(mem.read(16, 9), b"")
      mem.free()
    }
    None => fail("mmap guarded linear memory allocation failed")
  }
}
