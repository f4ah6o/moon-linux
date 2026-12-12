///|
/// Pure MoonBit AF_VSOCK Host Bridge for `unkernel` (`kwvsock`, IRQ bit 6).
///
/// Built-in host services (CID 2):
///   - Port 1000: `moon-echo` (bidirectional stream echo)
///   - Port 1001: `moon-crc32` (streaming IEEE CRC32 offload via `@offload`)
///   - Port 1002: `moon-info` (Pure MoonBit AOT runtime metadata)
///   - Port 1003: `moon-rle` (RLE compression offload via `@offload`)
///
/// Additional custom services can be registered on arbitrary ports via
/// `VsockHost::register_service`.

///|
pub const VSOCK_HOST_CID : Int64 = 2L

///|
pub const VSOCK_GUEST_CID : Int64 = 3L

///|
pub const VSOCK_TYPE_STREAM : Int32 = 1

///|
pub const VSOCK_OP_REQUEST : Int32 = 1

///|
pub const VSOCK_OP_RESPONSE : Int32 = 2

///|
pub const VSOCK_OP_RST : Int32 = 3

///|
pub const VSOCK_OP_SHUTDOWN : Int32 = 4

///|
pub const VSOCK_OP_RW : Int32 = 5

///|
pub const VSOCK_OP_CREDIT_UPDATE : Int32 = 6

///|
pub const VSOCK_OP_CREDIT_REQUEST : Int32 = 7

///|
pub const VSOCK_SHUTDOWN_RCV : Int32 = 1

///|
pub const VSOCK_SHUTDOWN_SEND : Int32 = 2

///|
pub const VSOCK_BUF_ALLOC : Int32 = 262144

///|
pub const VSOCK_IRQ_BIT : Int32 = 64

///|
pub const VSOCK_PORT_ECHO : Int32 = 1000

///|
pub const VSOCK_PORT_CRC32 : Int32 = 1001

///|
pub const VSOCK_PORT_INFO : Int32 = 1002

///|
pub const VSOCK_PORT_RLE : Int32 = 1003

///|
priv struct VsockConn {
  guest_port : Int32
  host_port : Int32
  mut fwd_cnt : Int32
  mut crc_state : UInt32
  buf : Array[Byte]
  mut closed : Bool
}

///|
pub struct VsockHost {
  priv rx_queue : Array[Bytes]
  priv mut rx_head : Int32
  priv conns : Array[VsockConn]
  priv custom_services : Map[Int32, (Bytes) -> Bytes]
  priv runtime_label : String
}

///|
pub fn VsockHost::new(
  runtime_label~ : String = "moon-linux Pure MoonBit AOT (wasm2moon)",
) -> VsockHost {
  {
    rx_queue: [],
    rx_head: 0,
    conns: [],
    custom_services: Map([]),
    runtime_label,
  }
}

///|
pub fn VsockHost::register_service(
  self : VsockHost,
  port : Int32,
  handler : (Bytes) -> Bytes,
) -> Unit {
  self.custom_services[port] = handler
}

///|
fn put_u16_le(buf : FixedArray[Byte], off : Int32, v : Int32) -> Unit {
  buf[off] = (v & 0xFF).to_byte()
  buf[off + 1] = ((v >> 8) & 0xFF).to_byte()
}

///|
fn put_u32_le(buf : FixedArray[Byte], off : Int32, v : Int32) -> Unit {
  buf[off] = (v & 0xFF).to_byte()
  buf[off + 1] = ((v >> 8) & 0xFF).to_byte()
  buf[off + 2] = ((v >> 16) & 0xFF).to_byte()
  buf[off + 3] = ((v >> 24) & 0xFF).to_byte()
}

///|
fn put_u64_le(buf : FixedArray[Byte], off : Int32, v : Int64) -> Unit {
  put_u32_le(buf, off, v.to_int())
  put_u32_le(buf, off + 4, (v >> 32).to_int())
}

///|
fn read_u16_le(mem : FixedArray[Byte], off : Int32) -> Int32 {
  mem[off].to_int() | (mem[off + 1].to_int() << 8)
}

///|
fn read_i32_le(mem : FixedArray[Byte], off : Int32) -> Int32 {
  mem[off].to_int() |
  (mem[off + 1].to_int() << 8) |
  (mem[off + 2].to_int() << 16) |
  (mem[off + 3].to_int() << 24)
}

///|
fn write_i32_le(mem : FixedArray[Byte], off : Int32, v : Int32) -> Unit {
  mem[off] = (v & 0xFF).to_byte()
  mem[off + 1] = ((v >> 8) & 0xFF).to_byte()
  mem[off + 2] = ((v >> 16) & 0xFF).to_byte()
  mem[off + 3] = ((v >> 24) & 0xFF).to_byte()
}

