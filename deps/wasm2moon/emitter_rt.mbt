///|
pub(all) struct TranspileConfig {
  mod_name : String
  chunk_size : Int32
  external_data_threshold : Int32 // bytes; if total data > threshold, emit data.bin
  enable_dce : Bool
  enable_opt : Bool
  enable_recover : Bool
  override_funcs : Array[String]
  drop_overridden_bodies : Bool
}

///|
pub fn TranspileConfig::default(mod_name : String) -> TranspileConfig {
  {
    mod_name,
    chunk_size: 250,
    external_data_threshold: 65536,
    enable_dce: true,
    enable_opt: true,
    enable_recover: true,
    override_funcs: [],
    drop_overridden_bodies: false,
  }
}

///|
pub(all) struct GeneratedFile {
  path : String
  content : String
}

///|
pub(all) struct TranspileOutput {
  files : Array[GeneratedFile]
  data_bin : Bytes?
  stats : TranspileStats
}

///|
pub(all) struct TranspileStats {
  num_imports : Int32
  num_defined_funcs : Int32
  num_dropped_funcs : Int32
  num_overridden_funcs : Int32
  num_chunks : Int32
  num_canonical_sigs : Int32
  total_data_bytes : Int32
  opt_mem_addr_elided : Int32
  opt_mem_bce_elided : Int32
  opt_mem_dom_bce_elided : Int32
  opt_div_trap_elided : Int32
  opt_atomic_align_elided : Int32
  opt_b2i_elided : Int32
  opt_stack_flushes_elided : Int32
  opt_recover_r01_applied : Int32
  opt_recover_r02_applied : Int32
  opt_recover_r03_applied : Int32
  opt_recover_r04_applied : Int32
  opt_recover_r05_applied : Int32
  opt_recover_if_expr_applied : Int32
  opt_recover_candidates : Int32
  opt_recover_rejected : Int32
  direct_intra_chunk_calls : Int32
  indirect_cross_chunk_calls : Int32
}

///|
fn valtype_to_mbt(vt : ValType) -> String {
  match vt {
    I32 => "Int"
    I64 => "Int64"
    F32 => "Float"
    F64 => "Double"
    FuncRef | ExternRef => "Int"
    V128 => "Int"
  }
}

///|
fn valtype_zero(vt : ValType) -> String {
  match vt {
    I32 => "0"
    I64 => "0L"
    F32 => "0.0F"
    F64 => "0.0"
    FuncRef | ExternRef => "-1"
    V128 => "0"
  }
}

///|
fn valtype_tag(vt : ValType) -> String {
  match vt {
    I32 => "i32"
    I64 => "i64"
    F32 => "f32"
    F64 => "f64"
    FuncRef => "fr"
    ExternRef => "er"
    V128 => "v128"
  }
}

///|
fn sig_key(ft : FuncType) -> String {
  let sb = StringBuilder(capacity=32)
  for p in ft.params {
    sb.write_string(valtype_tag(p))
    sb.write_char('_')
  }
  sb.write_string("to")
  for r in ft.results {
    sb.write_char('_')
    sb.write_string(valtype_tag(r))
  }
  sb.to_string()
}

///|
fn results_to_mbt(results : Array[ValType]) -> String {
  match results.length() {
    0 => "Unit"
    1 => valtype_to_mbt(results[0])
    _ => {
      let sb = StringBuilder(capacity=32)
      sb.write_char('(')
      for i = 0; i < results.length(); i = i + 1 {
        if i > 0 {
          sb.write_string(", ")
        }
        sb.write_string(valtype_to_mbt(results[i]))
      }
      sb.write_char(')')
      sb.to_string()
    }
  }
}

///|
fn fn_type_to_mbt(ft : FuncType, rt_prefix : String) -> String {
  let sb = StringBuilder(capacity=64)
  sb.write_char('(')
  sb.write_string(rt_prefix)
  sb.write_string("Runtime")
  for p in ft.params {
    sb.write_string(", ")
    sb.write_string(valtype_to_mbt(p))
  }
  sb.write_string(") -> ")
  sb.write_string(results_to_mbt(ft.results))
  sb.to_string()
}

///|
fn sanitize_ident(s : String) -> String {
  let sb = StringBuilder(capacity=s.length() + 4)
  for ch in s {
    if (ch >= 'a' && ch <= 'z') ||
      (ch >= 'A' && ch <= 'Z') ||
      (ch >= '0' && ch <= '9') ||
      ch == '_' {
      sb.write_char(ch)
    } else {
      sb.write_char('_')
    }
  }
  let res = sb.to_string()
  if res.length() == 0 {
    return "item"
  }
  let first = res[0]
  if (first >= '0' && first <= '9') || (first >= 'A' && first <= 'Z') {
    "w_" + res
  } else if res == "_" ||
    res == "fn" ||
    res == "let" ||
    res == "mut" ||
    res == "if" ||
    res == "else" ||
    res == "while" ||
    res == "for" ||
    res == "loop" ||
    res == "match" ||
    res == "return" ||
    res == "break" ||
    res == "continue" ||
    res == "type" ||
    res == "struct" ||
    res == "enum" ||
    res == "trait" ||
    res == "impl" ||
    res == "pub" ||
    res == "priv" ||
    res == "in" ||
    res == "as" ||
    res == "is" ||
    res == "try" ||
    res == "catch" ||
    res == "raise" ||
    res == "test" ||
    res == "init" ||
    res == "main" ||
    res == "and" ||
    res == "or" ||
    res == "not" ||
    res == "const" ||
    res == "extern" ||
    res == "import" ||
    res == "export" ||
    res == "guard" ||
    res == "derive" ||
    res == "suberror" ||
    res == "noraise" ||
    res == "async" ||
    res == "with" ||
    res == "where" ||
    res == "using" ||
    res == "readonly" ||
    res == "local" ||
    res == "ref" ||
    res == "self" ||
    res == "super" ||
    res == "true" ||
    res == "false" ||
    res == "module" ||
    res == "package" ||
    res == "interface" ||
    res == "open" ||
    res == "defer" {
    "w_" + res
  } else {
    res
  }
}

