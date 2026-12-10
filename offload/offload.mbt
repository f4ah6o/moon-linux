///|
/// Paravirtualized offload engine (Approach 1):
/// Accelerates CPU-heavy guest tasks (CRC32, hashing, compression, and custom host programs)
/// by routing requests over `kwshm` shared memory to the host runtime.

///|
pub const OP_CRC32 : Int32 = 0x0001

///|
pub const OP_FNV1A_64 : Int32 = 0x0002

///|
pub const OP_RLE_COMPRESS : Int32 = 0x0003

///|
pub const OP_RLE_DECOMPRESS : Int32 = 0x0004

///|
pub const OP_HOST_PROGRAM : Int32 = 0x0100

///|
pub const FLAG_OK : Int32 = 0x0000

///|
pub const FLAG_ERR : Int32 = 0x0001

///|
#derive(Debug, Eq)
pub struct ProgramResult {
  exit_code : Int32
  stdout : Bytes
  stderr : Bytes
}

///|
pub fn ProgramResult::ok(stdout : Bytes) -> ProgramResult {
  { exit_code: 0, stdout, stderr: b"", }
}

///|
pub fn ProgramResult::err(exit_code : Int32, stderr : Bytes) -> ProgramResult {
  { exit_code, stdout: b"", stderr, }
}

///|
/// Host-side program mounted into the guest (equivalent to `linux.Program` in go-linux).
pub type HostProgram = (Array[String], Bytes) -> ProgramResult

///|
pub struct OffloadRegistry {
  programs : Map[String, HostProgram]
}

///|
pub fn OffloadRegistry::new() -> OffloadRegistry {
  { programs: Map([]), }
}

///|
pub fn OffloadRegistry::register_program(
  self : OffloadRegistry,
  guest_path : String,
  handler : HostProgram,
) -> Unit {
  self.programs[guest_path] = handler
}

///|
pub fn OffloadRegistry::has_program(
  self : OffloadRegistry,
  guest_path : String,
) -> Bool {
  self.programs.contains(guest_path)
}

///|
pub fn OffloadRegistry::exec_program(
  self : OffloadRegistry,
  guest_path : String,
  args : Array[String],
  stdin : Bytes,
) -> ProgramResult? {
  match self.programs.get(guest_path) {
    Some(handler) => Some(handler(args, stdin))
    None => None
  }
}

///|
/// Initial state for streaming IEEE 802.3 CRC32.
pub fn crc32_init() -> UInt32 {
  0xffffffffU
}

///|
/// Finalizes a streaming IEEE 802.3 CRC32 state.
pub fn crc32_finish(state : UInt32) -> UInt32 {
  state ^ 0xffffffffU
}

///|
/// IEEE 802.3 CRC32 computed on the host using target-optimized kernels:
/// - `native`: C Slicing-by-4 / ARM64 hardware `__crc32d` (zero-copy `#borrow`)
/// - `js`: cached 4x256 Slicing-by-4 `Uint32Array` lookup tables
/// - `wasm`: 256-entry lookup table with 4-byte unrolling
pub fn crc32(data : Bytes) -> UInt32 {
  crc32_finish(crc32_update(crc32_init(), data))
}

///|
/// FNV-1a 64-bit fast hash computed on the host.
pub fn fnv1a_64(data : Bytes) -> UInt64 {
  let mut hash : UInt64 = 0xcbf29ce484222325UL
  let prime : UInt64 = 0x100000001b3UL
  for i = 0; i < data.length(); i = i + 1 {
    hash = hash ^ data[i].to_uint64()
    hash = hash * prime
  }
  hash
}

///|
/// Simple run-length encoding for paravirtualized stream compression offload.
pub fn rle_compress(data : Bytes) -> Bytes {
  if data.length() == 0 {
    return b""
  }
  let out : Array[Byte] = []
  let mut i = 0
  while i < data.length() {
    let b = data[i]
    let mut run = 1
    while i + run < data.length() && data[i + run] == b && run < 255 {
      run = run + 1
    }
    out.push(run.to_byte())
    out.push(b)
    i = i + run
  }
  Bytes::from_array(out)
}