///|
fn hex_u32(v : UInt32) -> String {
  let digits = "0123456789abcdef"
  let sb = StringBuilder(capacity=8)
  for shift = 28; shift >= 0; shift = shift - 4 {
    let nib = ((v >> shift) & 0xFU).reinterpret_as_int()
    sb.write_char(digits[nib].to_int().unsafe_to_char())
  }
  sb.to_string()
}

///|
fn VsockHost::enqueue_pkt(
  self : VsockHost,
  guest_mem : FixedArray[Byte],
  irq_addr : Int32,
  dst_port : Int32,
  src_port : Int32,
  op : Int32,
  flags : Int32,
  fwd_cnt : Int32,
  payload : Bytes,
) -> Unit {
  let plen = payload.length()
  let pkt = FixedArray::make(44 + plen, b'\x00')
  put_u64_le(pkt, 0, VSOCK_HOST_CID)
  put_u64_le(pkt, 8, VSOCK_GUEST_CID)
  put_u32_le(pkt, 16, src_port)
  put_u32_le(pkt, 20, dst_port)
  put_u32_le(pkt, 24, plen)
  put_u16_le(pkt, 28, VSOCK_TYPE_STREAM)
  put_u16_le(pkt, 30, op)
  put_u32_le(pkt, 32, flags)
  put_u32_le(pkt, 36, VSOCK_BUF_ALLOC)
  put_u32_le(pkt, 40, fwd_cnt)
  for i = 0; i < plen; i = i + 1 {
    pkt[44 + i] = payload[i]
  }
  self.rx_queue.push(Bytes::from_array(pkt))
  if irq_addr > 0 && irq_addr + 4 <= guest_mem.length() {
    let cur = read_i32_le(guest_mem, irq_addr)
    write_i32_le(guest_mem, irq_addr, cur | VSOCK_IRQ_BIT)
  }
}

///|
fn VsockHost::find_conn(
  self : VsockHost,
  guest_port : Int32,
  host_port : Int32,
) -> VsockConn? {
  for c in self.conns {
    if !c.closed && c.guest_port == guest_port && c.host_port == host_port {
      return Some(c)
    }
  }
  None
}

///|
pub fn VsockHost::has_rx(self : VsockHost) -> Bool {
  self.rx_head < self.rx_queue.length()
}

///|
pub fn VsockHost::rx_len(self : VsockHost) -> Int32 {
  if self.rx_head < self.rx_queue.length() {
    self.rx_queue[self.rx_head].length()
  } else {
    0
  }
}

///|
pub fn VsockHost::recv(
  self : VsockHost,
  guest_mem : FixedArray[Byte],
  buf_ptr : Int32,
  max_len : Int32,
) -> Int32 {
  if self.rx_head >= self.rx_queue.length() {
    return 0
  }
  let pkt = self.rx_queue[self.rx_head]
  self.rx_head += 1
  if self.rx_head >= self.rx_queue.length() {
    self.rx_queue.clear()
    self.rx_head = 0
  }
  let n = if pkt.length() < max_len { pkt.length() } else { max_len }
  if buf_ptr >= 0 && n > 0 && buf_ptr + n <= guest_mem.length() {
    for i = 0; i < n; i = i + 1 {
      guest_mem[buf_ptr + i] = pkt[i]
    }
  }
  n
}

///|
fn VsockHost::is_supported_port(self : VsockHost, port : Int32) -> Bool {
  port == VSOCK_PORT_ECHO ||
  port == VSOCK_PORT_CRC32 ||
  port == VSOCK_PORT_INFO ||
  port == VSOCK_PORT_RLE ||
  self.custom_services.contains(port)
}

