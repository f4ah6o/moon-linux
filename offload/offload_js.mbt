///|
/// JS target fast CRC32: cached 4x256 Slicing-by-4 Uint32Array lookup tables for V8/JSC JIT.

///|
extern "js" fn js_crc32_update(state : UInt32, data : Bytes) -> UInt32 =
  #| (state, data) => {
  #|   let tables = globalThis.__mbtCrc32Tables;
  #|   if (!tables) {
  #|     const t0 = new Uint32Array(256);
  #|     const t1 = new Uint32Array(256);
  #|     const t2 = new Uint32Array(256);
  #|     const t3 = new Uint32Array(256);
  #|     for (let i = 0; i < 256; i++) {
  #|       let c = i;
  #|       for (let j = 0; j < 8; j++) c = (c & 1) ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
  #|       t0[i] = c >>> 0;
  #|     }
  #|     for (let i = 0; i < 256; i++) {
  #|       let c = t0[i];
  #|       c = t0[c & 0xff] ^ (c >>> 8); t1[i] = c >>> 0;
  #|       c = t0[c & 0xff] ^ (c >>> 8); t2[i] = c >>> 0;
  #|       c = t0[c & 0xff] ^ (c >>> 8); t3[i] = c >>> 0;
  #|     }
  #|     tables = [t0, t1, t2, t3];
  #|     globalThis.__mbtCrc32Tables = tables;
  #|   }
  #|   const t0 = tables[0], t1 = tables[1], t2 = tables[2], t3 = tables[3];
  #|   let crc = state >>> 0;
  #|   let i = 0;
  #|   const len = data.length;
  #|   const end4 = len - 3;
  #|   while (i < end4) {
  #|     crc ^= (data[i] | (data[i + 1] << 8) | (data[i + 2] << 16) | (data[i + 3] << 24));
  #|     crc = (t3[crc & 0xff] ^ t2[(crc >>> 8) & 0xff] ^ t1[(crc >>> 16) & 0xff] ^ t0[(crc >>> 24) & 0xff]) >>> 0;
  #|     i += 4;
  #|   }
  #|   while (i < len) {
  #|     crc = (t0[(crc ^ data[i++]) & 0xff] ^ (crc >>> 8)) >>> 0;
  #|   }
  #|   return crc >>> 0;
  #| }

///|
pub fn crc32_update(state : UInt32, data : Bytes) -> UInt32 {
  js_crc32_update(state, data)
}
