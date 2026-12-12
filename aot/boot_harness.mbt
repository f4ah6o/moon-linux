///|
/// Emits a self-contained native `cmd/boot/` harness for `wasm2moon`-transpiled
/// `unkernel` Linux kernels, ready to be linked with `scripts/aot/build_split_native.py`.

///|
pub fn emit_unkernel_boot_harness(
  mod_name : String,
) -> Array[@w2m.GeneratedFile] {
  [
    { path: "cmd/boot/moon.pkg", content: boot_moon_pkg(mod_name), },
    { path: "cmd/boot/main.mbt", content: boot_main_mbt(), },
    { path: "cmd/boot/kwblk.mbt", content: boot_kwblk_mbt(), },
    { path: "cmd/boot/vsock.mbt", content: boot_vsock_mbt(), },
    { path: "cmd/boot/ffi.c", content: boot_ffi_c(), },
  ]
}

///|
fn boot_moon_pkg(mod_name : String) -> String {
  "import {\n  \"" +
  mod_name +
  "/boot\" @boot,\n  \"" +
  mod_name +
  "/rt\" @rt,\n}\n\npkgtype(kind: \"executable\")\nsupported_targets = \"native\"\noptions(\n  \"native-stub\": [\"ffi.c\"],\n)\n"
}

///|
fn boot_main_mbt() -> String {
  let s =
    #|///|
    #|#borrow(path)
    #|extern "C" fn boot_read_file(path : Bytes) -> Bytes = "boot_read_file"
    #|
    #|///|
    #|#borrow(data)
    #|extern "C" fn boot_write_stdout(data : Bytes, len : Int) -> Unit = "boot_write_stdout"
    #|
    #|///|
    #|extern "C" fn boot_clock_ns(clock_id : Int) -> Int64 = "boot_clock_ns"
    #|
    #|///|
    #|extern "C" fn boot_read_stdin(max_len : Int) -> Bytes = "boot_read_stdin"
    #|
    #|///|
    #|extern "C" fn boot_poll_stdin(timeout_ms : Int) -> Int = "boot_poll_stdin"
    #|
    #|///|
    #|extern "C" fn boot_exit(code : Int) -> Unit = "boot_exit"
    #|
    #|///|
    #|#borrow(rt)
    #|extern "C" fn boot_pin_immortal_rt(rt : @rt.Runtime) -> Unit = "boot_pin_immortal"
    #|#borrow(mem)
    #|extern "C" fn boot_pin_immortal_mem(mem : @rt.Memory) -> Unit = "boot_pin_immortal_mem_all"
    #|#borrow(host)
    #|extern "C" fn boot_pin_immortal_host(host : @rt.Host) -> Unit = "boot_pin_immortal"
    #|
    #|///|
    #|extern "C" fn boot_sched_init(
    #|  fork_fn : FuncRef[(Int64, Int64) -> Unit],
    #|) -> Unit = "boot_sched_init"
    #|
    #|///|
    #|extern "C" fn boot_wasm_switch_to(
    #|  prev : Int64,
    #|  next : Int64,
    #|  is_new : Int,
    #|  prev_dead : Int,
    #|) -> Int64 = "boot_wasm_switch_to"
    #|
    #|///|
    #|let active_module : Ref[@boot.Module?] = Ref(None)
    #|
    #|///|
    #|fn ret_from_fork_trampoline(prev : Int64, next : Int64) -> Unit {
    #|  match active_module.val {
    #|    Some(m) => m.ret_from_fork(prev, next)
    #|    None => abort("ret_from_fork called before Module initialization")
    #|  }
    #|}
    #|
    #|///|
    #|fn write_cstr(mem : @rt.Memory, addr : Int, s : Bytes) -> Unit {
    #|  mem.write_bytes(addr, s)
    #|  mem.store_8(addr + s.length(), 0)
    #|}
    #|
    #|///|
    #|fn main {
    #|  println("[moon-linux] Loading data.bin and initrd.bin...")
    #|  let data_bin = boot_read_file(b"data.bin")
    #|  let initrd_bin = boot_read_file(b"initrd.bin")
    #|  println(
    #|    "[moon-linux] data.bin=\{data_bin.length()} bytes, initrd.bin=\{initrd_bin.length()} bytes",
    #|  )
    #|
    #|  let arg0 = b"vmlinux"
    #|  let arg1 = b"console=hvc0 rdinit=/init"
    #|  let initrd_pos : Ref[Int] = Ref(0)
    #|  let initrd_open : Ref[Bool] = Ref(false)
    #|  let rng_state : Ref[Int64] = Ref(0x123456789ABCDEF0L)
    #|  let vsock = VsockHost::new()
    #|  let kwblk = KwBlk::new()
    #|  let disk_img = boot_read_file(b"disk.img")
    #|  let d0 = kwblk.attach(b"disk.img", disk_img)
    #|  if d0 >= 0 {
    #|    println("[moon-linux] Attached kwblk#\{d0} disk.img (\{disk_img.length()} bytes, fd=\{kwblk.disks[d0].fd})")
    #|  }
    #|  let data_img = boot_read_file(b"data.img")
    #|  let d1 = kwblk.attach(b"data.img", data_img)
    #|  if d1 >= 0 {
    #|    println("[moon-linux] Attached kwblk#\{d1} data.img (\{data_img.length()} bytes, fd=\{kwblk.disks[d1].fd})")
    #|  }
    #|
    #|  let host : @rt.Host = {
    #|    unkernel_wasm_switch_to: fn(_rt, prev, next, is_new, prev_dead) {
    #|      boot_wasm_switch_to(prev, next, is_new, prev_dead)
    #|    },
    #|    unkernel_wasm_snapshot_point: fn(_rt, _a, _b, _c, _d) { 0 },
    #|    unkernel_wasm_dump_stacktrace: fn(_rt, _a, _b) { () },
    #|    wasi_snapshot_preview1_random_get: fn(rt, buf, len) {
    #|      for i = 0; i < len; i = i + 1 {
    #|        let mut x = rng_state.val
    #|        x = x ^ (x << 13)
    #|        x = x ^ (x.reinterpret_as_uint64() >> 7).reinterpret_as_int64()
    #|        x = x ^ (x << 17)
    #|        rng_state.val = x
    #|        rt.mem.store_8(buf + i, (x & 0xFFL).to_int())
    #|      }
    #|      0
    #|    },
    #|    wasi_snapshot_preview1_clock_time_get: fn(rt, id, _prec, out_ptr) {
    #|      rt.mem.store_i64(out_ptr, boot_clock_ns(id))
    #|      0
    #|    },
    #|    wasi_snapshot_preview1_proc_exit: fn(_rt, code) {
    #|      println("\n[moon-linux] proc_exit(\{code})")
    #|      boot_exit(code)
    #|    },
    #|    wasi_snapshot_preview1_fd_write: fn(rt, fd, iovs, iovs_len, nwritten_ptr) {
    #|      let mut total = 0
    #|      for i = 0; i < iovs_len; i = i + 1 {
    #|        let ptr = rt.mem.load_i32(iovs + i * 8)
    #|        let len = rt.mem.load_i32(iovs + i * 8 + 4)
    #|        if (fd == 1 || fd == 2) && len > 0 {
    #|          let buf = FixedArray::make(len, b'\x00')
    #|          for j = 0; j < len; j = j + 1 {
    #|            buf[j] = rt.mem.data[ptr + j]
    #|          }
    #|          boot_write_stdout(Bytes::from_array(buf), len)
    #|        }
    #|        total += len
    #|      }
    #|      rt.mem.store_i32(nwritten_ptr, total)
    #|      0
    #|    },
    #|    wasi_snapshot_preview1_fd_read: fn(rt, fd, iovs, iovs_len, nread_ptr) {
    #|      if fd == 4 && initrd_open.val {
    #|        let mut total = 0
    #|        for i = 0; i < iovs_len; i = i + 1 {
    #|          let ptr = rt.mem.load_i32(iovs + i * 8)
    #|          let len = rt.mem.load_i32(iovs + i * 8 + 4)
    #|          let rem = initrd_bin.length() - initrd_pos.val
    #|          let n = if len < rem { len } else { rem }
    #|          if n > 0 {
    #|            rt.mem.write_slice(ptr, initrd_bin, initrd_pos.val, n)
    #|            initrd_pos.val = initrd_pos.val + n
    #|            total += n
    #|          }
    #|        }
    #|        rt.mem.store_i32(nread_ptr, total)
    #|        0
    #|      } else if fd == 0 {
    #|        let mut total = 0
    #|        for i = 0; i < iovs_len; i = i + 1 {
    #|          let ptr = rt.mem.load_i32(iovs + i * 8)
    #|          let len = rt.mem.load_i32(iovs + i * 8 + 4)
    #|          if len > 0 {
    #|            let chunk = boot_read_stdin(len)
    #|            let n = chunk.length()
    #|            if n > 0 {
    #|              rt.mem.write_slice(ptr, chunk, 0, n)
    #|              total += n
    #|            }
    #|            if n < len {
    #|              break
    #|            }
    #|          }
    #|        }
    #|        rt.mem.store_i32(nread_ptr, total)
    #|        if total > 0 { 0 } else { 6 }
    #|      } else {
    #|        rt.mem.store_i32(nread_ptr, 0)
    #|        6
    #|      }
    #|    },
    #|    wasi_snapshot_preview1_poll_oneoff: fn(rt, in_ptr, out_ptr, nsub, nevents) {
    #|      let mut wait_ms = 5
    #|      let mut has_fd0 = false
    #|      let mut fd0_ud : Int64 = 0L
    #|      let mut clk_ud : Int64 = 0L
    #|      let mut has_clk = false
    #|      for i = 0; i < nsub; i = i + 1 {
    #|        let sub = in_ptr + i * 48
    #|        let ud = rt.mem.load_i64(sub)
    #|        let tag = rt.mem.load_i8_u(sub + 8)
    #|        if tag == 0 {
    #|          has_clk = true
    #|          clk_ud = ud
    #|          let timeout_ns = rt.mem.load_i64(sub + 24)
    #|          let flags = rt.mem.load_i16_u(sub + 40)
    #|          let rem_ns = if (flags & 1) != 0 {
    #|            let now = boot_clock_ns(1)
    #|            if timeout_ns > now { timeout_ns - now } else { 0L }
    #|          } else {
    #|            timeout_ns
    #|          }
    #|          let ms = (rem_ns / 1000000L).to_int()
    #|          if ms < wait_ms {
    #|            wait_ms = if ms < 0 { 0 } else { ms }
    #|          }
    #|        } else if tag == 1 {
    #|          let f = rt.mem.load_i32(sub + 16)
    #|          if f == 0 {
    #|            has_fd0 = true
    #|            fd0_ud = ud
    #|          }
    #|        }
    #|      }
    #|      if vsock.has_rx() { wait_ms = 0 }
    #|      let ready = boot_poll_stdin(wait_ms)
    #|      let mut n = 0
    #|      if has_fd0 && ready != 0 {
    #|        let ev = out_ptr + n * 32
    #|        rt.mem.fill(ev, 0, 32)
    #|        rt.mem.store_i64(ev, fd0_ud)
    #|        rt.mem.store_8(ev + 10, 1)
    #|        rt.mem.store_i64(ev + 16, 1L)
    #|        n += 1
    #|      } else if has_clk {
    #|        let ev = out_ptr + n * 32
    #|        rt.mem.fill(ev, 0, 32)
    #|        rt.mem.store_i64(ev, clk_ud)
    #|        rt.mem.store_8(ev + 10, 0)
    #|        n += 1
    #|      }
    #|      rt.mem.store_i32(nevents, n)
    #|      0
    #|    },
    #|    wasi_snapshot_preview1_sched_yield: fn(_rt) { 0 },
    #|    wasi_snapshot_preview1_args_sizes_get: fn(rt, argc_ptr, size_ptr) {
    #|      rt.mem.store_i32(argc_ptr, 2)
    #|      rt.mem.store_i32(size_ptr, arg0.length() + 1 + arg1.length() + 1)
    #|      0
    #|    },
    #|    wasi_snapshot_preview1_args_get: fn(rt, argv_ptr, buf_ptr) {
    #|      let p0 = buf_ptr
    #|      let p1 = buf_ptr + arg0.length() + 1
    #|      rt.mem.store_i32(argv_ptr, p0)
    #|      rt.mem.store_i32(argv_ptr + 4, p1)
    #|      write_cstr(rt.mem, p0, arg0)
    #|      write_cstr(rt.mem, p1, arg1)
    #|      0
    #|    },
    #|    wasi_snapshot_preview1_fd_prestat_get: fn(rt, fd, buf) {
    #|      if fd == 3 {
    #|        rt.mem.store_i32(buf, 0)
    #|        rt.mem.store_i32(buf + 4, 1)
    #|        0
    #|      } else {
    #|        8
    #|      }
    #|    },
    #|    wasi_snapshot_preview1_path_open: fn(
    #|      rt,
    #|      dirfd,
    #|      _dirflags,
    #|      path_ptr,
    #|      path_len,
    #|      _oflags,
    #|      _fs_rights_base,
    #|      _fs_rights_inh,
    #|      _fdflags,
    #|      opened_fd_ptr,
    #|    ) {
    #|      if dirfd == 3 && path_len == 6 {
    #|        if rt.mem.data[path_ptr] == b'i' && rt.mem.data[path_ptr + 5] == b'd' {
    #|          initrd_open.val = true
    #|          initrd_pos.val = 0
    #|          rt.mem.store_i32(opened_fd_ptr, 4)
    #|          return 0
    #|        }
    #|      }
    #|      44
    #|    },
    #|    wasi_snapshot_preview1_fd_close: fn(_rt, fd) {
    #|      if fd == 4 {
    #|        initrd_open.val = false
    #|      }
    #|      0
    #|    },
    #|    wasi_snapshot_preview1_fd_filestat_get: fn(rt, fd, buf) {
    #|      if fd == 4 && initrd_open.val {
    #|        rt.mem.fill(buf, 0, 64)
    #|        rt.mem.store_8(buf + 16, 4)
    #|        rt.mem.store_i64(buf + 32, initrd_bin.length().to_int64())
    #|        0
    #|      } else {
    #|        8
    #|      }
    #|    },
    #|    unkernel_wasm_driver_fb_init: fn(_rt) { 0L },
    #|    unkernel_wasm_driver_fb_mode: fn(_rt) { 0 },
    #|    unkernel_wasm_driver_fb_attach: fn(_rt, _a, _b, _c, _d, _e) { -1 },
    #|    unkernel_wasm_driver_virtio_init: fn(_rt, _a) { -1 },
    #|    unkernel_wasm_driver_virtio_features: fn(_rt, _a) { 0L },
    #|    unkernel_wasm_driver_virtio_set_features: fn(_rt, _a, _b) { 0 },
    #|    unkernel_wasm_driver_virtio_config: fn(_rt, _a, _b, _c, _d, _e) { () },
    #|    unkernel_wasm_driver_virtio_status: fn(_rt, _a, _b) { () },
    #|    unkernel_wasm_driver_virtio_queue_max: fn(_rt, _a, _b) { 0 },
    #|    unkernel_wasm_driver_virtio_queue_set: fn(_rt, _a, _b, _c, _d, _e, _f) { 0 },
    #|    unkernel_wasm_driver_virtio_interrupt: fn(_rt, _a) { 0 },
    #|    unkernel_wasm_driver_virtio_notify: fn(_rt, _a, _b) { () },
    #|    unkernel_wasm_driver_console_size: fn(_rt) { (24 << 16) | 80 },
    #|    unkernel_wasm_driver_serial_init: fn(_rt) { 0 },
    #|    unkernel_wasm_driver_serial_set_signals: fn(_rt, _a, _b) { () },
    #|    unkernel_wasm_driver_serial_status: fn(_rt, _a) { 0 },
    #|    unkernel_wasm_driver_serial_read: fn(_rt, _a, _b, _c) { 0 },
    #|    unkernel_wasm_driver_serial_write: fn(_rt, _a, _b, _c) { 0 },
    #|    unkernel_wasm_driver_serial_open: fn(_rt, _a) { -1 },
    #|    unkernel_wasm_driver_serial_close: fn(_rt, _a) { () },
    #|    unkernel_wasm_driver_serial_config: fn(_rt, _a, _b, _c) { () },
    #|    unkernel_wasm_driver_block_info: fn(rt, idx, out) { kwblk.info(rt, idx, out) },
    #|    unkernel_wasm_driver_block_reap: fn(_rt) { 0L },
    #|    unkernel_wasm_driver_block_submit: fn(rt, req) { kwblk.submit(rt, req) },
    #|    unkernel_wasm_driver_shm_init: fn(_rt, _a) { -1 },
    #|    unkernel_wasm_driver_shm_request: fn(_rt, _a, _b) { -1 },
    #|    unkernel_wasm_driver_shm_reply: fn(_rt, _a, _b) { () },
    #|    unkernel_wasm_driver_shm_detach: fn(_rt, _a) { () },
    #|    unkernel_wasm_driver_shm_attach: fn(_rt, _a, _b, _c, _d, _e, _f) { () },
    #|    unkernel_wasm_driver_net_init: fn(_rt, _a) { 0L },
    #|    unkernel_wasm_driver_net_rx_len: fn(_rt) { 0L },
    #|    unkernel_wasm_driver_net_recv: fn(_rt, _a, _b) { 0L },
    #|    unkernel_wasm_driver_net_send: fn(_rt, _a, _b) { 0L },
    #|    unkernel_wasm_driver_usb_init: fn(_rt) { 0 },
    #|    unkernel_wasm_driver_usb_port: fn(_rt, _a) { 0 },
    #|    unkernel_wasm_driver_usb_cancel: fn(_rt, _a) { () },
    #|    unkernel_wasm_driver_usb_port_op: fn(_rt, _a, _b) { 0 },
    #|    unkernel_wasm_driver_usb_reap: fn(_rt, _a, _b) { 0 },
    #|    unkernel_wasm_driver_usb_changed: fn(_rt) { 0 },
    #|    unkernel_wasm_driver_usb_submit: fn(_rt, _a) { -1 },
    #|    unkernel_wasm_driver_input_init: fn(_rt) { 0L },
    #|    unkernel_wasm_driver_input_read: fn(_rt, _a, _b) { 0L },
    #|    unkernel_wasm_driver_input_state: fn(_rt, _a) { () },
    #|    unkernel_wasm_driver_camera_init: fn(_rt) { 0L },
    #|    unkernel_wasm_driver_camera_frame: fn(_rt, _a, _b, _c, _d) { 0L },
    #|    unkernel_wasm_driver_camera_stream: fn(_rt, _a, _b, _c, _d, _e, _f, _g) { () },
    #|    unkernel_wasm_driver_bt_init: fn(_rt) { 0 },
    #|    unkernel_wasm_driver_bt_status: fn(_rt) { 0 },
    #|    unkernel_wasm_driver_bt_info: fn(_rt, _a) { 0 },
    #|    unkernel_wasm_driver_bt_rx_len: fn(_rt, _a) { 0 },
    #|    unkernel_wasm_driver_bt_recv: fn(_rt, _a, _b, _c) { 0 },
    #|    unkernel_wasm_driver_bt_open: fn(_rt, _a) { -1 },
    #|    unkernel_wasm_driver_bt_close: fn(_rt, _a) { () },
    #|    unkernel_wasm_driver_bt_send: fn(_rt, _a, _b, _c) { 0 },
    #|    unkernel_wasm_driver_sound_init: fn(_rt) { 0L },
    #|    unkernel_wasm_driver_sound_capture_event: fn(_rt, _a, _b, _c, _d) { () },
    #|    unkernel_wasm_driver_sound_event: fn(_rt, _a, _b, _c, _d) { () },
    #|    unkernel_wasm_driver_sound_read: fn(_rt, _a, _b) { 0L },
    #|    unkernel_wasm_driver_sound_write: fn(_rt, _a, _b) { 0L },
    #|    unkernel_wasm_driver_vsock_init: fn(_rt, _cid, _max_pkt) { 0 },
    #|    unkernel_wasm_driver_vsock_send: fn(rt, hdr, data, len) {
    #|      vsock.send(rt, hdr, data, len)
    #|    },
    #|    unkernel_wasm_driver_vsock_rx_len: fn(_rt) { vsock.rx_len() },
    #|    unkernel_wasm_driver_vsock_recv: fn(rt, buf, len) {
    #|      vsock.recv(rt, buf, len)
    #|    },
    #|    unkernel_wasm_driver_vsock_keep: fn(_rt, _a, _b) { 0 },
    #|    unkernel_kw_host_jit_caps: fn(_rt) { 0 },
    #|    unkernel_kw_host_jit_free: fn(_rt, _a) { () },
    #|    unkernel_kw_host_jit_compile: fn(_rt, _a, _b, _c, _d) { -1 },
    #|  }
    #|
    #|  println("[moon-linux] Instantiating Pure MoonBit Linux kernel module...")
    #|  let m = @boot.Module::new(host~, data_bin~)
    #|  boot_pin_immortal_rt(m.rt)
    #|  ignore(m.rt.mem.grow(1024))
    #|  boot_pin_immortal_mem(m.rt.mem)
    #|  boot_pin_immortal_host(m.rt.host)
    #|  active_module.val = Some(m)
    #|  boot_sched_init(fn(prev, next) { ret_from_fork_trampoline(prev, next) })
    #|
    #|  let abi = m.kw_abi_version()
    #|  println("[moon-linux] kw_abi_version() = \{abi}")
    #|  println("[moon-linux] Calling _start()...")
    #|  m._start()
    #|}
    #|
  s
}

