///|
/// Shared memory (`kwshm`) protocol and ring buffer for paravirtualized host-guest communication.
///
/// Frame layout (Little Endian, 16-byte header):
/// - [0..4): magic (`0x4D, 0x57, 0x53, 0x48` = "MWSH")
/// - [4..6): op (UInt16)
/// - [6..8): flags (UInt16)
/// - [8..12): req_id (UInt)
/// - [12..16): payload_len (UInt)
/// - [16..16+payload_len): payload bytes

///|
#derive(Debug, Eq)
pub suberror ShmError {
  InvalidMagic
  BufferTooSmall
  PayloadTooLarge(Int32)
  CorruptedFrame(String)
}

///|
pub const FRAME_HEADER_SIZE : Int32 = 16

///|
pub const MAGIC_0 : Byte = b'M'

///|
pub const MAGIC_1 : Byte = b'W'

///|
pub const MAGIC_2 : Byte = b'S'

///|
pub const MAGIC_3 : Byte = b'H'

///|
#derive(Debug, Eq)
pub struct ShmFrame {
  op : Int32
  flags : Int32
  req_id : UInt32
  payload : Bytes
}

///|
pub fn ShmFrame::new(
  op : Int32,
  flags : Int32,
  req_id : UInt32,
  payload : Bytes,
) -> ShmFrame {
  { op, flags, req_id, payload, }
}

///|
pub fn write_u16_le(
  buf : FixedArray[Byte],
  offset : Int32,
  val : Int32,
) -> Unit {
  buf[offset] = (val & 0xff).to_byte()
  buf[offset + 1] = ((val >> 8) & 0xff).to_byte()
}

///|
pub fn read_u16_le(bytes : Bytes, offset : Int32) -> Int32 {
  bytes[offset].to_int() | (bytes[offset + 1].to_int() << 8)
}

///|
pub fn write_u32_le(
  buf : FixedArray[Byte],
  offset : Int32,
  val : UInt32,
) -> Unit {
  buf[offset] = (val & 0xffU).to_byte()
  buf[offset + 1] = ((val >> 8) & 0xffU).to_byte()
  buf[offset + 2] = ((val >> 16) & 0xffU).to_byte()
  buf[offset + 3] = ((val >> 24) & 0xffU).to_byte()
}

///|
pub fn read_u32_le(bytes : Bytes, offset : Int32) -> UInt32 {
  bytes[offset].to_uint() |
  (bytes[offset + 1].to_uint() << 8) |
  (bytes[offset + 2].to_uint() << 16) |
  (bytes[offset + 3].to_uint() << 24)
}

///|
pub fn ShmFrame::encode(self : ShmFrame) -> Bytes {
  let total = FRAME_HEADER_SIZE + self.payload.length()
  let buf = FixedArray::make(total, b'\x00')
  buf[0] = MAGIC_0
  buf[1] = MAGIC_1
  buf[2] = MAGIC_2
  buf[3] = MAGIC_3
  write_u16_le(buf, 4, self.op)
  write_u16_le(buf, 6, self.flags)
  write_u32_le(buf, 8, self.req_id)
  write_u32_le(buf, 12, self.payload.length().reinterpret_as_uint())
  for i = 0; i < self.payload.length(); i = i + 1 {
    buf[FRAME_HEADER_SIZE + i] = self.payload[i]
  }
  Bytes::from_array(buf)
}

///|
pub fn ShmFrame::decode(bytes : Bytes) -> ShmFrame raise ShmError {
  if bytes.length() < FRAME_HEADER_SIZE {
    raise ShmError::BufferTooSmall
  }
  if bytes[0] != MAGIC_0 ||
    bytes[1] != MAGIC_1 ||
    bytes[2] != MAGIC_2 ||
    bytes[3] != MAGIC_3 {
    raise ShmError::InvalidMagic
  }
  let op = read_u16_le(bytes, 4)
  let flags = read_u16_le(bytes, 6)
  let req_id = read_u32_le(bytes, 8)
  let len = read_u32_le(bytes, 12).reinterpret_as_int()
  if len < 0 || FRAME_HEADER_SIZE + len > bytes.length() {
    raise ShmError::CorruptedFrame("payload length out of bounds")
  }
  let payload_buf = FixedArray::make(len, b'\x00')
  for i = 0; i < len; i = i + 1 {
    payload_buf[i] = bytes[FRAME_HEADER_SIZE + i]
  }
  { op, flags, req_id, payload: Bytes::from_array(payload_buf), }
}

///|
/// Linear shared memory region backing host-guest zero-copy transfers.
pub struct ShmRegion {
  data : FixedArray[Byte]
}

///|
pub fn ShmRegion::new(size : Int32) -> ShmRegion {
  { data: FixedArray::make(size, b'\x00'), }
}

///|
pub fn ShmRegion::size(self : ShmRegion) -> Int32 {
  self.data.length()
}

///|
pub fn ShmRegion::write_at(
  self : ShmRegion,
  offset : Int32,
  bytes : Bytes,
) -> Unit raise ShmError {
  if offset < 0 || offset + bytes.length() > self.data.length() {
    raise ShmError::PayloadTooLarge(bytes.length())
  }
  for i = 0; i < bytes.length(); i = i + 1 {
    self.data[offset + i] = bytes[i]
  }
}

///|
pub fn ShmRegion::read_at(
  self : ShmRegion,
  offset : Int32,
  len : Int32,
) -> Bytes raise ShmError {
  if offset < 0 || len < 0 || offset + len > self.data.length() {
    raise ShmError::BufferTooSmall
  }
  let buf = FixedArray::make(len, b'\x00')
  for i = 0; i < len; i = i + 1 {
    buf[i] = self.data[offset + i]
  }
  Bytes::from_array(buf)
}

///|
pub fn ShmRegion::snapshot(self : ShmRegion) -> Bytes {
  Bytes::from_array(self.data)
}

///|
pub fn ShmRegion::restore(
  self : ShmRegion,
  snap : Bytes,
) -> Unit raise ShmError {
  if snap.length() != self.data.length() {
    raise ShmError::CorruptedFrame("snapshot size mismatch")
  }
  for i = 0; i < snap.length(); i = i + 1 {
    self.data[i] = snap[i]
  }
}
