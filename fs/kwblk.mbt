///|
/// Multi-disk block device (`kwblk`) host implementation for `unkernel`
/// (`disk.img` -> `/dev/wda`, `data.img` -> `/dev/wdb`) with write-through
/// persistence hooks (`on_write`, `on_zero`, `on_flush`) compatible with
/// Native `pwrite`/`fsync`, Browser OPFS/IndexedDB, and in-memory images.

///|
pub const KWBLK_OP_READ : Int32 = 0

///|
pub const KWBLK_OP_WRITE : Int32 = 1

///|
pub const KWBLK_OP_FLUSH : Int32 = 2

///|
pub const KWBLK_OP_DISCARD : Int32 = 3

///|
pub const KWBLK_OP_WRITE_ZEROES : Int32 = 4

///|
pub const KWBLK_SECTOR_SIZE : Int32 = 512

///|
pub const KWBLK_ERR_EIO : Int32 = -5

///|
pub const KWBLK_ERR_ENODEV : Int32 = -19

///|
pub const KWBLK_ERR_EOPNOTSUPP : Int32 = -95

///|
/// Write-through persistence callbacks invoked synchronously on block writes,
/// zeroes/discards, and flushes. Return `< 0` to report `-EIO` back to Linux.
pub(all) struct KwBlkPersistHooks {
  on_write : (Int64, FixedArray[Byte], Int32, Int32) -> Int32
  on_zero : (Int64, Int32) -> Int32
  on_flush : () -> Int32
}

///|
pub fn KwBlkPersistHooks::noop() -> KwBlkPersistHooks {
  {
    on_write: fn(_off, _data, _src_off, len) { len },
    on_zero: fn(_off, _len) { 0 },
    on_flush: fn() { 0 },
  }
}

///|
#derive(Debug, Eq)
pub(all) struct KwBlkInfo {
  size_bytes : Int64
  flags : Int32
  block_size : Int32
}

///|
#derive(Debug, Eq)
pub(all) struct KwBlkSegment {
  addr : Int32
  len : Int32
}

///|
pub struct KwDisk {
  label : String
  data : FixedArray[Byte]
  read_only : Bool
  hooks : KwBlkPersistHooks
  mut writes : Int32
  mut flushes : Int32
}

///|
pub fn KwDisk::new(
  label : String,
  image : Bytes,
  read_only~ : Bool = false,
  hooks~ : KwBlkPersistHooks = KwBlkPersistHooks::noop(),
) -> KwDisk? {
  let len = image.length()
  if len < KWBLK_SECTOR_SIZE {
    return None
  }
  let aligned = len / KWBLK_SECTOR_SIZE * KWBLK_SECTOR_SIZE
  let data = FixedArray::make(aligned, b'\x00')
  for i = 0; i < aligned; i = i + 1 {
    data[i] = image[i]
  }
  Some({ label, data, read_only, hooks, writes: 0, flushes: 0, })
}

///|
pub fn KwDisk::size_bytes(self : KwDisk) -> Int64 {
  self.data.length().to_int64()
}

///|
pub fn KwDisk::sectors(self : KwDisk) -> Int64 {
  (self.data.length() / KWBLK_SECTOR_SIZE).to_int64()
}

///|
pub fn KwDisk::snapshot(self : KwDisk) -> Bytes {
  Bytes::from_array(self.data)
}

///|
pub fn KwDisk::write_count(self : KwDisk) -> Int32 {
  self.writes
}

///|
pub fn KwDisk::flush_count(self : KwDisk) -> Int32 {
  self.flushes
}

///|
/// Multi-disk `kwblk` registry mapping disk index 0 -> `/dev/wda`, 1 -> `/dev/wdb`, etc.
pub struct KwBlkRegistry {
  disks : Array[KwDisk]
}

///|
pub fn KwBlkRegistry::new() -> KwBlkRegistry {
  { disks: [], }
}