///|
fn boot_kwblk_mbt() -> String {
  let s =
    #|///|
    #|/// Pure MoonBit Multi-Disk Block Device Host for unkernel (`kwblk`).
    #|
    #|const KWBLK_OP_READ : Int = 0
    #|const KWBLK_OP_WRITE : Int = 1
    #|const KWBLK_OP_FLUSH : Int = 2
    #|const KWBLK_OP_DISCARD : Int = 3
    #|const KWBLK_OP_WRITE_ZEROES : Int = 4
    #|
    #|///|
    #|#borrow(path)
    #|extern "C" fn boot_blk_open(path : Bytes) -> Int = "boot_blk_open"
    #|
    #|///|
    #|#borrow(data)
    #|extern "C" fn boot_blk_pwrite_slice(
    #|  fd : Int,
    #|  disk_off : Int64,
    #|  data : FixedArray[Byte],
    #|  src_off : Int,
    #|  len : Int,
    #|) -> Int = "boot_blk_pwrite_slice"
    #|
    #|///|
    #|extern "C" fn boot_blk_pwrite_zero(
    #|  fd : Int,
    #|  disk_off : Int64,
    #|  len : Int,
    #|) -> Int = "boot_blk_pwrite_zero"
    #|
    #|///|
    #|extern "C" fn boot_blk_fsync(fd : Int) -> Int = "boot_blk_fsync"
    #|
    #|///|
    #|priv struct KwDisk {
    #|  fd : Int
    #|  disk : FixedArray[Byte]
    #|  sectors : Int64
    #|}
    #|
    #|///|
    #|priv struct KwBlk {
    #|  disks : Array[KwDisk]
    #|}
    #|
    #|///|
    #|fn KwBlk::new() -> KwBlk {
    #|  { disks: [] }
    #|}
    #|
    #|///|
    #|fn KwBlk::attach(self : KwBlk, path : Bytes, img : Bytes) -> Int {
    #|  let len = img.length()
    #|  if len < 512 {
    #|    return -1
    #|  }
    #|  let aligned = (len / 512) * 512
    #|  let disk = FixedArray::make(aligned, b'\x00')
    #|  for i = 0; i < aligned; i = i + 1 {
    #|    disk[i] = img[i]
    #|  }
    #|  let fd = boot_blk_open(path)
    #|  let idx = self.disks.length()
    #|  self.disks.push({ fd, disk, sectors: (aligned / 512).to_int64() })
    #|  idx
    #|}
    #|
    #|///|
    #|fn KwBlk::info(self : KwBlk, rt : @rt.Runtime, idx : Int, out_ptr : Int64) -> Int {
    #|  if idx < 0 || idx >= self.disks.length() {
    #|    return -1
    #|  }
    #|  let d = self.disks[idx]
    #|  let p = out_ptr.to_int()
    #|  rt.mem.store_i64(p, d.disk.length().to_int64())
    #|  rt.mem.store_i32(p + 8, 0)
    #|  rt.mem.store_i32(p + 12, 512)
    #|  0
    #|}
    #|
    #|///|
    #|fn KwBlk::submit(self : KwBlk, rt : @rt.Runtime, req_ptr : Int64) -> Int {
    #|  let p = req_ptr.to_int()
    #|  let dev_idx = rt.mem.load_i32(p)
    #|  if dev_idx < 0 || dev_idx >= self.disks.length() {
    #|    return -19
    #|  }
    #|  let d = self.disks[dev_idx]
    #|  let op = rt.mem.load_i32(p + 4)
    #|  let sector = rt.mem.load_i64(p + 8)
    #|  let nbytes = rt.mem.load_i64(p + 16).to_int()
    #|  let nseg = rt.mem.load_i32(p + 24)
    #|  let mut off = (sector * 512L).to_int()
    #|
    #|  if op == KWBLK_OP_FLUSH {
    #|    if d.fd >= 0 {
    #|      ignore(boot_blk_fsync(d.fd))
    #|    }
    #|    return 0
    #|  }
    #|  if op == KWBLK_OP_DISCARD || op == KWBLK_OP_WRITE_ZEROES {
    #|    if off >= 0 && off + nbytes <= d.disk.length() {
    #|      for i = 0; i < nbytes; i = i + 1 {
    #|        d.disk[off + i] = b'\x00'
    #|      }
    #|      if d.fd >= 0 {
    #|        if boot_blk_pwrite_zero(d.fd, off.to_int64(), nbytes) < 0 {
    #|          return -5
    #|        }
    #|      }
    #|      return 0
    #|    }
    #|    return -5
    #|  }
    #|  if op == KWBLK_OP_READ {
    #|    for i = 0; i < nseg; i = i + 1 {
    #|      let sp = p + 32 + i * 16
    #|      let addr = rt.mem.load_i64(sp).to_int()
    #|      let len = rt.mem.load_i64(sp + 8).to_int()
    #|      if off < 0 || off + len > d.disk.length() {
    #|        return -5
    #|      }
    #|      for j = 0; j < len; j = j + 1 {
    #|        rt.mem.data[addr + j] = d.disk[off + j]
    #|      }
    #|      off += len
    #|    }
    #|    return 0
    #|  }
    #|  if op == KWBLK_OP_WRITE {
    #|    for i = 0; i < nseg; i = i + 1 {
    #|      let sp = p + 32 + i * 16
    #|      let addr = rt.mem.load_i64(sp).to_int()
    #|      let len = rt.mem.load_i64(sp + 8).to_int()
    #|      if off < 0 || off + len > d.disk.length() {
    #|        return -5
    #|      }
    #|      for j = 0; j < len; j = j + 1 {
    #|        d.disk[off + j] = rt.mem.data[addr + j]
    #|      }
    #|      if d.fd >= 0 && len > 0 {
    #|        if boot_blk_pwrite_slice(d.fd, off.to_int64(), rt.mem.data, addr, len) < 0 {
    #|          return -5
    #|        }
    #|      }
    #|      off += len
    #|    }
    #|    return 0
    #|  }
    #|  -95
    #|}
    #|
  s
}

