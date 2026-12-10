///|
/// Wasm target fast CRC32: Pure MoonBit 256-entry lookup table with 4-byte unrolling.

///|
let wasm_crc_table : FixedArray[UInt32] = {
  let tbl = FixedArray::make(256, 0U)
  for i = 0; i < 256; i = i + 1 {
    let mut c = i.reinterpret_as_uint()
    for _j = 0; _j < 8; _j = _j + 1 {
      c = if (c & 1U) != 0U { 0xedb88320U ^ (c >> 1) } else { c >> 1 }
    }
    tbl[i] = c
  }
  tbl
}

///|
pub fn crc32_update(state : UInt32, data : Bytes) -> UInt32 {
  let mut crc = state
  let len = data.length()
  let mut i = 0
  while i + 4 <= len {
    crc = wasm_crc_table[((crc ^ data[i].to_uint()) & 0xffU).reinterpret_as_int()] ^
      (crc >> 8)
    crc = wasm_crc_table[((crc ^ data[i + 1].to_uint()) & 0xffU).reinterpret_as_int()] ^
      (crc >> 8)
    crc = wasm_crc_table[((crc ^ data[i + 2].to_uint()) & 0xffU).reinterpret_as_int()] ^
      (crc >> 8)
    crc = wasm_crc_table[((crc ^ data[i + 3].to_uint()) & 0xffU).reinterpret_as_int()] ^
      (crc >> 8)
    i = i + 4
  }
  while i < len {
    crc = wasm_crc_table[((crc ^ data[i].to_uint()) & 0xffU).reinterpret_as_int()] ^
      (crc >> 8)
    i = i + 1
  }
  crc
}