///|
fn emit_rt_memory() -> String {
  (
    #|///|
    #|pub(all) struct Memory {
    #|  mut data : FixedArray[Byte]
    #|  mut pages : Int
    #|  mut byte_len : Int
    #|  max_pages : Int
    #|}
    #|
    #|///|
    #|pub fn Memory::new(min_pages : Int, max_pages : Int) -> Memory {
    #|  let size = min_pages * 65536
    #|  { data: FixedArray::make(size, b'\x00'), pages: min_pages, byte_len: size, max_pages }
    #|}
    #|
    #|///|
    #|pub fn Memory::size(self : Memory) -> Int {
    #|  self.pages
    #|}
    #|
    #|///|
    #|pub fn mem_addr(base : Int, offset : Int) -> Int {
    #|  let sum = base.reinterpret_as_uint().to_uint64() + offset.reinterpret_as_uint().to_uint64()
    #|  if sum > 0x7FFFFFFFUL {
    #|    abort("wasm trap: out of bounds memory access")
    #|  }
    #|  sum.to_int()
    #|}
    #|
    #|///|
    #|pub fn Memory::grow(self : Memory, delta : Int) -> Int {
    #|  let old_pages = self.pages
    #|  let d = delta.reinterpret_as_uint().to_uint64()
    #|  let new_pages_u = old_pages.to_uint64() + d
    #|  if new_pages_u > self.max_pages.to_uint64() || new_pages_u > 65536UL {
    #|    return -1
    #|  }
    #|  let new_pages = new_pages_u.to_int()
    #|  if delta == 0 {
    #|    return old_pages
    #|  }
    #|  let new_len = new_pages * 65536
    #|  let new_data = FixedArray::make(new_len, b'\x00')
    #|  let old_len = self.byte_len
    #|  if old_len > 0 {
    #|    self.data.blit_to(new_data, len=old_len)
    #|  }
    #|  self.data = new_data
    #|  self.pages = new_pages
    #|  self.byte_len = new_len
    #|  old_pages
    #|}
    #|
    #|///|
    #|pub fn Memory::write_bytes(self : Memory, offset : Int, src : Bytes) -> Unit {
    #|  let n = src.length()
    #|  let off_u = offset.reinterpret_as_uint().to_uint64()
    #|  if off_u + n.to_uint64() > self.byte_len.to_uint64() {
    #|    abort("wasm trap: out of bounds memory access")
    #|  }
    #|  for i = 0; i < n; i = i + 1 {
    #|    self.data[offset + i] = src[i]
    #|  }
    #|}
    #|
    #|///|
    #|pub fn Memory::write_slice(
    #|  self : Memory,
    #|  dst_off : Int,
    #|  src : Bytes,
    #|  src_off : Int,
    #|  len : Int,
    #|) -> Unit {
    #|  let d_u = dst_off.reinterpret_as_uint().to_uint64()
    #|  let s_u = src_off.reinterpret_as_uint().to_uint64()
    #|  let n_u = len.reinterpret_as_uint().to_uint64()
    #|  if d_u + n_u > self.byte_len.to_uint64() || s_u + n_u > src.length().to_uint64() {
    #|    abort("wasm trap: out of bounds memory access")
    #|  }
    #|  for i = 0; i < len; i = i + 1 {
    #|    self.data[dst_off + i] = src[src_off + i]
    #|  }
    #|}
    #|
    #|///|
    #|pub fn Memory::copy(self : Memory, dst : Int, src : Int, len : Int) -> Unit {
    #|  let d_u = dst.reinterpret_as_uint().to_uint64()
    #|  let s_u = src.reinterpret_as_uint().to_uint64()
    #|  let n_u = len.reinterpret_as_uint().to_uint64()
    #|  let m_u = self.byte_len.to_uint64()
    #|  if d_u + n_u > m_u || s_u + n_u > m_u {
    #|    abort("wasm trap: out of bounds memory access")
    #|  }
    #|  if len == 0 {
    #|    return
    #|  }
    #|  self.data.blit_to(self.data, len~, src_offset=src, dst_offset=dst)
    #|}
    #|
    #|///|
    #|pub fn Memory::fill(self : Memory, dst : Int, val : Int, len : Int) -> Unit {
    #|  let d_u = dst.reinterpret_as_uint().to_uint64()
    #|  let n_u = len.reinterpret_as_uint().to_uint64()
    #|  let end_u = d_u + n_u
    #|  if end_u > self.byte_len.to_uint64() {
    #|    abort("wasm trap: out of bounds memory access")
    #|  }
    #|  if len == 0 {
    #|    return
    #|  }
    #|  let b = (val & 0xFF).to_byte()
    #|  if end_u <= 0x7FFFFFFFUL {
    #|    self.data.fill(b, start=dst, end=dst + len)
    #|  } else {
    #|    let last = (end_u - 1UL).to_int()
    #|    if last > dst {
    #|      self.data.fill(b, start=dst, end=last)
    #|    }
    #|    self.data[last] = b
    #|  }
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i8_u_unchecked(self : Memory, addr : Int) -> Int {
    #|  self.data.unsafe_get(addr).to_int()
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i8_s_unchecked(self : Memory, addr : Int) -> Int {
    #|  let v = self.data.unsafe_get(addr).to_int()
    #|  if (v & 0x80) != 0 { v | -256 } else { v }
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i16_u_unchecked(self : Memory, addr : Int) -> Int {
    #|  let d = self.data
    #|  d.unsafe_get(addr).to_int() | (d.unsafe_get(addr + 1).to_int() << 8)
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i16_s_unchecked(self : Memory, addr : Int) -> Int {
    #|  let v = self.load_i16_u_unchecked(addr)
    #|  if (v & 0x8000) != 0 { v | -65536 } else { v }
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i32_unchecked(self : Memory, addr : Int) -> Int {
    #|  let d = self.data
    #|  d.unsafe_get(addr).to_int() |
    #|  (d.unsafe_get(addr + 1).to_int() << 8) |
    #|  (d.unsafe_get(addr + 2).to_int() << 16) |
    #|  (d.unsafe_get(addr + 3).to_int() << 24)
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64_unchecked(self : Memory, addr : Int) -> Int64 {
    #|  let d = self.data
    #|  let lo = (
    #|    d.unsafe_get(addr).to_int() |
    #|    (d.unsafe_get(addr + 1).to_int() << 8) |
    #|    (d.unsafe_get(addr + 2).to_int() << 16) |
    #|    (d.unsafe_get(addr + 3).to_int() << 24)
    #|  ).reinterpret_as_uint().to_uint64().reinterpret_as_int64()
    #|  let hi = (
    #|    d.unsafe_get(addr + 4).to_int() |
    #|    (d.unsafe_get(addr + 5).to_int() << 8) |
    #|    (d.unsafe_get(addr + 6).to_int() << 16) |
    #|    (d.unsafe_get(addr + 7).to_int() << 24)
    #|  ).to_int64()
    #|  lo | (hi << 32)
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64_8_u_unchecked(self : Memory, addr : Int) -> Int64 {
    #|  self.load_i8_u_unchecked(addr).to_int64()
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64_8_s_unchecked(self : Memory, addr : Int) -> Int64 {
    #|  self.load_i8_s_unchecked(addr).to_int64()
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64_16_u_unchecked(self : Memory, addr : Int) -> Int64 {
    #|  self.load_i16_u_unchecked(addr).to_int64()
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64_16_s_unchecked(self : Memory, addr : Int) -> Int64 {
    #|  self.load_i16_s_unchecked(addr).to_int64()
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64_32_u_unchecked(self : Memory, addr : Int) -> Int64 {
    #|  self.load_i32_unchecked(addr).reinterpret_as_uint().to_uint64().reinterpret_as_int64()
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64_32_s_unchecked(self : Memory, addr : Int) -> Int64 {
    #|  self.load_i32_unchecked(addr).to_int64()
    #|}
    #|
    #|///|
    #|pub fn Memory::load_f32_unchecked(self : Memory, addr : Int) -> Float {
    #|  Float::reinterpret_from_int(self.load_i32_unchecked(addr))
    #|}
    #|
    #|///|
    #|pub fn Memory::load_f64_unchecked(self : Memory, addr : Int) -> Double {
    #|  self.load_i64_unchecked(addr).reinterpret_as_double()
    #|}
    #|
    #|///|
    #|pub fn Memory::store_8_unchecked(self : Memory, addr : Int, val : Int) -> Unit {
    #|  self.data.unsafe_set(addr, (val & 0xFF).to_byte())
    #|}
    #|
    #|///|
    #|pub fn Memory::store_16_unchecked(self : Memory, addr : Int, val : Int) -> Unit {
    #|  self.data.unsafe_write_uint16_le(addr, (val & 0xFFFF).to_uint16())
    #|}
    #|
    #|///|
    #|pub fn Memory::store_i32_unchecked(self : Memory, addr : Int, val : Int) -> Unit {
    #|  self.data.unsafe_write_uint32_le(addr, val.reinterpret_as_uint())
    #|}
    #|
    #|///|
    #|pub fn Memory::store_i64_unchecked(self : Memory, addr : Int, val : Int64) -> Unit {
    #|  self.data.unsafe_write_uint64_le(addr, val.reinterpret_as_uint64())
    #|}
    #|
    #|///|
    #|pub fn Memory::store_f32_unchecked(self : Memory, addr : Int, val : Float) -> Unit {
    #|  self.store_i32_unchecked(addr, val.reinterpret_as_int())
    #|}
    #|
    #|///|
    #|pub fn Memory::store_f64_unchecked(self : Memory, addr : Int, val : Double) -> Unit {
    #|  self.store_i64_unchecked(addr, val.reinterpret_as_int64())
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i8_u(self : Memory, addr : Int) -> Int {
    #|  let limit = self.byte_len - 1
    #|  if limit < 0 || addr.reinterpret_as_uint() > limit.reinterpret_as_uint() {
    #|    abort("wasm trap: out of bounds memory access")
    #|  }
    #|  self.load_i8_u_unchecked(addr)
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i8_s(self : Memory, addr : Int) -> Int {
    #|  let v = self.load_i8_u(addr)
    #|  if (v & 0x80) != 0 { v | -256 } else { v }
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i16_u(self : Memory, addr : Int) -> Int {
    #|  let limit = self.byte_len - 2
    #|  if limit < 0 || addr.reinterpret_as_uint() > limit.reinterpret_as_uint() {
    #|    abort("wasm trap: out of bounds memory access")
    #|  }
    #|  self.load_i16_u_unchecked(addr)
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i16_s(self : Memory, addr : Int) -> Int {
    #|  let v = self.load_i16_u(addr)
    #|  if (v & 0x8000) != 0 { v | -65536 } else { v }
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i32(self : Memory, addr : Int) -> Int {
    #|  let limit = self.byte_len - 4
    #|  if limit < 0 || addr.reinterpret_as_uint() > limit.reinterpret_as_uint() {
    #|    abort("wasm trap: out of bounds memory access")
    #|  }
    #|  self.load_i32_unchecked(addr)
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64(self : Memory, addr : Int) -> Int64 {
    #|  let limit = self.byte_len - 8
    #|  if limit < 0 || addr.reinterpret_as_uint() > limit.reinterpret_as_uint() {
    #|    abort("wasm trap: out of bounds memory access")
    #|  }
    #|  self.load_i64_unchecked(addr)
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64_8_u(self : Memory, addr : Int) -> Int64 {
    #|  self.load_i8_u(addr).to_int64()
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64_8_s(self : Memory, addr : Int) -> Int64 {
    #|  self.load_i8_s(addr).to_int64()
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64_16_u(self : Memory, addr : Int) -> Int64 {
    #|  self.load_i16_u(addr).to_int64()
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64_16_s(self : Memory, addr : Int) -> Int64 {
    #|  self.load_i16_s(addr).to_int64()
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64_32_u(self : Memory, addr : Int) -> Int64 {
    #|  self.load_i32(addr).reinterpret_as_uint().to_uint64().reinterpret_as_int64()
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64_32_s(self : Memory, addr : Int) -> Int64 {
    #|  self.load_i32(addr).to_int64()
    #|}
    #|
    #|///|
    #|pub fn Memory::load_f32(self : Memory, addr : Int) -> Float {
    #|  Float::reinterpret_from_int(self.load_i32(addr))
    #|}
    #|
    #|///|
    #|pub fn Memory::load_f64(self : Memory, addr : Int) -> Double {
    #|  self.load_i64(addr).reinterpret_as_double()
    #|}
    #|
    #|///|
    #|pub fn Memory::store_8(self : Memory, addr : Int, val : Int) -> Unit {
    #|  let limit = self.byte_len - 1
    #|  if limit < 0 || addr.reinterpret_as_uint() > limit.reinterpret_as_uint() {
    #|    abort("wasm trap: out of bounds memory access")
    #|  }
    #|  self.store_8_unchecked(addr, val)
    #|}
    #|
    #|///|
    #|pub fn Memory::store_16(self : Memory, addr : Int, val : Int) -> Unit {
    #|  let limit = self.byte_len - 2
    #|  if limit < 0 || addr.reinterpret_as_uint() > limit.reinterpret_as_uint() {
    #|    abort("wasm trap: out of bounds memory access")
    #|  }
    #|  self.store_16_unchecked(addr, val)
    #|}
    #|
    #|///|
    #|pub fn Memory::store_i32(self : Memory, addr : Int, val : Int) -> Unit {
    #|  let limit = self.byte_len - 4
    #|  if limit < 0 || addr.reinterpret_as_uint() > limit.reinterpret_as_uint() {
    #|    abort("wasm trap: out of bounds memory access")
    #|  }
    #|  self.store_i32_unchecked(addr, val)
    #|}
    #|
    #|///|
    #|pub fn Memory::store_i64(self : Memory, addr : Int, val : Int64) -> Unit {
    #|  let limit = self.byte_len - 8
    #|  if limit < 0 || addr.reinterpret_as_uint() > limit.reinterpret_as_uint() {
    #|    abort("wasm trap: out of bounds memory access")
    #|  }
    #|  self.store_i64_unchecked(addr, val)
    #|}
    #|
    #|///|
    #|pub fn Memory::store_f32(self : Memory, addr : Int, val : Float) -> Unit {
    #|  self.store_i32(addr, val.reinterpret_as_int())
    #|}
    #|
    #|///|
    #|pub fn Memory::store_f64(self : Memory, addr : Int, val : Double) -> Unit {
    #|  self.store_i64(addr, val.reinterpret_as_int64())
    #|}
    #|
    #|///|
    #|fn check_atomic_align(addr : Int, mask : Int) -> Unit {
    #|  if (addr & mask) != 0 {
    #|    abort("wasm trap: unaligned atomic")
    #|  }
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_fence(self : Memory) -> Unit {
    #|  ignore(self)
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_notify(self : Memory, addr : Int, _count : Int) -> Int {
    #|  check_atomic_align(addr, 3)
    #|  let _ = self.load_i32(addr)
    #|  0
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_wait32(
    #|  self : Memory,
    #|  addr : Int,
    #|  expected : Int,
    #|  _timeout : Int64,
    #|) -> Int {
    #|  check_atomic_align(addr, 3)
    #|  if self.load_i32(addr) != expected { 1 } else { 2 }
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_wait64(
    #|  self : Memory,
    #|  addr : Int,
    #|  expected : Int64,
    #|  _timeout : Int64,
    #|) -> Int {
    #|  check_atomic_align(addr, 7)
    #|  if self.load_i64(addr) != expected { 1 } else { 2 }
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_load_i32(self : Memory, addr : Int) -> Int {
    #|  check_atomic_align(addr, 3)
    #|  self.load_i32(addr)
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_load_i64(self : Memory, addr : Int) -> Int64 {
    #|  check_atomic_align(addr, 7)
    #|  self.load_i64(addr)
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_load_i8_u(self : Memory, addr : Int) -> Int {
    #|  self.load_i8_u(addr)
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_load_i16_u(self : Memory, addr : Int) -> Int {
    #|  check_atomic_align(addr, 1)
    #|  self.load_i16_u(addr)
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_load_i64_8_u(self : Memory, addr : Int) -> Int64 {
    #|  self.load_i64_8_u(addr)
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_load_i64_16_u(self : Memory, addr : Int) -> Int64 {
    #|  check_atomic_align(addr, 1)
    #|  self.load_i64_16_u(addr)
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_load_i64_32_u(self : Memory, addr : Int) -> Int64 {
    #|  check_atomic_align(addr, 3)
    #|  self.load_i64_32_u(addr)
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_store_i32(self : Memory, addr : Int, val : Int) -> Unit {
    #|  check_atomic_align(addr, 3)
    #|  self.store_i32(addr, val)
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_store_i64(self : Memory, addr : Int, val : Int64) -> Unit {
    #|  check_atomic_align(addr, 7)
    #|  self.store_i64(addr, val)
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_store_8(self : Memory, addr : Int, val : Int) -> Unit {
    #|  self.store_8(addr, val)
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_store_16(self : Memory, addr : Int, val : Int) -> Unit {
    #|  check_atomic_align(addr, 1)
    #|  self.store_16(addr, val)
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw_add_i32(self : Memory, addr : Int, val : Int) -> Int {
    #|  check_atomic_align(addr, 3)
    #|  let old = self.load_i32(addr)
    #|  self.store_i32(addr, old + val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw_add_i64(self : Memory, addr : Int, val : Int64) -> Int64 {
    #|  check_atomic_align(addr, 7)
    #|  let old = self.load_i64(addr)
    #|  self.store_i64(addr, old + val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw8_add_u(self : Memory, addr : Int, val : Int) -> Int {
    #|  let old = self.load_i8_u(addr)
    #|  self.store_8(addr, old + val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw16_add_u(self : Memory, addr : Int, val : Int) -> Int {
    #|  check_atomic_align(addr, 1)
    #|  let old = self.load_i16_u(addr)
    #|  self.store_16(addr, old + val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw32_add_u(self : Memory, addr : Int, val : Int64) -> Int64 {
    #|  check_atomic_align(addr, 3)
    #|  let old = self.load_i64_32_u(addr)
    #|  self.store_i32(addr, (old + val).to_int())
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw_sub_i32(self : Memory, addr : Int, val : Int) -> Int {
    #|  check_atomic_align(addr, 3)
    #|  let old = self.load_i32(addr)
    #|  self.store_i32(addr, old - val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw_sub_i64(self : Memory, addr : Int, val : Int64) -> Int64 {
    #|  check_atomic_align(addr, 7)
    #|  let old = self.load_i64(addr)
    #|  self.store_i64(addr, old - val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw8_sub_u(self : Memory, addr : Int, val : Int) -> Int {
    #|  let old = self.load_i8_u(addr)
    #|  self.store_8(addr, old - val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw16_sub_u(self : Memory, addr : Int, val : Int) -> Int {
    #|  check_atomic_align(addr, 1)
    #|  let old = self.load_i16_u(addr)
    #|  self.store_16(addr, old - val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw32_sub_u(self : Memory, addr : Int, val : Int64) -> Int64 {
    #|  check_atomic_align(addr, 3)
    #|  let old = self.load_i64_32_u(addr)
    #|  self.store_i32(addr, (old - val).to_int())
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw_and_i32(self : Memory, addr : Int, val : Int) -> Int {
    #|  check_atomic_align(addr, 3)
    #|  let old = self.load_i32(addr)
    #|  self.store_i32(addr, old & val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw_and_i64(self : Memory, addr : Int, val : Int64) -> Int64 {
    #|  check_atomic_align(addr, 7)
    #|  let old = self.load_i64(addr)
    #|  self.store_i64(addr, old & val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw8_and_u(self : Memory, addr : Int, val : Int) -> Int {
    #|  let old = self.load_i8_u(addr)
    #|  self.store_8(addr, old & val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw16_and_u(self : Memory, addr : Int, val : Int) -> Int {
    #|  check_atomic_align(addr, 1)
    #|  let old = self.load_i16_u(addr)
    #|  self.store_16(addr, old & val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw32_and_u(self : Memory, addr : Int, val : Int64) -> Int64 {
    #|  check_atomic_align(addr, 3)
    #|  let old = self.load_i64_32_u(addr)
    #|  self.store_i32(addr, (old & val).to_int())
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw_or_i32(self : Memory, addr : Int, val : Int) -> Int {
    #|  check_atomic_align(addr, 3)
    #|  let old = self.load_i32(addr)
    #|  self.store_i32(addr, old | val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw_or_i64(self : Memory, addr : Int, val : Int64) -> Int64 {
    #|  check_atomic_align(addr, 7)
    #|  let old = self.load_i64(addr)
    #|  self.store_i64(addr, old | val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw8_or_u(self : Memory, addr : Int, val : Int) -> Int {
    #|  let old = self.load_i8_u(addr)
    #|  self.store_8(addr, old | val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw16_or_u(self : Memory, addr : Int, val : Int) -> Int {
    #|  check_atomic_align(addr, 1)
    #|  let old = self.load_i16_u(addr)
    #|  self.store_16(addr, old | val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw32_or_u(self : Memory, addr : Int, val : Int64) -> Int64 {
    #|  check_atomic_align(addr, 3)
    #|  let old = self.load_i64_32_u(addr)
    #|  self.store_i32(addr, (old | val).to_int())
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw_xor_i32(self : Memory, addr : Int, val : Int) -> Int {
    #|  check_atomic_align(addr, 3)
    #|  let old = self.load_i32(addr)
    #|  self.store_i32(addr, old ^ val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw_xor_i64(self : Memory, addr : Int, val : Int64) -> Int64 {
    #|  check_atomic_align(addr, 7)
    #|  let old = self.load_i64(addr)
    #|  self.store_i64(addr, old ^ val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw8_xor_u(self : Memory, addr : Int, val : Int) -> Int {
    #|  let old = self.load_i8_u(addr)
    #|  self.store_8(addr, old ^ val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw16_xor_u(self : Memory, addr : Int, val : Int) -> Int {
    #|  check_atomic_align(addr, 1)
    #|  let old = self.load_i16_u(addr)
    #|  self.store_16(addr, old ^ val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw32_xor_u(self : Memory, addr : Int, val : Int64) -> Int64 {
    #|  check_atomic_align(addr, 3)
    #|  let old = self.load_i64_32_u(addr)
    #|  self.store_i32(addr, (old ^ val).to_int())
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw_xchg_i32(self : Memory, addr : Int, val : Int) -> Int {
    #|  check_atomic_align(addr, 3)
    #|  let old = self.load_i32(addr)
    #|  self.store_i32(addr, val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw_xchg_i64(self : Memory, addr : Int, val : Int64) -> Int64 {
    #|  check_atomic_align(addr, 7)
    #|  let old = self.load_i64(addr)
    #|  self.store_i64(addr, val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw8_xchg_u(self : Memory, addr : Int, val : Int) -> Int {
    #|  let old = self.load_i8_u(addr)
    #|  self.store_8(addr, val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw16_xchg_u(self : Memory, addr : Int, val : Int) -> Int {
    #|  check_atomic_align(addr, 1)
    #|  let old = self.load_i16_u(addr)
    #|  self.store_16(addr, val)
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw32_xchg_u(self : Memory, addr : Int, val : Int64) -> Int64 {
    #|  check_atomic_align(addr, 3)
    #|  let old = self.load_i64_32_u(addr)
    #|  self.store_i32(addr, val.to_int())
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw_cmpxchg_i32(
    #|  self : Memory,
    #|  addr : Int,
    #|  expected : Int,
    #|  replacement : Int,
    #|) -> Int {
    #|  check_atomic_align(addr, 3)
    #|  let old = self.load_i32(addr)
    #|  if old == expected {
    #|    self.store_i32(addr, replacement)
    #|  }
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw_cmpxchg_i64(
    #|  self : Memory,
    #|  addr : Int,
    #|  expected : Int64,
    #|  replacement : Int64,
    #|) -> Int64 {
    #|  check_atomic_align(addr, 7)
    #|  let old = self.load_i64(addr)
    #|  if old == expected {
    #|    self.store_i64(addr, replacement)
    #|  }
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw8_cmpxchg_u(
    #|  self : Memory,
    #|  addr : Int,
    #|  expected : Int,
    #|  replacement : Int,
    #|) -> Int {
    #|  let old = self.load_i8_u(addr)
    #|  if old == (expected & 0xFF) {
    #|    self.store_8(addr, replacement)
    #|  }
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw16_cmpxchg_u(
    #|  self : Memory,
    #|  addr : Int,
    #|  expected : Int,
    #|  replacement : Int,
    #|) -> Int {
    #|  check_atomic_align(addr, 1)
    #|  let old = self.load_i16_u(addr)
    #|  if old == (expected & 0xFFFF) {
    #|    self.store_16(addr, replacement)
    #|  }
    #|  old
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_rmw32_cmpxchg_u(
    #|  self : Memory,
    #|  addr : Int,
    #|  expected : Int64,
    #|  replacement : Int64,
    #|) -> Int64 {
    #|  check_atomic_align(addr, 3)
    #|  let old = self.load_i64_32_u(addr)
    #|  if old == (expected & 0xFFFFFFFFL) {
    #|    self.store_i32(addr, replacement.to_int())
    #|  }
    #|  old
    #|}
    #|
  )
}

///|
fn emit_rt_ops() -> String {
  (
    #|///|
    #|pub fn b2i(b : Bool) -> Int {
    #|  if b { 1 } else { 0 }
    #|}
    #|
    #|///|
    #|pub fn i32_div_s(a : Int, b : Int) -> Int {
    #|  if b == 0 || (a == -2147483648 && b == -1) {
    #|    abort("wasm trap: i32.div_s")
    #|  }
    #|  a / b
    #|}
    #|
    #|///|
    #|pub fn i32_div_u(a : Int, b : Int) -> Int {
    #|  if b == 0 {
    #|    abort("wasm trap: i32.div_u")
    #|  }
    #|  (a.reinterpret_as_uint() / b.reinterpret_as_uint()).reinterpret_as_int()
    #|}
    #|
    #|///|
    #|pub fn i32_rem_s(a : Int, b : Int) -> Int {
    #|  if b == 0 {
    #|    abort("wasm trap: i32.rem_s")
    #|  }
    #|  if a == -2147483648 && b == -1 {
    #|    return 0
    #|  }
    #|  a % b
    #|}
    #|
    #|///|
    #|pub fn i32_rem_u(a : Int, b : Int) -> Int {
    #|  if b == 0 {
    #|    abort("wasm trap: i32.rem_u")
    #|  }
    #|  (a.reinterpret_as_uint() % b.reinterpret_as_uint()).reinterpret_as_int()
    #|}
    #|
    #|///|
    #|pub fn i32_shl(a : Int, b : Int) -> Int {
    #|  a << (b & 31)
    #|}
    #|
    #|///|
    #|pub fn i32_shr_s(a : Int, b : Int) -> Int {
    #|  a >> (b & 31)
    #|}
    #|
    #|///|
    #|pub fn i32_shr_u(a : Int, b : Int) -> Int {
    #|  (a.reinterpret_as_uint() >> (b & 31)).reinterpret_as_int()
    #|}
    #|
    #|///|
    #|pub fn i32_rotl(a : Int, b : Int) -> Int {
    #|  let k = b & 31
    #|  if k == 0 {
    #|    a
    #|  } else {
    #|    let u = a.reinterpret_as_uint()
    #|    ((u << k) | (u >> (32 - k))).reinterpret_as_int()
    #|  }
    #|}
    #|
    #|///|
    #|pub fn i32_rotr(a : Int, b : Int) -> Int {
    #|  let k = b & 31
    #|  if k == 0 {
    #|    a
    #|  } else {
    #|    let u = a.reinterpret_as_uint()
    #|    ((u >> k) | (u << (32 - k))).reinterpret_as_int()
    #|  }
    #|}
    #|
    #|///|
    #|pub fn i32_clz(a : Int) -> Int {
    #|  a.clz()
    #|}
    #|
    #|///|
    #|pub fn i32_ctz(a : Int) -> Int {
    #|  a.ctz()
    #|}
    #|
    #|///|
    #|pub fn i32_popcnt(a : Int) -> Int {
    #|  a.popcnt()
    #|}
    #|
    #|///|
    #|pub fn i32_extend8_s(a : Int) -> Int {
    #|  (a << 24) >> 24
    #|}
    #|
    #|///|
    #|pub fn i32_extend16_s(a : Int) -> Int {
    #|  (a << 16) >> 16
    #|}
    #|
    #|///|
    #|pub fn i64_div_s(a : Int64, b : Int64) -> Int64 {
    #|  if b == 0L || (a == -9223372036854775808L && b == -1L) {
    #|    abort("wasm trap: i64.div_s")
    #|  }
    #|  a / b
    #|}
    #|
    #|///|
    #|pub fn i64_div_u(a : Int64, b : Int64) -> Int64 {
    #|  if b == 0L {
    #|    abort("wasm trap: i64.div_u")
    #|  }
    #|  (a.reinterpret_as_uint64() / b.reinterpret_as_uint64()).reinterpret_as_int64()
    #|}
    #|
    #|///|
    #|pub fn i64_rem_s(a : Int64, b : Int64) -> Int64 {
    #|  if b == 0L {
    #|    abort("wasm trap: i64.rem_s")
    #|  }
    #|  if a == -9223372036854775808L && b == -1L {
    #|    return 0L
    #|  }
    #|  a % b
    #|}
    #|
    #|///|
    #|pub fn i64_rem_u(a : Int64, b : Int64) -> Int64 {
    #|  if b == 0L {
    #|    abort("wasm trap: i64.rem_u")
    #|  }
    #|  (a.reinterpret_as_uint64() % b.reinterpret_as_uint64()).reinterpret_as_int64()
    #|}
    #|
    #|///|
    #|pub fn i64_shl(a : Int64, b : Int64) -> Int64 {
    #|  a << (b.to_int() & 63)
    #|}
    #|
    #|///|
    #|pub fn i64_shr_s(a : Int64, b : Int64) -> Int64 {
    #|  a >> (b.to_int() & 63)
    #|}
    #|
    #|///|
    #|pub fn i64_shr_u(a : Int64, b : Int64) -> Int64 {
    #|  (a.reinterpret_as_uint64() >> (b.to_int() & 63)).reinterpret_as_int64()
    #|}
    #|
    #|///|
    #|pub fn i64_rotl(a : Int64, b : Int64) -> Int64 {
    #|  let k = b.to_int() & 63
    #|  if k == 0 {
    #|    a
    #|  } else {
    #|    let u = a.reinterpret_as_uint64()
    #|    ((u << k) | (u >> (64 - k))).reinterpret_as_int64()
    #|  }
    #|}
    #|
    #|///|
    #|pub fn i64_rotr(a : Int64, b : Int64) -> Int64 {
    #|  let k = b.to_int() & 63
    #|  if k == 0 {
    #|    a
    #|  } else {
    #|    let u = a.reinterpret_as_uint64()
    #|    ((u >> k) | (u << (64 - k))).reinterpret_as_int64()
    #|  }
    #|}
    #|
    #|///|
    #|pub fn i64_clz(a : Int64) -> Int64 {
    #|  a.clz().to_int64()
    #|}
    #|
    #|///|
    #|pub fn i64_ctz(a : Int64) -> Int64 {
    #|  a.ctz().to_int64()
    #|}
    #|
    #|///|
    #|pub fn i64_popcnt(a : Int64) -> Int64 {
    #|  a.popcnt().to_int64()
    #|}
    #|
    #|///|
    #|pub fn i64_extend8_s(a : Int64) -> Int64 {
    #|  (a << 56) >> 56
    #|}
    #|
    #|///|
    #|pub fn i64_extend16_s(a : Int64) -> Int64 {
    #|  (a << 48) >> 48
    #|}
    #|
    #|///|
    #|pub fn i64_extend32_s(a : Int64) -> Int64 {
    #|  (a << 32) >> 32
    #|}
    #|
    #|///|
    #|pub fn f64_min(a : Double, b : Double) -> Double {
    #|  if a.is_nan() || b.is_nan() {
    #|    (0x7FF8000000000000L).reinterpret_as_double()
    #|  } else if a == 0.0 && b == 0.0 {
    #|    if a.reinterpret_as_int64() < 0L { a } else { b }
    #|  } else if a < b {
    #|    a
    #|  } else {
    #|    b
    #|  }
    #|}
    #|
    #|///|
    #|pub fn f64_max(a : Double, b : Double) -> Double {
    #|  if a.is_nan() || b.is_nan() {
    #|    (0x7FF8000000000000L).reinterpret_as_double()
    #|  } else if a == 0.0 && b == 0.0 {
    #|    if a.reinterpret_as_int64() >= 0L { a } else { b }
    #|  } else if a > b {
    #|    a
    #|  } else {
    #|    b
    #|  }
    #|}
    #|
    #|///|
    #|pub fn f64_copysign(a : Double, b : Double) -> Double {
    #|  let mag = a.reinterpret_as_int64() & 0x7FFFFFFFFFFFFFFFL
    #|  let sign = b.reinterpret_as_int64() & -9223372036854775808L
    #|  (mag | sign).reinterpret_as_double()
    #|}
    #|
    #|///|
    #|pub fn f64_abs(a : Double) -> Double {
    #|  (a.reinterpret_as_int64() & 0x7FFFFFFFFFFFFFFFL).reinterpret_as_double()
    #|}
    #|
    #|///|
    #|pub fn f64_neg(a : Double) -> Double {
    #|  (a.reinterpret_as_int64() ^ -9223372036854775808L).reinterpret_as_double()
    #|}
    #|
    #|///|
    #|pub fn f32_abs(a : Float) -> Float {
    #|  Float::reinterpret_from_int(a.reinterpret_as_int() & 0x7FFFFFFF)
    #|}
    #|
    #|///|
    #|pub fn f32_neg(a : Float) -> Float {
    #|  Float::reinterpret_from_int(a.reinterpret_as_int() ^ -2147483648)
    #|}
    #|
    #|///|
    #|pub fn f64_ceil(a : Double) -> Double {
    #|  if a.is_nan() { return (0x7FF8000000000000L).reinterpret_as_double() }
    #|  a.ceil()
    #|}
    #|
    #|///|
    #|pub fn f64_floor(a : Double) -> Double {
    #|  if a.is_nan() { return (0x7FF8000000000000L).reinterpret_as_double() }
    #|  a.floor()
    #|}
    #|
    #|///|
    #|pub fn f64_trunc(a : Double) -> Double {
    #|  if a.is_nan() { return (0x7FF8000000000000L).reinterpret_as_double() }
    #|  a.trunc()
    #|}
    #|
    #|///|
    #|pub fn f64_nearest(a : Double) -> Double {
    #|  if a.is_nan() {
    #|    return (0x7FF8000000000000L).reinterpret_as_double()
    #|  }
    #|  if a.is_inf() || a == 0.0 {
    #|    return a
    #|  }
    #|  let r = a.round()
    #|  let diff = (a - r).abs()
    #|  let res = if diff == 0.5 {
    #|    let ri = r.to_int64()
    #|    if (ri & 1L) != 0L {
    #|      if r > a { r - 1.0 } else { r + 1.0 }
    #|    } else {
    #|      r
    #|    }
    #|  } else {
    #|    r
    #|  }
    #|  if res == 0.0 { f64_copysign(0.0, a) } else { res }
    #|}
    #|
    #|///|
    #|pub fn f32_min(a : Float, b : Float) -> Float {
    #|  Float::from_double(f64_min(a.to_double(), b.to_double()))
    #|}
    #|
    #|///|
    #|pub fn f32_max(a : Float, b : Float) -> Float {
    #|  Float::from_double(f64_max(a.to_double(), b.to_double()))
    #|}
    #|
    #|///|
    #|pub fn f32_copysign(a : Float, b : Float) -> Float {
    #|  let mag = a.reinterpret_as_int() & 0x7FFFFFFF
    #|  let sign = b.reinterpret_as_int() & -2147483648
    #|  Float::reinterpret_from_int(mag | sign)
    #|}
    #|
    #|///|
    #|pub fn f32_nearest(a : Float) -> Float {
    #|  Float::from_double(f64_nearest(a.to_double()))
    #|}
    #|
    #|///|
    #|pub fn i32_trunc_f64_s(a : Double) -> Int {
    #|  if a.is_nan() || a >= 2147483648.0 || a <= -2147483649.0 {
    #|    abort("wasm trap: i32.trunc_f64_s")
    #|  }
    #|  a.to_int()
    #|}
    #|
    #|///|
    #|pub fn i32_trunc_f64_u(a : Double) -> Int {
    #|  if a.is_nan() || a >= 4294967296.0 || a <= -1.0 {
    #|    abort("wasm trap: i32.trunc_f64_u")
    #|  }
    #|  a.to_uint().reinterpret_as_int()
    #|}
    #|
    #|///|
    #|pub fn i32_trunc_sat_f64_s(a : Double) -> Int {
    #|  if a.is_nan() {
    #|    0
    #|  } else if a >= 2147483647.0 {
    #|    2147483647
    #|  } else if a <= -2147483648.0 {
    #|    -2147483648
    #|  } else {
    #|    a.to_int()
    #|  }
    #|}
    #|
    #|///|
    #|pub fn i32_trunc_sat_f64_u(a : Double) -> Int {
    #|  if a.is_nan() || a <= 0.0 {
    #|    0
    #|  } else if a >= 4294967295.0 {
    #|    -1
    #|  } else {
    #|    a.to_uint().reinterpret_as_int()
    #|  }
    #|}
    #|
    #|///|
    #|pub fn i64_trunc_f64_s(a : Double) -> Int64 {
    #|  if a.is_nan() || a >= 9223372036854775808.0 || a < -9223372036854775808.0 {
    #|    abort("wasm trap: i64.trunc_f64_s")
    #|  }
    #|  a.to_int64()
    #|}
    #|
    #|///|
    #|pub fn i64_trunc_f64_u(a : Double) -> Int64 {
    #|  if a.is_nan() || a >= 18446744073709551616.0 || a <= -1.0 {
    #|    abort("wasm trap: i64.trunc_f64_u")
    #|  }
    #|  a.to_uint64().reinterpret_as_int64()
    #|}
    #|
    #|///|
    #|pub fn i64_trunc_sat_f64_s(a : Double) -> Int64 {
    #|  if a.is_nan() {
    #|    0L
    #|  } else if a >= 9223372036854775808.0 {
    #|    9223372036854775807L
    #|  } else if a <= -9223372036854775808.0 {
    #|    -9223372036854775808L
    #|  } else {
    #|    a.to_int64()
    #|  }
    #|}
    #|
    #|///|
    #|pub fn i64_trunc_sat_f64_u(a : Double) -> Int64 {
    #|  if a.is_nan() || a <= 0.0 {
    #|    0L
    #|  } else if a >= 18446744073709551616.0 {
    #|    -1L
    #|  } else {
    #|    a.to_uint64().reinterpret_as_int64()
    #|  }
    #|}
    #|
    #|///|
    #|pub fn f64_convert_i32_u(a : Int) -> Double {
    #|  a.reinterpret_as_uint().to_double()
    #|}
    #|
    #|///|
    #|pub fn f64_convert_i64_u(a : Int64) -> Double {
    #|  a.reinterpret_as_uint64().to_double()
    #|}
    #|
    #|///|
    #|pub fn f32_convert_i32_u(a : Int) -> Float {
    #|  Float::from_double(a.reinterpret_as_uint().to_double())
    #|}
    #|
    #|///|
    #|pub fn f32_convert_i64_u(a : Int64) -> Float {
    #|  let u = a.reinterpret_as_uint64()
    #|  if u < 0x0020000000000000UL {
    #|    Float::from_double(u.to_double())
    #|  } else {
    #|    let sticky : UInt64 = if (u & 0x7FFUL) != 0UL { 1UL } else { 0UL }
    #|    let shifted = (u >> 11) | sticky
    #|    Float::from_double(shifted.to_double()) * 2048.0F
    #|  }
    #|}
    #|
    #|///|
    #|pub fn f32_convert_i64_s(a : Int64) -> Float {
    #|  if a >= 0L {
    #|    f32_convert_i64_u(a)
    #|  } else {
    #|    f32_neg(f32_convert_i64_u(0L - a))
    #|  }
    #|}
    #|
  )
}
