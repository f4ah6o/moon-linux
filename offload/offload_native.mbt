///|
/// Native target fast CRC32: zero-copy pointer pass into C Slicing-by-4 / ARM64 hardware CRC32.

///|
#borrow(data)
extern "c" fn c_crc32_update(state : UInt32, data : Bytes) -> UInt32 = "moon_linux_crc32_update_native"

///|
pub fn crc32_update(state : UInt32, data : Bytes) -> UInt32 {
  c_crc32_update(state, data)
}
