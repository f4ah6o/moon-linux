///|
/// Portable WASI `wasi_snapshot_preview1` boot state for `wasm2moon`-transpiled
/// `unkernel` Linux kernels (shared across Native and JS/Wasm targets).
///
/// Handles:
///   - `args_sizes_get` / `args_get` (`vmlinux` + kernel cmdline)
///   - `fd_prestat_get` (preopened root dir fd=3)
///   - `path_open` (`initrd` -> fd=4), `fd_filestat_get`, `fd_read`, `fd_close`
///   - `random_get` (deterministic xorshift64* PRNG)

///|
pub const WASI_ESUCCESS : Int32 = 0

///|
pub const WASI_EAGAIN : Int32 = 6

///|
pub const WASI_EBADF : Int32 = 8

///|
pub const WASI_ENOENT : Int32 = 44

///|
pub struct WasiBootState {
  argv : Array[Bytes]
  initrd : Bytes
  mut initrd_open : Bool
  mut initrd_pos : Int32
  mut rng_state : Int64
}

///|
pub fn WasiBootState::new(
  initrd : Bytes,
  cmdline~ : String = "console=hvc0 rdinit=/init",
  rng_seed~ : Int64 = 0x123456789ABCDEF0L,
) -> WasiBootState {
  {
    argv: [b"vmlinux", @utf8.encode(cmdline)],
    initrd,
    initrd_open: false,
    initrd_pos: 0,
    rng_state: rng_seed,
  }
}

///|
fn write_u64_le_mem(mem : FixedArray[Byte], off : Int32, v : Int64) -> Unit {
  write_i32_le(mem, off, v.to_int())
  write_i32_le(mem, off + 4, (v >> 32).to_int())
}

///|
fn write_cstr_mem(mem : FixedArray[Byte], addr : Int32, s : Bytes) -> Unit {
  for i = 0; i < s.length(); i = i + 1 {
    mem[addr + i] = s[i]
  }
  mem[addr + s.length()] = b'\x00'
}

///|
pub fn WasiBootState::random_get(
  self : WasiBootState,
  mem : FixedArray[Byte],
  buf : Int32,
  len : Int32,
) -> Int32 {
  for i = 0; i < len; i = i + 1 {
    let mut x = self.rng_state
    x = x ^ (x << 13)
    x = x ^ (x.reinterpret_as_uint64() >> 7).reinterpret_as_int64()
    x = x ^ (x << 17)
    self.rng_state = x
    mem[buf + i] = (x & 0xFFL).to_int().to_byte()
  }
  WASI_ESUCCESS
}

///|
pub fn WasiBootState::args_sizes_get(
  self : WasiBootState,
  mem : FixedArray[Byte],
  argc_ptr : Int32,
  size_ptr : Int32,
) -> Int32 {
  let mut total = 0
  for a in self.argv {
    total += a.length() + 1
  }
  write_i32_le(mem, argc_ptr, self.argv.length())
  write_i32_le(mem, size_ptr, total)
  WASI_ESUCCESS
}

///|
pub fn WasiBootState::args_get(
  self : WasiBootState,
  mem : FixedArray[Byte],
  argv_ptr : Int32,
  buf_ptr : Int32,
) -> Int32 {
  let mut cur = buf_ptr
  for i = 0; i < self.argv.length(); i = i + 1 {
    let a = self.argv[i]
    write_i32_le(mem, argv_ptr + i * 4, cur)
    write_cstr_mem(mem, cur, a)
    cur += a.length() + 1
  }
  WASI_ESUCCESS
}

///|
pub fn WasiBootState::fd_prestat_get(
  self : WasiBootState,
  mem : FixedArray[Byte],
  fd : Int32,
  buf : Int32,
) -> Int32 {
  let _ = self
  if fd == 3 {
    write_i32_le(mem, buf, 0)
    write_i32_le(mem, buf + 4, 1)
    WASI_ESUCCESS
  } else {
    WASI_EBADF
  }
}

///|
pub fn WasiBootState::path_open_initrd(
  self : WasiBootState,
  mem : FixedArray[Byte],
  dirfd : Int32,
  path_ptr : Int32,
  path_len : Int32,
  opened_fd_ptr : Int32,
) -> Int32 {
  let target = b"initrd"
  if dirfd == 3 && path_len == target.length() {
    let mut matched = true
    for i = 0; i < target.length(); i = i + 1 {
      if mem[path_ptr + i] != target[i] {
        matched = false
        break
      }
    }
    if matched {
      self.initrd_open = true
      self.initrd_pos = 0
      write_i32_le(mem, opened_fd_ptr, 4)
      return WASI_ESUCCESS
    }
  }
  WASI_ENOENT
}

///|
pub fn WasiBootState::fd_filestat_get(
  self : WasiBootState,
  mem : FixedArray[Byte],
  fd : Int32,
  buf : Int32,
) -> Int32 {
  if fd == 4 && self.initrd_open {
    for i = 0; i < 64; i = i + 1 {
      mem[buf + i] = b'\x00'
    }
    mem[buf + 16] = b'\x04'
    write_u64_le_mem(mem, buf + 32, self.initrd.length().to_int64())
    WASI_ESUCCESS
  } else {
    WASI_EBADF
  }
}

///|
pub fn WasiBootState::fd_read_initrd(
  self : WasiBootState,
  mem : FixedArray[Byte],
  fd : Int32,
  iovs : Int32,
  iovs_len : Int32,
  nread_ptr : Int32,
) -> Int32 {
  if fd == 4 && self.initrd_open {
    let mut total = 0
    for i = 0; i < iovs_len; i = i + 1 {
      let ptr = read_i32_le(mem, iovs + i * 8)
      let len = read_i32_le(mem, iovs + i * 8 + 4)
      let rem = self.initrd.length() - self.initrd_pos
      let n = if len < rem { len } else { rem }
      if n > 0 {
        for j = 0; j < n; j = j + 1 {
          mem[ptr + j] = self.initrd[self.initrd_pos + j]
        }
        self.initrd_pos += n
        total += n
      }
    }
    write_i32_le(mem, nread_ptr, total)
    WASI_ESUCCESS
  } else {
    write_i32_le(mem, nread_ptr, 0)
    WASI_EAGAIN
  }
}

///|
pub fn WasiBootState::fd_close(self : WasiBootState, fd : Int32) -> Int32 {
  if fd == 4 {
    self.initrd_open = false
  }
  WASI_ESUCCESS
}