///|
fn boot_vsock_mbt() -> String {
  let s =
    #|///|
    #|/// Pure MoonBit AF_VSOCK Host Bridge for unkernel (`kwvsock`, IRQ 6).
    #|/// Built-in services (CID 2): 1000=echo, 1001=moon-crc32, 1002=moon-info, 1003=moon-rle.
    #|
    #|const VSOCK_HOST_CID : Int64 = 2L
    #|const VSOCK_GUEST_CID : Int64 = 3L
    #|const VSOCK_TYPE_STREAM : Int = 1
    #|const VSOCK_OP_REQUEST : Int = 1
    #|const VSOCK_OP_RESPONSE : Int = 2
    #|const VSOCK_OP_RST : Int = 3
    #|const VSOCK_OP_SHUTDOWN : Int = 4
    #|const VSOCK_OP_RW : Int = 5
    #|const VSOCK_OP_CREDIT_UPDATE : Int = 6
    #|const VSOCK_OP_CREDIT_REQUEST : Int = 7
    #|const VSOCK_SHUTDOWN_RCV : Int = 1
    #|const VSOCK_SHUTDOWN_SEND : Int = 2
    #|const VSOCK_BUF_ALLOC : Int = 262144
    #|const VSOCK_IRQ_BIT : Int = 64
    #|
    #|///|
    #|priv struct VsockConn {
    #|  guest_port : Int
    #|  host_port : Int
    #|  mut fwd_cnt : Int
    #|  mut crc : UInt
    #|  buf : Array[Byte]
    #|  mut closed : Bool
    #|}
    #|
    #|///|
    #|priv struct VsockHost {
    #|  crc_table : FixedArray[UInt]
    #|  rx_queue : Array[Bytes]
    #|  mut rx_head : Int
    #|  conns : Array[VsockConn]
    #|}
    #|
    #|///|
    #|fn make_crc32_table() -> FixedArray[UInt] {
    #|  let tbl = FixedArray::make(256, 0U)
    #|  for i = 0; i < 256; i = i + 1 {
    #|    let mut c = i.reinterpret_as_uint()
    #|    for _j = 0; _j < 8; _j = _j + 1 {
    #|      if (c & 1U) != 0U {
    #|        c = 0xEDB88320U ^ (c >> 1)
    #|      } else {
    #|        c = c >> 1
    #|      }
    #|    }
    #|    tbl[i] = c
    #|  }
    #|  tbl
    #|}
    #|
    #|///|
    #|fn rle_compress_bytes(src : Array[Byte]) -> Bytes {
    #|  let out : Array[Byte] = []
    #|  let n = src.length()
    #|  let mut i = 0
    #|  while i < n {
    #|    let b = src[i]
    #|    let mut run = 1
    #|    while i + run < n && src[i + run] == b && run < 255 {
    #|      run += 1
    #|    }
    #|    out.push(run.to_byte())
    #|    out.push(b)
    #|    i += run
    #|  }
    #|  Bytes::from_array(out)
    #|}
    #|
    #|///|
    #|fn VsockHost::new() -> VsockHost {
    #|  { crc_table: make_crc32_table(), rx_queue: [], rx_head: 0, conns: [] }
    #|}
    #|
    #|///|
    #|fn put_u16_le(buf : FixedArray[Byte], off : Int, v : Int) -> Unit {
    #|  buf[off] = (v & 0xFF).to_byte()
    #|  buf[off + 1] = ((v >> 8) & 0xFF).to_byte()
    #|}
    #|
    #|///|
    #|fn put_u32_le(buf : FixedArray[Byte], off : Int, v : Int) -> Unit {
    #|  buf[off] = (v & 0xFF).to_byte()
    #|  buf[off + 1] = ((v >> 8) & 0xFF).to_byte()
    #|  buf[off + 2] = ((v >> 16) & 0xFF).to_byte()
    #|  buf[off + 3] = ((v >> 24) & 0xFF).to_byte()
    #|}
    #|
    #|///|
    #|fn put_u64_le(buf : FixedArray[Byte], off : Int, v : Int64) -> Unit {
    #|  put_u32_le(buf, off, v.to_int())
    #|  put_u32_le(buf, off + 4, (v >> 32).to_int())
    #|}
    #|
    #|///|
    #|fn ascii_bytes(s : String) -> Bytes {
    #|  let n = s.length()
    #|  let out = FixedArray::make(n, b'\x00')
    #|  for i = 0; i < n; i = i + 1 {
    #|    out[i] = (s[i].to_int() & 0xFF).to_byte()
    #|  }
    #|  Bytes::from_array(out)
    #|}
    #|
    #|///|
    #|fn hex_u32(v : UInt) -> String {
    #|  let digits = "0123456789abcdef"
    #|  let sb = StringBuilder(capacity=8)
    #|  for shift = 28; shift >= 0; shift = shift - 4 {
    #|    let nib = ((v >> shift) & 0xFU).reinterpret_as_int()
    #|    sb.write_char(digits[nib].to_int().unsafe_to_char())
    #|  }
    #|  sb.to_string()
    #|}
    #|
    #|///|
    #|fn VsockHost::enqueue_pkt(
    #|  self : VsockHost,
    #|  rt : @rt.Runtime,
    #|  dst_port : Int,
    #|  src_port : Int,
    #|  op : Int,
    #|  flags : Int,
    #|  fwd_cnt : Int,
    #|  payload : Bytes,
    #|) -> Unit {
    #|  let plen = payload.length()
    #|  let pkt = FixedArray::make(44 + plen, b'\x00')
    #|  put_u64_le(pkt, 0, VSOCK_HOST_CID)
    #|  put_u64_le(pkt, 8, VSOCK_GUEST_CID)
    #|  put_u32_le(pkt, 16, src_port)
    #|  put_u32_le(pkt, 20, dst_port)
    #|  put_u32_le(pkt, 24, plen)
    #|  put_u16_le(pkt, 28, VSOCK_TYPE_STREAM)
    #|  put_u16_le(pkt, 30, op)
    #|  put_u32_le(pkt, 32, flags)
    #|  put_u32_le(pkt, 36, VSOCK_BUF_ALLOC)
    #|  put_u32_le(pkt, 40, fwd_cnt)
    #|  for i = 0; i < plen; i = i + 1 {
    #|    pkt[44 + i] = payload[i]
    #|  }
    #|  self.rx_queue.push(Bytes::from_array(pkt))
    #|  let irq_addr = rt.g_3.to_int()
    #|  if irq_addr > 0 {
    #|    let cur = rt.mem.load_i32(irq_addr)
    #|    rt.mem.store_i32(irq_addr, cur | VSOCK_IRQ_BIT)
    #|  }
    #|}
    #|
    #|///|
    #|fn VsockHost::find_conn(
    #|  self : VsockHost,
    #|  guest_port : Int,
    #|  host_port : Int,
    #|) -> VsockConn? {
    #|  for c in self.conns {
    #|    if !c.closed && c.guest_port == guest_port && c.host_port == host_port {
    #|      return Some(c)
    #|    }
    #|  }
    #|  None
    #|}
    #|
    #|///|
    #|fn VsockHost::has_rx(self : VsockHost) -> Bool {
    #|  self.rx_head < self.rx_queue.length()
    #|}
    #|
    #|///|
    #|fn VsockHost::rx_len(self : VsockHost) -> Int {
    #|  if self.rx_head < self.rx_queue.length() {
    #|    self.rx_queue[self.rx_head].length()
    #|  } else {
    #|    0
    #|  }
    #|}
    #|
    #|///|
    #|fn VsockHost::recv(self : VsockHost, rt : @rt.Runtime, buf_ptr : Int64, max_len : Int) -> Int {
    #|  if self.rx_head >= self.rx_queue.length() {
    #|    return 0
    #|  }
    #|  let pkt = self.rx_queue[self.rx_head]
    #|  self.rx_head += 1
    #|  if self.rx_head >= self.rx_queue.length() {
    #|    self.rx_queue.clear()
    #|    self.rx_head = 0
    #|  }
    #|  let n = if pkt.length() < max_len { pkt.length() } else { max_len }
    #|  if buf_ptr != 0L && n > 0 {
    #|    rt.mem.write_slice(buf_ptr.to_int(), pkt, 0, n)
    #|  }
    #|  n
    #|}
    #|
    #|///|
    #|fn VsockHost::send(
    #|  self : VsockHost,
    #|  rt : @rt.Runtime,
    #|  hdr_ptr : Int64,
    #|  data_ptr : Int64,
    #|  data_len : Int,
    #|) -> Int {
    #|  let hp = hdr_ptr.to_int()
    #|  let src_port = rt.mem.load_i32(hp + 16)
    #|  let dst_port = rt.mem.load_i32(hp + 20)
    #|  let op = rt.mem.load_i16_u(hp + 30)
    #|  let flags = rt.mem.load_i32(hp + 32)
    #|
    #|  if op == VSOCK_OP_REQUEST {
    #|    if dst_port == 1000 || dst_port == 1001 || dst_port == 1002 || dst_port == 1003 {
    #|      let conn : VsockConn = {
    #|        guest_port: src_port,
    #|        host_port: dst_port,
    #|        fwd_cnt: 0,
    #|        crc: 0xFFFFFFFFU,
    #|        buf: [],
    #|        closed: false,
    #|      }
    #|      self.conns.push(conn)
    #|      self.enqueue_pkt(rt, src_port, dst_port, VSOCK_OP_RESPONSE, 0, 0, b"")
    #|      if dst_port == 1002 {
    #|        let pages = rt.mem.size()
    #|        let mib = (pages * 64) / 1024
    #|        let msg = "moon-linux Pure MoonBit AOT (wasm2moon)\nmem_pages=\{pages} (\{mib} MiB)\nservices=1000:echo,1001:moon-crc32,1002:moon-info,1003:moon-rle\n"
    #|        self.enqueue_pkt(rt, src_port, dst_port, VSOCK_OP_RW, 0, 0, ascii_bytes(msg))
    #|        self.enqueue_pkt(rt, src_port, dst_port, VSOCK_OP_SHUTDOWN, VSOCK_SHUTDOWN_SEND | VSOCK_SHUTDOWN_RCV, 0, b"")
    #|        conn.closed = true
    #|      }
    #|    } else {
    #|      self.enqueue_pkt(rt, src_port, dst_port, VSOCK_OP_RST, 0, 0, b"")
    #|    }
    #|    return 0
    #|  }
    #|
    #|  match self.find_conn(src_port, dst_port) {
    #|    None => {
    #|      if op != VSOCK_OP_RST {
    #|        self.enqueue_pkt(rt, src_port, dst_port, VSOCK_OP_RST, 0, 0, b"")
    #|      }
    #|      0
    #|    }
    #|    Some(conn) => {
    #|      if op == VSOCK_OP_RW {
    #|        if data_len > 0 && data_ptr != 0L {
    #|          let dp = data_ptr.to_int()
    #|          conn.fwd_cnt += data_len
    #|          if dst_port == 1000 {
    #|            let buf = FixedArray::make(data_len, b'\x00')
    #|            for i = 0; i < data_len; i = i + 1 {
    #|              buf[i] = rt.mem.data[dp + i]
    #|            }
    #|            self.enqueue_pkt(rt, src_port, dst_port, VSOCK_OP_RW, 0, conn.fwd_cnt, Bytes::from_array(buf))
    #|          } else if dst_port == 1001 {
    #|            let mut c = conn.crc
    #|            for i = 0; i < data_len; i = i + 1 {
    #|              let b = rt.mem.data[dp + i].to_int().reinterpret_as_uint()
    #|              let idx = ((c ^ b) & 0xFFU).reinterpret_as_int()
    #|              c = self.crc_table[idx] ^ (c >> 8)
    #|            }
    #|            conn.crc = c
    #|            self.enqueue_pkt(rt, src_port, dst_port, VSOCK_OP_CREDIT_UPDATE, 0, conn.fwd_cnt, b"")
    #|          } else if dst_port == 1003 {
    #|            for i = 0; i < data_len; i = i + 1 {
    #|              conn.buf.push(rt.mem.data[dp + i])
    #|            }
    #|            self.enqueue_pkt(rt, src_port, dst_port, VSOCK_OP_CREDIT_UPDATE, 0, conn.fwd_cnt, b"")
    #|          }
    #|        }
    #|      } else if op == VSOCK_OP_CREDIT_REQUEST {
    #|        self.enqueue_pkt(rt, src_port, dst_port, VSOCK_OP_CREDIT_UPDATE, 0, conn.fwd_cnt, b"")
    #|      } else if op == VSOCK_OP_SHUTDOWN {
    #|        if (flags & VSOCK_SHUTDOWN_SEND) != 0 {
    #|          if dst_port == 1001 {
    #|            let final_crc = conn.crc ^ 0xFFFFFFFFU
    #|            let resp = hex_u32(final_crc) + "\n"
    #|            self.enqueue_pkt(rt, src_port, dst_port, VSOCK_OP_RW, 0, conn.fwd_cnt, ascii_bytes(resp))
    #|          } else if dst_port == 1003 {
    #|            let comp = rle_compress_bytes(conn.buf)
    #|            self.enqueue_pkt(rt, src_port, dst_port, VSOCK_OP_RW, 0, conn.fwd_cnt, comp)
    #|          }
    #|          self.enqueue_pkt(rt, src_port, dst_port, VSOCK_OP_SHUTDOWN, VSOCK_SHUTDOWN_SEND | VSOCK_SHUTDOWN_RCV, conn.fwd_cnt, b"")
    #|          conn.closed = true
    #|        }
    #|      } else if op == VSOCK_OP_RST {
    #|        conn.closed = true
    #|      }
    #|      0
    #|    }
    #|  }
    #|}
    #|
  s
}