///|
pub fn rle_decompress(data : Bytes) -> Bytes? {
  if data.length() % 2 != 0 {
    return None
  }
  let out : Array[Byte] = []
  let mut i = 0
  while i < data.length() {
    let count = data[i].to_int()
    let b = data[i + 1]
    for _j = 0; _j < count; _j = _j + 1 {
      out.push(b)
    }
    i = i + 2
  }
  Some(Bytes::from_array(out))
}

///|
fn u64_to_bytes_le(val : UInt64) -> Bytes {
  let buf = FixedArray::make(8, b'\x00')
  for i = 0; i < 8; i = i + 1 {
    buf[i] = ((val >> (i * 8)) & 0xffUL).to_byte()
  }
  Bytes::from_array(buf)
}

///|
/// Dispatches an incoming `kwshm` offload request frame and returns the response frame.
pub fn OffloadRegistry::dispatch_frame(
  self : OffloadRegistry,
  req : @shm.ShmFrame,
) -> @shm.ShmFrame {
  if req.op == OP_CRC32 {
    let sum = crc32(req.payload)
    let buf = FixedArray::make(4, b'\x00')
    @shm.write_u32_le(buf, 0, sum)
    @shm.ShmFrame::new(OP_CRC32, FLAG_OK, req.req_id, Bytes::from_array(buf))
  } else if req.op == OP_FNV1A_64 {
    let h = fnv1a_64(req.payload)
    @shm.ShmFrame::new(OP_FNV1A_64, FLAG_OK, req.req_id, u64_to_bytes_le(h))
  } else if req.op == OP_RLE_COMPRESS {
    @shm.ShmFrame::new(
      OP_RLE_COMPRESS,
      FLAG_OK,
      req.req_id,
      rle_compress(req.payload),
    )
  } else if req.op == OP_RLE_DECOMPRESS {
    match rle_decompress(req.payload) {
      Some(decompressed) =>
        @shm.ShmFrame::new(OP_RLE_DECOMPRESS, FLAG_OK, req.req_id, decompressed)
      None =>
        @shm.ShmFrame::new(
          OP_RLE_DECOMPRESS,
          FLAG_ERR,
          req.req_id,
          b"invalid RLE stream",
        )
    }
  } else if req.op == OP_HOST_PROGRAM {
    // Payload format: `<path>\0<stdin>`
    let mut split_idx = -1
    for i = 0; i < req.payload.length(); i = i + 1 {
      if req.payload[i] == b'\x00' {
        split_idx = i
        break
      }
    }
    if split_idx < 0 {
      return @shm.ShmFrame::new(
        OP_HOST_PROGRAM,
        FLAG_ERR,
        req.req_id,
        b"missing path separator",
      )
    }
    let path_buf = StringBuilder()
    for i = 0; i < split_idx; i = i + 1 {
      path_buf.write_char(req.payload[i].to_int().unsafe_to_char())
    }
    let path = path_buf.to_string()
    let stdin_len = req.payload.length() - split_idx - 1
    let stdin_arr = FixedArray::make(stdin_len, b'\x00')
    for i = 0; i < stdin_len; i = i + 1 {
      stdin_arr[i] = req.payload[split_idx + 1 + i]
    }
    match self.exec_program(path, [], Bytes::from_array(stdin_arr)) {
      Some(res) => {
        let flag = if res.exit_code == 0 { FLAG_OK } else { FLAG_ERR }
        let out = if res.exit_code == 0 { res.stdout } else { res.stderr }
        @shm.ShmFrame::new(OP_HOST_PROGRAM, flag, req.req_id, out)
      }
      None =>
        @shm.ShmFrame::new(
          OP_HOST_PROGRAM,
          FLAG_ERR,
          req.req_id,
          b"program not found",
        )
    }
  } else {
    @shm.ShmFrame::new(req.op, FLAG_ERR, req.req_id, b"unsupported offload op")
  }
}