///|
pub fn VsockHost::send(
  self : VsockHost,
  guest_mem : FixedArray[Byte],
  irq_addr : Int32,
  hdr_ptr : Int32,
  data_ptr : Int32,
  data_len : Int32,
) -> Int32 {
  if hdr_ptr < 0 || hdr_ptr + 44 > guest_mem.length() {
    return -1
  }
  let src_port = read_i32_le(guest_mem, hdr_ptr + 16)
  let dst_port = read_i32_le(guest_mem, hdr_ptr + 20)
  let op = read_u16_le(guest_mem, hdr_ptr + 30)
  let flags = read_i32_le(guest_mem, hdr_ptr + 32)

  if op == VSOCK_OP_REQUEST {
    if self.is_supported_port(dst_port) {
      let conn : VsockConn = {
        guest_port: src_port,
        host_port: dst_port,
        fwd_cnt: 0,
        crc_state: @offload.crc32_init(),
        buf: [],
        closed: false,
      }
      self.conns.push(conn)
      self.enqueue_pkt(
        guest_mem,
        irq_addr,
        src_port,
        dst_port,
        VSOCK_OP_RESPONSE,
        0,
        0,
        b"",
      )
      if dst_port == VSOCK_PORT_INFO {
        let pages = guest_mem.length() / 65536
        let mib = pages * 64 / 1024
        let msg = self.runtime_label +
          "\nmem_pages=" +
          pages.to_string() +
          " (" +
          mib.to_string() +
          " MiB)\nservices=1000:echo,1001:moon-crc32,1002:moon-info,1003:moon-rle\n"
        self.enqueue_pkt(
          guest_mem,
          irq_addr,
          src_port,
          dst_port,
          VSOCK_OP_RW,
          0,
          0,
          @utf8.encode(msg),
        )
        self.enqueue_pkt(
          guest_mem,
          irq_addr,
          src_port,
          dst_port,
          VSOCK_OP_SHUTDOWN,
          VSOCK_SHUTDOWN_SEND | VSOCK_SHUTDOWN_RCV,
          0,
          b"",
        )
        conn.closed = true
      }
    } else {
      self.enqueue_pkt(
        guest_mem,
        irq_addr,
        src_port,
        dst_port,
        VSOCK_OP_RST,
        0,
        0,
        b"",
      )
    }
    return 0
  }

  match self.find_conn(src_port, dst_port) {
    None => {
      if op != VSOCK_OP_RST {
        self.enqueue_pkt(
          guest_mem,
          irq_addr,
          src_port,
          dst_port,
          VSOCK_OP_RST,
          0,
          0,
          b"",
        )
      }
      0
    }
    Some(conn) => {
      if op == VSOCK_OP_RW {
        if data_len > 0 &&
          data_ptr >= 0 &&
          data_ptr + data_len <= guest_mem.length() {
          conn.fwd_cnt += data_len
          let chunk_arr = FixedArray::make(data_len, b'\x00')
          for i = 0; i < data_len; i = i + 1 {
            chunk_arr[i] = guest_mem[data_ptr + i]
          }
          let chunk = Bytes::from_array(chunk_arr)
          if dst_port == VSOCK_PORT_ECHO {
            self.enqueue_pkt(
              guest_mem,
              irq_addr,
              src_port,
              dst_port,
              VSOCK_OP_RW,
              0,
              conn.fwd_cnt,
              chunk,
            )
          } else if dst_port == VSOCK_PORT_CRC32 {
            conn.crc_state = @offload.crc32_update(conn.crc_state, chunk)
            self.enqueue_pkt(
              guest_mem,
              irq_addr,
              src_port,
              dst_port,
              VSOCK_OP_CREDIT_UPDATE,
              0,
              conn.fwd_cnt,
              b"",
            )
          } else {
            for i = 0; i < data_len; i = i + 1 {
              conn.buf.push(chunk[i])
            }
            self.enqueue_pkt(
              guest_mem,
              irq_addr,
              src_port,
              dst_port,
              VSOCK_OP_CREDIT_UPDATE,
              0,
              conn.fwd_cnt,
              b"",
            )
          }
        }
      } else if op == VSOCK_OP_CREDIT_REQUEST {
        self.enqueue_pkt(
          guest_mem,
          irq_addr,
          src_port,
          dst_port,
          VSOCK_OP_CREDIT_UPDATE,
          0,
          conn.fwd_cnt,
          b"",
        )
      } else if op == VSOCK_OP_SHUTDOWN {
        if (flags & VSOCK_SHUTDOWN_SEND) != 0 {
          if dst_port == VSOCK_PORT_CRC32 {
            let final_crc = @offload.crc32_finish(conn.crc_state)
            let resp = hex_u32(final_crc) + "\n"
            self.enqueue_pkt(
              guest_mem,
              irq_addr,
              src_port,
              dst_port,
              VSOCK_OP_RW,
              0,
              conn.fwd_cnt,
              @utf8.encode(resp),
            )
          } else if dst_port == VSOCK_PORT_RLE {
            let raw = Bytes::from_array(conn.buf)
            let comp = @offload.rle_compress(raw)
            self.enqueue_pkt(
              guest_mem,
              irq_addr,
              src_port,
              dst_port,
              VSOCK_OP_RW,
              0,
              conn.fwd_cnt,
              comp,
            )
          } else {
            match self.custom_services.get(dst_port) {
              Some(handler) => {
                let raw = Bytes::from_array(conn.buf)
                let resp = handler(raw)
                if resp.length() > 0 {
                  self.enqueue_pkt(
                    guest_mem,
                    irq_addr,
                    src_port,
                    dst_port,
                    VSOCK_OP_RW,
                    0,
                    conn.fwd_cnt,
                    resp,
                  )
                }
              }
              None => ()
            }
          }
          self.enqueue_pkt(
            guest_mem,
            irq_addr,
            src_port,
            dst_port,
            VSOCK_OP_SHUTDOWN,
            VSOCK_SHUTDOWN_SEND | VSOCK_SHUTDOWN_RCV,
            conn.fwd_cnt,
            b"",
          )
          conn.closed = true
        }
      } else if op == VSOCK_OP_RST {
        conn.closed = true
      }
      0
    }
  }
}