///|
pub fn KwBlkRegistry::attach(
  self : KwBlkRegistry,
  label : String,
  image : Bytes,
  read_only~ : Bool = false,
  hooks~ : KwBlkPersistHooks = KwBlkPersistHooks::noop(),
) -> Int32 {
  match KwDisk::new(label, image, read_only~, hooks~) {
    Some(disk) => {
      let idx = self.disks.length()
      self.disks.push(disk)
      idx
    }
    None => -1
  }
}

///|
pub fn KwBlkRegistry::count(self : KwBlkRegistry) -> Int32 {
  self.disks.length()
}

///|
pub fn KwBlkRegistry::disk(self : KwBlkRegistry, idx : Int32) -> KwDisk? {
  if idx < 0 || idx >= self.disks.length() {
    None
  } else {
    Some(self.disks[idx])
  }
}

///|
/// Returns `unkernel` `kwblk_info` (total size in BYTES at +0, flags at +8, block size at +12).
pub fn KwBlkRegistry::info(self : KwBlkRegistry, idx : Int32) -> KwBlkInfo? {
  match self.disk(idx) {
    Some(d) =>
      Some({
        size_bytes: d.size_bytes(),
        flags: if d.read_only {
          1
        } else {
          0
        },
        block_size: KWBLK_SECTOR_SIZE,
      })
    None => None
  }
}

///|
/// Executes a synchronous `kwblk` request against a guest linear memory buffer.
pub fn KwBlkRegistry::submit(
  self : KwBlkRegistry,
  dev_idx : Int32,
  op : Int32,
  sector : Int64,
  nbytes : Int32,
  segments : Array[KwBlkSegment],
  guest_mem : FixedArray[Byte],
) -> Int32 {
  if dev_idx < 0 || dev_idx >= self.disks.length() {
    return KWBLK_ERR_ENODEV
  }
  let d = self.disks[dev_idx]
  if op == KWBLK_OP_FLUSH {
    d.flushes += 1
    if (d.hooks.on_flush)() < 0 {
      return KWBLK_ERR_EIO
    }
    return 0
  }
  let off_i64 = sector * KWBLK_SECTOR_SIZE.to_int64()
  if off_i64 < 0L || off_i64 > d.data.length().to_int64() {
    return KWBLK_ERR_EIO
  }
  let mut off = off_i64.to_int()
  if op == KWBLK_OP_DISCARD || op == KWBLK_OP_WRITE_ZEROES {
    if d.read_only || nbytes < 0 || off + nbytes > d.data.length() {
      return KWBLK_ERR_EIO
    }
    for i = 0; i < nbytes; i = i + 1 {
      d.data[off + i] = b'\x00'
    }
    d.writes += 1
    if (d.hooks.on_zero)(off.to_int64(), nbytes) < 0 {
      return KWBLK_ERR_EIO
    }
    return 0
  }
  if op == KWBLK_OP_READ {
    for seg in segments {
      if seg.addr < 0 ||
        seg.len < 0 ||
        seg.addr + seg.len > guest_mem.length() ||
        off + seg.len > d.data.length() {
        return KWBLK_ERR_EIO
      }
      for j = 0; j < seg.len; j = j + 1 {
        guest_mem[seg.addr + j] = d.data[off + j]
      }
      off += seg.len
    }
    return 0
  }
  if op == KWBLK_OP_WRITE {
    if d.read_only {
      return KWBLK_ERR_EIO
    }
    for seg in segments {
      if seg.addr < 0 ||
        seg.len < 0 ||
        seg.addr + seg.len > guest_mem.length() ||
        off + seg.len > d.data.length() {
        return KWBLK_ERR_EIO
      }
      for j = 0; j < seg.len; j = j + 1 {
        d.data[off + j] = guest_mem[seg.addr + j]
      }
      if seg.len > 0 {
        if (d.hooks.on_write)(off.to_int64(), guest_mem, seg.addr, seg.len) < 0 {
          return KWBLK_ERR_EIO
        }
      }
      d.writes += 1
      off += seg.len
    }
    return 0
  }
  KWBLK_ERR_EOPNOTSUPP
}
