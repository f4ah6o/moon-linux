///|
/// Native target bridge for `wasm2c`-compiled `unkernel`, POSIX `mmap`+`mprotect`
/// guarded linear memory, and zero-copy in-place host offload.

///|
pub fn native_target_name() -> String {
  "native-wasm2c-mmap"
}

///|
extern "c" fn c_alloc_guarded_mem(size : Int32) -> Int64 = "moon_linux_alloc_guarded_mem"

///|
extern "c" fn c_free_guarded_mem(handle : Int64, size : Int32) -> Unit = "moon_linux_free_guarded_mem"

///|
#borrow(data)
extern "c" fn c_guarded_write(
  handle : Int64,
  cap : Int32,
  offset : Int32,
  data : Bytes,
) -> Int32 = "moon_linux_guarded_write"

///|
extern "c" fn c_guarded_read(
  handle : Int64,
  cap : Int32,
  offset : Int32,
  len : Int32,
) -> Bytes = "moon_linux_guarded_read"

///|
extern "c" fn c_guarded_crc32(
  handle : Int64,
  cap : Int32,
  offset : Int32,
  len : Int32,
) -> UInt32 = "moon_linux_guarded_crc32"

///|
/// Guarded guest linear memory backed by POSIX `mmap` + `mprotect(PROT_NONE)`.
pub struct GuardedLinearMemory {
  priv mut handle : Int64
  priv capacity : Int32
}

///|
pub fn GuardedLinearMemory::alloc(capacity : Int32) -> GuardedLinearMemory? {
  let h = c_alloc_guarded_mem(capacity)
  if h == 0L {
    None
  } else {
    Some({ handle: h, capacity, })
  }
}

///|
pub fn GuardedLinearMemory::write(
  self : GuardedLinearMemory,
  offset : Int32,
  data : Bytes,
) -> Int32 {
  c_guarded_write(self.handle, self.capacity, offset, data)
}

///|
pub fn GuardedLinearMemory::read(
  self : GuardedLinearMemory,
  offset : Int32,
  len : Int32,
) -> Bytes {
  c_guarded_read(self.handle, self.capacity, offset, len)
}

///|
/// Computes CRC32 directly over the mmap'd guest memory slice with zero copies.
pub fn GuardedLinearMemory::crc32_inplace(
  self : GuardedLinearMemory,
  offset : Int32,
  len : Int32,
) -> UInt32 {
  c_guarded_crc32(self.handle, self.capacity, offset, len)
}

///|
pub fn GuardedLinearMemory::free(self : GuardedLinearMemory) -> Unit {
  if self.handle != 0L {
    c_free_guarded_mem(self.handle, self.capacity)
    self.handle = 0L
  }
}