///|
fn boot_ffi_c() -> String {
  let s =
    #|#include <stdio.h>
    #|#include <stdlib.h>
    #|#include <string.h>
    #|#include <time.h>
    #|#include <stdint.h>
    #|#include <pthread.h>
    #|#include <unistd.h>
    #|#include <poll.h>
    #|#include <fcntl.h>
    #|#include "moonbit.h"
    #|
    #|moonbit_bytes_t boot_read_file(moonbit_bytes_t path_bytes) {
    #|  int32_t plen = Moonbit_array_length(path_bytes);
    #|  char *path = (char *)malloc((size_t)plen + 1);
    #|  memcpy(path, path_bytes, (size_t)plen);
    #|  path[plen] = '\0';
    #|  FILE *f = fopen(path, "rb");
    #|  free(path);
    #|  if (!f) return moonbit_make_bytes(0, 0);
    #|  fseek(f, 0, SEEK_END);
    #|  long sz = ftell(f);
    #|  fseek(f, 0, SEEK_SET);
    #|  if (sz <= 0) { fclose(f); return moonbit_make_bytes(0, 0); }
    #|  moonbit_bytes_t buf = moonbit_make_bytes((int32_t)sz, 0);
    #|  size_t n = fread(buf, 1, (size_t)sz, f);
    #|  (void)n;
    #|  fclose(f);
    #|  return buf;
    #|}
    #|
    #|int32_t boot_blk_open(moonbit_bytes_t path_bytes) {
    #|  int32_t plen = Moonbit_array_length(path_bytes);
    #|  char *path = (char *)malloc((size_t)plen + 1);
    #|  memcpy(path, path_bytes, (size_t)plen);
    #|  path[plen] = '\0';
    #|  int fd = open(path, O_RDWR);
    #|  free(path);
    #|  return (int32_t)fd;
    #|}
    #|
    #|int32_t boot_blk_pwrite_slice(
    #|  int32_t fd,
    #|  int64_t disk_off,
    #|  moonbit_bytes_t data,
    #|  int32_t src_off,
    #|  int32_t len
    #|) {
    #|  if (fd < 0 || len <= 0) return 0;
    #|  size_t written = 0;
    #|  while (written < (size_t)len) {
    #|    ssize_t n = pwrite(
    #|      fd,
    #|      (const uint8_t *)data + src_off + written,
    #|      (size_t)len - written,
    #|      (off_t)(disk_off + (int64_t)written)
    #|    );
    #|    if (n <= 0) return -1;
    #|    written += (size_t)n;
    #|  }
    #|  return (int32_t)written;
    #|}
    #|
    #|int32_t boot_blk_pwrite_zero(int32_t fd, int64_t disk_off, int32_t len) {
    #|  if (fd < 0 || len <= 0) return 0;
    #|  uint8_t zeros[4096];
    #|  memset(zeros, 0, sizeof(zeros));
    #|  size_t done = 0;
    #|  while (done < (size_t)len) {
    #|    size_t chunk = (size_t)len - done;
    #|    if (chunk > sizeof(zeros)) chunk = sizeof(zeros);
    #|    ssize_t n = pwrite(fd, zeros, chunk, (off_t)(disk_off + (int64_t)done));
    #|    if (n <= 0) return -1;
    #|    done += (size_t)n;
    #|  }
    #|  return 0;
    #|}
    #|
    #|int32_t boot_blk_fsync(int32_t fd) {
    #|  if (fd < 0) return 0;
    #|  return fsync(fd);
    #|}
    #|
    #|void boot_write_stdout(moonbit_bytes_t data, int32_t len) {
    #|  if (len > 0) {
    #|    fwrite(data, 1, (size_t)len, stdout);
    #|    fflush(stdout);
    #|  }
    #|}
    #|
    #|int64_t boot_clock_ns(int32_t clock_id) {
    #|  struct timespec ts;
    #|  clock_gettime(clock_id == 0 ? CLOCK_REALTIME : CLOCK_MONOTONIC, &ts);
    #|  return (int64_t)ts.tv_sec * 1000000000LL + (int64_t)ts.tv_nsec;
    #|}
    #|
    #|moonbit_bytes_t boot_read_stdin(int32_t max_len) {
    #|  if (max_len <= 0) return moonbit_make_bytes(0, 0);
    #|  struct pollfd pfd;
    #|  pfd.fd = 0;
    #|  pfd.events = POLLIN;
    #|  pfd.revents = 0;
    #|  int r = poll(&pfd, 1, 0);
    #|  if (r <= 0 || !(pfd.revents & POLLIN)) {
    #|    return moonbit_make_bytes(0, 0);
    #|  }
    #|  if (max_len > 4096) max_len = 4096;
    #|  uint8_t tmp[4096];
    #|  ssize_t n = read(0, tmp, (size_t)max_len);
    #|  if (n <= 0) return moonbit_make_bytes(0, 0);
    #|  moonbit_bytes_t out = moonbit_make_bytes((int32_t)n, 0);
    #|  memcpy(out, tmp, (size_t)n);
    #|  return out;
    #|}
    #|
    #|int32_t boot_poll_stdin(int32_t timeout_ms) {
    #|  struct pollfd pfd;
    #|  pfd.fd = 0;
    #|  pfd.events = POLLIN;
    #|  pfd.revents = 0;
    #|  int r = poll(&pfd, 1, timeout_ms);
    #|  return (r > 0 && (pfd.revents & POLLIN)) ? 1 : 0;
    #|}
    #|
    #|void boot_exit(int32_t code) {
    #|  fflush(stdout);
    #|  exit(code);
    #|}
    #|
    #|typedef void (*fork_fn_t)(int64_t prev, int64_t next);
    #|
    #|typedef struct Task {
    #|  int64_t id;
    #|  pthread_t tid;
    #|  pthread_cond_t cv;
    #|  int runnable;
    #|  int dead;
    #|  int is_main;
    #|  int64_t from_prev;
    #|  struct Task *next;
    #|} Task;
    #|
    #|static pthread_mutex_t g_sched_mu = PTHREAD_MUTEX_INITIALIZER;
    #|static Task *g_tasks = NULL;
    #|static Task *g_current = NULL;
    #|static fork_fn_t g_fork_fn = NULL;
    #|static int g_shutdown = 0;
    #|
    #|static Task *find_task_locked(int64_t id) {
    #|  for (Task *t = g_tasks; t != NULL; t = t->next) {
    #|    if (t->id == id) return t;
    #|  }
    #|  return NULL;
    #|}
    #|
    #|static void remove_task_locked(Task *target) {
    #|  Task **pp = &g_tasks;
    #|  while (*pp) {
    #|    if (*pp == target) {
    #|      *pp = target->next;
    #|      return;
    #|    }
    #|    pp = &(*pp)->next;
    #|  }
    #|}
    #|
    #|static Task *alloc_task_locked(int64_t id, int is_main) {
    #|  Task *t = (Task *)calloc(1, sizeof(Task));
    #|  t->id = id;
    #|  t->is_main = is_main;
    #|  pthread_cond_init(&t->cv, NULL);
    #|  t->next = g_tasks;
    #|  g_tasks = t;
    #|  return t;
    #|}
    #|
    #|static void *task_trampoline(void *arg) {
    #|  Task *self = (Task *)arg;
    #|  pthread_mutex_lock(&g_sched_mu);
    #|  while (!self->runnable && !g_shutdown) {
    #|    pthread_cond_wait(&self->cv, &g_sched_mu);
    #|  }
    #|  if (g_shutdown) {
    #|    pthread_mutex_unlock(&g_sched_mu);
    #|    return NULL;
    #|  }
    #|  g_current = self;
    #|  int64_t prev = self->from_prev;
    #|  int64_t next = self->id;
    #|  pthread_mutex_unlock(&g_sched_mu);
    #|
    #|  if (g_fork_fn) {
    #|    g_fork_fn(prev, next);
    #|  }
    #|
    #|  pthread_mutex_lock(&g_sched_mu);
    #|  remove_task_locked(self);
    #|  pthread_mutex_unlock(&g_sched_mu);
    #|  pthread_cond_destroy(&self->cv);
    #|  free(self);
    #|  return NULL;
    #|}
    #|
    #|void boot_sched_init(fork_fn_t fork_fn) {
    #|  pthread_mutex_lock(&g_sched_mu);
    #|  g_fork_fn = fork_fn;
    #|  g_shutdown = 0;
    #|  if (!g_current) {
    #|    Task *main_t = alloc_task_locked(0, 1);
    #|    main_t->runnable = 1;
    #|    g_current = main_t;
    #|  }
    #|  pthread_mutex_unlock(&g_sched_mu);
    #|}
    #|
    #|int64_t boot_wasm_switch_to(
    #|  int64_t prev,
    #|  int64_t next,
    #|  int32_t is_new,
    #|  int32_t prev_dead
    #|) {
    #|  pthread_mutex_lock(&g_sched_mu);
    #|
    #|  Task *cur = g_current;
    #|  if (!cur) {
    #|    cur = alloc_task_locked(prev, 1);
    #|    g_current = cur;
    #|  }
    #|  if (cur->id == 0 && prev != 0) {
    #|    cur->id = prev;
    #|  }
    #|
    #|  if (prev_dead) {
    #|    cur->dead = 1;
    #|    remove_task_locked(cur);
    #|  } else {
    #|    cur->runnable = 0;
    #|  }
    #|
    #|  Task *nxt = find_task_locked(next);
    #|  if (is_new || !nxt) {
    #|    if (nxt) {
    #|      remove_task_locked(nxt);
    #|    }
    #|    nxt = alloc_task_locked(next, 0);
    #|    nxt->from_prev = prev;
    #|    nxt->runnable = 1;
    #|
    #|    pthread_attr_t attr;
    #|    pthread_attr_init(&attr);
    #|    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    #|    pthread_attr_setstacksize(&attr, 2 * 1024 * 1024);
    #|    pthread_create(&nxt->tid, &attr, task_trampoline, nxt);
    #|    pthread_attr_destroy(&attr);
    #|  } else {
    #|    nxt->from_prev = prev;
    #|    nxt->runnable = 1;
    #|    pthread_cond_signal(&nxt->cv);
    #|  }
    #|
    #|  if (prev_dead) {
    #|    int is_main = cur->is_main;
    #|    pthread_mutex_unlock(&g_sched_mu);
    #|    if (!is_main) {
    #|      pthread_cond_destroy(&cur->cv);
    #|      free(cur);
    #|      pthread_exit(NULL);
    #|    }
    #|    pthread_mutex_lock(&g_sched_mu);
    #|    while (!g_shutdown) {
    #|      pthread_cond_wait(&cur->cv, &g_sched_mu);
    #|    }
    #|    pthread_mutex_unlock(&g_sched_mu);
    #|    return prev;
    #|  }
    #|
    #|  while (!cur->runnable && !g_shutdown) {
    #|    pthread_cond_wait(&cur->cv, &g_sched_mu);
    #|  }
    #|  g_current = cur;
    #|  int64_t ret = cur->from_prev;
    #|  pthread_mutex_unlock(&g_sched_mu);
    #|  return ret;
    #|}
    #|
    #|void boot_pin_immortal(void *ptr) {
    #|  if (!ptr) return;
    #|  struct moonbit_object *h = Moonbit_object_header(ptr);
    #|  h->rc = (h->rc & 0x1f) | ((int32_t)(-1) << 5);
    #|}
    #|
    #|void boot_pin_immortal_mem_all(void *mem_ptr) {
    #|  if (!mem_ptr) return;
    #|  boot_pin_immortal(mem_ptr);
    #|  void *data_ptr = *(void **)mem_ptr;
    #|  if (data_ptr) boot_pin_immortal(data_ptr);
    #|}
    #|
  s
}
