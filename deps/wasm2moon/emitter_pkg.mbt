///|
fn eval_const_i32(expr : Array[Instr]) -> Int32 {
  match expr {
    [I32Const(v)] => v
    _ => 0
  }
}

///|
fn eval_const_expr_mbt(expr : Array[Instr], vt : ValType) -> String {
  match expr {
    [I32Const(v)] => v.to_string()
    [I64Const(v)] => v.to_string() + "L"
    [F32Const(v)] => "Float::reinterpret_from_int(\{v.reinterpret_as_int()})"
    [F64Const(v)] => "(\{v.reinterpret_as_int64()}L).reinterpret_as_double()"
    [RefNull(_)] => "-1"
    [RefFunc(idx)] => idx.to_string()
    [GlobalGet(idx)] => "rt.g_\{idx}"
    _ => valtype_zero(vt)
  }
}

///|
fn chunk_pkg_name(chunk_id : Int32) -> String {
  let s = chunk_id.to_string()
  if chunk_id < 10 {
    "chunk_00" + s
  } else if chunk_id < 100 {
    "chunk_0" + s
  } else {
    "chunk_" + s
  }
}

///|
fn emit_bytes_literal_slice(b : Bytes, start : Int32, len : Int32) -> String {
  let sb = StringBuilder(capacity=len * 4 + 4)
  sb.write_string("b\"")
  let hex = "0123456789abcdef"
  for i = 0; i < len; i = i + 1 {
    let v = b[start + i].to_int()
    let hi = (v >> 4) & 0xF
    let lo = v & 0xF
    sb.write_string("\\x")
    sb.write_char(hex[hi].to_int().unsafe_to_char())
    sb.write_char(hex[lo].to_int().unsafe_to_char())
  }
  sb.write_char('"')
  sb.to_string()
}

///|
fn compute_snapshot_schema_hash(m : WasmModule, plan : ModulePlan) -> Int32 {
  let mut h : UInt32 = 2166136261U
  fn mix(v : Int32) -> Unit {
    h = (h ^ v.reinterpret_as_uint()) * 16777619U
  }
  mix(plan.global_types.length())
  for vt in plan.global_types {
    let code = match vt {
      I32 => 1
      I64 => 2
      F32 => 3
      F64 => 4
      FuncRef => 5
      ExternRef => 6
      V128 => 7
    }
    mix(code)
  }
  mix(plan.table_mins.length())
  mix(m.datas.length())
  mix(m.elems.length())
  h.reinterpret_as_int()
}

///|
fn emit_rt_runtime(m : WasmModule, plan : ModulePlan) -> String {
  let sb = StringBuilder(capacity=8192)

  // Shared memory metadata
  let shared_lit = if plan.mem_shared { "true" } else { "false" }
  sb.write_string("///|\npub const MEM_SHARED : Bool = \{shared_lit}\n\n")

  // Host struct
  sb.write_string("///|\npub(all) struct Host {\n")
  let mut has_imports = false
  for fp in plan.funcs {
    match fp.import_field {
      Some(field) => {
        has_imports = true
        let ft = plan.canonical_sigs[fp.sig_id]
        let fty = fn_type_to_mbt(ft, "")
        match fp.import_origin {
          Some((orig_mod, orig_name)) =>
            sb.write_string("  // import: \"\{orig_mod}\".\"\{orig_name}\"\n")
          None => ()
        }
        sb.write_string("  \{field} : \{fty}\n")
      }
      None => ()
    }
  }
  if !has_imports {
    sb.write_string("  _unused : Int\n")
  }
  sb.write_string("}\n\n")

  // Host::stub
  sb.write_string("///|\npub fn Host::stub() -> Host {\n  {\n")
  if !has_imports {
    sb.write_string("    _unused: 0,\n")
  } else {
    for fp in plan.funcs {
      match fp.import_field {
        Some(field) => {
          let ft = plan.canonical_sigs[fp.sig_id]
          sb.write_string("    \{field}: fn(_rt")
          for i = 0; i < ft.params.length(); i = i + 1 {
            sb.write_string(", _p\{i}")
          }
          sb.write_string(") { abort(\"unimplemented import: \{field}\") },\n")
        }
        None => ()
      }
    }
  }
  sb.write_string("  }\n}\n\n")

  // Overrides struct
  sb.write_string("///|\npub(all) struct Overrides {\n")
  let mut has_overrides = false
  for fp in plan.funcs {
    match fp.override_field {
      Some(field) => {
        has_overrides = true
        let ft = plan.canonical_sigs[fp.sig_id]
        let fty = fn_type_to_mbt(ft, "")
        sb.write_string("  \{field} : (\{fty})?\n")
      }
      None => ()
    }
  }
  if !has_overrides {
    sb.write_string("  _unused : Int\n")
  }
  sb.write_string("}\n\n")

  // Overrides::none
  sb.write_string("///|\npub fn Overrides::none() -> Overrides {\n  {\n")
  if !has_overrides {
    sb.write_string("    _unused: 0,\n")
  } else {
    for fp in plan.funcs {
      match fp.override_field {
        Some(field) => sb.write_string("    \{field}: None,\n")
        None => ()
      }
    }
  }
  sb.write_string("  }\n}\n\n")

  // Runtime struct
  sb.write_string("///|\npub(all) struct Runtime {\n")
  sb.write_string("  mem : Memory\n")
  sb.write_string("  host : Host\n")
  sb.write_string("  tables : FixedArray[FixedArray[Int]]\n")
  sb.write_string("  table_maxs : FixedArray[Int]\n")
  sb.write_string("  data_segs : FixedArray[Bytes]\n")
  sb.write_string("  elem_segs : FixedArray[FixedArray[Int]]\n")
  sb.write_string("  func_packed : FixedArray[Int]\n")
  for i = 0; i < plan.global_types.length(); i = i + 1 {
    sb.write_string("  mut g_\{i} : \{valtype_to_mbt(plan.global_types[i])}\n")
  }
  for sid = 0; sid < plan.canonical_sigs.length(); sid = sid + 1 {
    let ft = plan.canonical_sigs[sid]
    let fty = fn_type_to_mbt(ft, "")
    sb.write_string("  fn_sig_\{sid} : FixedArray[\{fty}]\n")
  }
  sb.write_string("}\n\n")

  // Runtime::new
  let min_pages = if plan.has_memory { plan.mem_min } else { 0 }
  let max_pages = if plan.has_memory { plan.mem_max } else { 0 }
  let num_funcs = plan.funcs.length()
  sb.write_string("///|\npub fn Runtime::new(host : Host) -> Runtime {\n")
  sb.write_string("  let tables : FixedArray[FixedArray[Int]] = [\n")
  for tmin in plan.table_mins {
    sb.write_string("    FixedArray::make(\{tmin}, -1),\n")
  }
  sb.write_string("  ]\n")
  sb.write_string("  let table_maxs : FixedArray[Int] = [\n")
  for tmax in plan.table_maxs {
    sb.write_string("    \{tmax},\n")
  }
  sb.write_string("  ]\n")
  sb.write_string(
    "  let data_segs : FixedArray[Bytes] = FixedArray::make(\{m.datas.length()}, b\"\")\n",
  )
  sb.write_string(
    "  let elem_segs : FixedArray[FixedArray[Int]] = FixedArray::make(\{m.elems.length()}, [])\n",
  )
  sb.write_string("  {\n")
  sb.write_string("    mem: Memory::new(\{min_pages}, \{max_pages}),\n")
  sb.write_string("    host,\n")
  sb.write_string("    tables,\n")
  sb.write_string("    table_maxs,\n")
  sb.write_string("    data_segs,\n")
  sb.write_string("    elem_segs,\n")
  sb.write_string("    func_packed: FixedArray::make(\{num_funcs}, -1),\n")
  for i = 0; i < plan.global_types.length(); i = i + 1 {
    sb.write_string("    g_\{i}: \{valtype_zero(plan.global_types[i])},\n")
  }
  for sid = 0; sid < plan.canonical_sigs.length(); sid = sid + 1 {
    let cnt = plan.sig_counts[sid]
    let ft = plan.canonical_sigs[sid]
    sb.write_string("    fn_sig_\{sid}: FixedArray::make(\{cnt}, fn(_rt")
    for p = 0; p < ft.params.length(); p = p + 1 {
      sb.write_string(", _p\{p}")
    }
    sb.write_string(") { abort(\"uninitialized func sig \{sid}\") }),\n")
  }
  sb.write_string("  }\n}\n\n")

  // Table & bulk memory/elem helpers
  sb.write_string(
    (
      #|///|
      #|pub fn Runtime::table_get(self : Runtime, tidx : Int, idx : Int) -> Int {
      #|  self.tables[tidx][idx]
      #|}
      #|
      #|///|
      #|pub fn Runtime::table_set(self : Runtime, tidx : Int, idx : Int, val : Int) -> Unit {
      #|  self.tables[tidx][idx] = val
      #|}
      #|
      #|///|
      #|pub fn Runtime::table_size(self : Runtime, tidx : Int) -> Int {
      #|  self.tables[tidx].length()
      #|}
      #|
      #|///|
      #|pub fn Runtime::table_grow(self : Runtime, tidx : Int, init_v : Int, delta : Int) -> Int {
      #|  let old = self.tables[tidx]
      #|  let old_len = old.length()
      #|  let d_u = delta.reinterpret_as_uint().to_uint64()
      #|  let next_u = old_len.to_uint64() + d_u
      #|  let mx = self.table_maxs[tidx]
      #|  if (mx >= 0 && next_u > mx.to_uint64()) || next_u > 0x7FFFFFFFUL {
      #|    return -1
      #|  }
      #|  let next_len = next_u.to_int()
      #|  if delta == 0 { return old_len }
      #|  let next = FixedArray::make(next_len, init_v)
      #|  if old_len > 0 { old.blit_to(next, len=old_len) }
      #|  self.tables[tidx] = next
      #|  old_len
      #|}
      #|
      #|///|
      #|pub fn Runtime::table_fill(self : Runtime, tidx : Int, dst : Int, val : Int, n : Int) -> Unit {
      #|  let tbl = self.tables[tidx]
      #|  let d_u = dst.reinterpret_as_uint().to_uint64()
      #|  let n_u = n.reinterpret_as_uint().to_uint64()
      #|  if d_u + n_u > tbl.length().to_uint64() {
      #|    abort("wasm trap: out of bounds table access")
      #|  }
      #|  if n > 0 { tbl.fill(val, start=dst, end=dst + n) }
      #|}
      #|
      #|///|
      #|pub fn Runtime::table_copy(self : Runtime, dst_t : Int, src_t : Int, dst : Int, src : Int, n : Int) -> Unit {
      #|  let dt = self.tables[dst_t]
      #|  let st = self.tables[src_t]
      #|  let d_u = dst.reinterpret_as_uint().to_uint64()
      #|  let s_u = src.reinterpret_as_uint().to_uint64()
      #|  let n_u = n.reinterpret_as_uint().to_uint64()
      #|  if d_u + n_u > dt.length().to_uint64() || s_u + n_u > st.length().to_uint64() {
      #|    abort("wasm trap: out of bounds table access")
      #|  }
      #|  if n > 0 { st.blit_to(dt, len=n, src_offset=src, dst_offset=dst) }
      #|}
      #|
      #|///|
      #|pub fn Runtime::table_init(self : Runtime, eidx : Int, tidx : Int, dst : Int, src : Int, n : Int) -> Unit {
      #|  let seg = self.elem_segs[eidx]
      #|  let tbl = self.tables[tidx]
      #|  let d_u = dst.reinterpret_as_uint().to_uint64()
      #|  let s_u = src.reinterpret_as_uint().to_uint64()
      #|  let n_u = n.reinterpret_as_uint().to_uint64()
      #|  if d_u + n_u > tbl.length().to_uint64() || s_u + n_u > seg.length().to_uint64() {
      #|    abort("wasm trap: out of bounds table access")
      #|  }
      #|  if n > 0 { seg.blit_to(tbl, len=n, src_offset=src, dst_offset=dst) }
      #|}
      #|
      #|///|
      #|pub fn Runtime::elem_drop(self : Runtime, eidx : Int) -> Unit {
      #|  self.elem_segs[eidx] = []
      #|}
      #|
      #|///|
      #|pub fn Runtime::memory_init(self : Runtime, didx : Int, dst : Int, src : Int, n : Int) -> Unit {
      #|  self.mem.write_slice(dst, self.data_segs[didx], src, n)
      #|}
      #|
      #|///|
      #|pub fn Runtime::data_drop(self : Runtime, didx : Int) -> Unit {
      #|  self.data_segs[didx] = b""
      #|}
      #|
    ),
  )

  // Snapshot struct & Runtime::snapshot / Runtime::restore / Snapshot serialization
  let schema_hash = compute_snapshot_schema_hash(m, plan)
  let mut has_64bit_global = false
  for vt in plan.global_types {
    match vt {
      I64 | F64 => has_64bit_global = true
      _ => ()
    }
  }

  sb.write_string("///|\npub(all) struct Snapshot {\n")
  sb.write_string("  mem_pages : Int\n")
  sb.write_string("  mem_data : Bytes\n")
  sb.write_string("  tables : FixedArray[FixedArray[Int]]\n")
  sb.write_string("  data_segs : FixedArray[Bytes]\n")
  sb.write_string("  elem_segs : FixedArray[FixedArray[Int]]\n")
  for i = 0; i < plan.global_types.length(); i = i + 1 {
    sb.write_string("  g_\{i} : \{valtype_to_mbt(plan.global_types[i])}\n")
  }
  sb.write_string("}\n\n")

  sb.write_string(
    (
      #|///|
      #|fn clone_int_arrays(src : FixedArray[FixedArray[Int]]) -> FixedArray[FixedArray[Int]] {
      #|  let out : FixedArray[FixedArray[Int]] = FixedArray::make(src.length(), [])
      #|  for i = 0; i < src.length(); i = i + 1 {
      #|    let row = src[i]
      #|    let copy = FixedArray::make(row.length(), 0)
      #|    if row.length() > 0 { row.blit_to(copy, len=row.length()) }
      #|    out[i] = copy
      #|  }
      #|  out
      #|}
      #|
      #|///|
      #|fn clone_bytes_array(src : FixedArray[Bytes]) -> FixedArray[Bytes] {
      #|  let out : FixedArray[Bytes] = FixedArray::make(src.length(), b"")
      #|  for i = 0; i < src.length(); i = i + 1 {
      #|    out[i] = src[i]
      #|  }
      #|  out
      #|}
      #|
    ),
  )

  sb.write_string(
    "///|\npub fn Runtime::snapshot(self : Runtime) -> Snapshot {\n",
  )
  sb.write_string("  {\n")
  sb.write_string("    mem_pages: self.mem.pages,\n")
  sb.write_string("    mem_data: Bytes::from_array(self.mem.data),\n")
  sb.write_string("    tables: clone_int_arrays(self.tables),\n")
  sb.write_string("    data_segs: clone_bytes_array(self.data_segs),\n")
  sb.write_string("    elem_segs: clone_int_arrays(self.elem_segs),\n")
  for i = 0; i < plan.global_types.length(); i = i + 1 {
    sb.write_string("    g_\{i}: self.g_\{i},\n")
  }
  sb.write_string("  }\n}\n\n")

  sb.write_string(
    "///|\npub fn Runtime::restore(self : Runtime, snap : Snapshot) -> Unit {\n",
  )
  sb.write_string("  let n = snap.mem_data.length()\n")
  sb.write_string("  if self.mem.data.length() != n {\n")
  sb.write_string("    self.mem.data = FixedArray::make(n, b'\\x00')\n")
  sb.write_string("  }\n")
  sb.write_string("  for i = 0; i < n; i = i + 1 {\n")
  sb.write_string("    self.mem.data[i] = snap.mem_data[i]\n")
  sb.write_string("  }\n")
  sb.write_string("  self.mem.pages = snap.mem_pages\n")
  sb.write_string("  self.mem.byte_len = n\n")
  sb.write_string(
    "  let nt = if self.tables.length() < snap.tables.length() { self.tables.length() } else { snap.tables.length() }\n",
  )
  sb.write_string("  for i = 0; i < nt; i = i + 1 {\n")
  sb.write_string("    let row = snap.tables[i]\n")
  sb.write_string("    let copy = FixedArray::make(row.length(), 0)\n")
  sb.write_string(
    "    if row.length() > 0 { row.blit_to(copy, len=row.length()) }\n",
  )
  sb.write_string("    self.tables[i] = copy\n")
  sb.write_string("  }\n")
  sb.write_string(
    "  let nd = if self.data_segs.length() < snap.data_segs.length() { self.data_segs.length() } else { snap.data_segs.length() }\n",
  )
  sb.write_string("  for i = 0; i < nd; i = i + 1 {\n")
  sb.write_string("    self.data_segs[i] = snap.data_segs[i]\n")
  sb.write_string("  }\n")
  sb.write_string(
    "  let ne = if self.elem_segs.length() < snap.elem_segs.length() { self.elem_segs.length() } else { snap.elem_segs.length() }\n",
  )
  sb.write_string("  for i = 0; i < ne; i = i + 1 {\n")
  sb.write_string("    let row = snap.elem_segs[i]\n")
  sb.write_string("    let copy = FixedArray::make(row.length(), 0)\n")
  sb.write_string(
    "    if row.length() > 0 { row.blit_to(copy, len=row.length()) }\n",
  )
  sb.write_string("    self.elem_segs[i] = copy\n")
  sb.write_string("  }\n")
  for i = 0; i < plan.global_types.length(); i = i + 1 {
    sb.write_string("  self.g_\{i} = snap.g_\{i}\n")
  }
  sb.write_string("}\n\n")

  // Binary serialization helpers (sparse 4 KiB pages)
  sb.write_string(
    (
      #|///|
      #|fn snap_push_i32(out : Array[Byte], v : Int) -> Unit {
      #|  out.push((v & 0xFF).to_byte())
      #|  out.push(((v >> 8) & 0xFF).to_byte())
      #|  out.push(((v >> 16) & 0xFF).to_byte())
      #|  out.push(((v >> 24) & 0xFF).to_byte())
      #|}
      #|
      #|///|
      #|fn snap_read_i32(raw : Bytes, pos : Ref[Int]) -> Int? {
      #|  let p = pos.val
      #|  if p + 4 > raw.length() {
      #|    return None
      #|  }
      #|  let v = raw[p].to_int() |
      #|    (raw[p + 1].to_int() << 8) |
      #|    (raw[p + 2].to_int() << 16) |
      #|    (raw[p + 3].to_int() << 24)
      #|  pos.val = p + 4
      #|  Some(v)
      #|}
      #|
    ),
  )
  if has_64bit_global {
    sb.write_string(
      (
        #|///|
        #|fn snap_push_i64(out : Array[Byte], v : Int64) -> Unit {
        #|  snap_push_i32(out, v.to_int())
        #|  snap_push_i32(out, (v >> 32).to_int())
        #|}
        #|
        #|///|
        #|fn snap_read_i64(raw : Bytes, pos : Ref[Int]) -> Int64? {
        #|  match snap_read_i32(raw, pos) {
        #|    None => None
        #|    Some(lo) =>
        #|      match snap_read_i32(raw, pos) {
        #|        None => None
        #|        Some(hi) => {
        #|          let u = lo.reinterpret_as_uint().to_uint64().reinterpret_as_int64()
        #|          Some(u | (hi.to_int64() << 32))
        #|        }
        #|      }
        #|  }
        #|}
        #|
      ),
    )
  }

  sb.write_string(
    "///|\npub fn Snapshot::to_bytes(self : Snapshot) -> Bytes {\n",
  )
  sb.write_string("  let out : Array[Byte] = Array(capacity=256)\n")
  sb.write_string("  // Magic \"W2MS\", version 1, schema hash\n")
  sb.write_string("  out.push(b'\\x57')\n")
  sb.write_string("  out.push(b'\\x32')\n")
  sb.write_string("  out.push(b'\\x4D')\n")
  sb.write_string("  out.push(b'\\x53')\n")
  sb.write_string("  snap_push_i32(out, 1)\n")
  sb.write_string("  snap_push_i32(out, \{schema_hash})\n")
  sb.write_string("  snap_push_i32(out, self.mem_pages)\n")
  sb.write_string("  let mem_len = self.mem_data.length()\n")
  sb.write_string("  snap_push_i32(out, mem_len)\n")
  sb.write_string("  let page_size = 4096\n")
  sb.write_string("  let nz_pages : Array[Int] = []\n")
  sb.write_string("  let num_chunks = (mem_len + page_size - 1) / page_size\n")
  sb.write_string("  for c = 0; c < num_chunks; c = c + 1 {\n")
  sb.write_string("    let base = c * page_size\n")
  sb.write_string(
    "    let end = if base + page_size < mem_len { base + page_size } else { mem_len }\n",
  )
  sb.write_string("    let mut nz = false\n")
  sb.write_string("    for k = base; k < end; k = k + 1 {\n")
  sb.write_string("      if self.mem_data[k] != b'\\x00' {\n")
  sb.write_string("        nz = true\n")
  sb.write_string("        break\n")
  sb.write_string("      }\n")
  sb.write_string("    }\n")
  sb.write_string("    if nz { nz_pages.push(c) }\n")
  sb.write_string("  }\n")
  sb.write_string("  snap_push_i32(out, nz_pages.length())\n")
  sb.write_string("  for c in nz_pages {\n")
  sb.write_string("    let base = c * page_size\n")
  sb.write_string(
    "    let end = if base + page_size < mem_len { base + page_size } else { mem_len }\n",
  )
  sb.write_string("    snap_push_i32(out, c)\n")
  sb.write_string("    snap_push_i32(out, end - base)\n")
  sb.write_string("    for k = base; k < end; k = k + 1 {\n")
  sb.write_string("      out.push(self.mem_data[k])\n")
  sb.write_string("    }\n")
  sb.write_string("  }\n")
  sb.write_string("  snap_push_i32(out, self.tables.length())\n")
  sb.write_string("  for tbl in self.tables {\n")
  sb.write_string("    snap_push_i32(out, tbl.length())\n")
  sb.write_string("    for v in tbl { snap_push_i32(out, v) }\n")
  sb.write_string("  }\n")
  sb.write_string("  snap_push_i32(out, self.data_segs.length())\n")
  sb.write_string("  for seg in self.data_segs {\n")
  sb.write_string("    snap_push_i32(out, seg.length())\n")
  sb.write_string(
    "    for k = 0; k < seg.length(); k = k + 1 { out.push(seg[k]) }\n",
  )
  sb.write_string("  }\n")
  sb.write_string("  snap_push_i32(out, self.elem_segs.length())\n")
  sb.write_string("  for seg in self.elem_segs {\n")
  sb.write_string("    snap_push_i32(out, seg.length())\n")
  sb.write_string("    for v in seg { snap_push_i32(out, v) }\n")
  sb.write_string("  }\n")
  for i = 0; i < plan.global_types.length(); i = i + 1 {
    match plan.global_types[i] {
      I32 | FuncRef | ExternRef | V128 =>
        sb.write_string("  snap_push_i32(out, self.g_\{i})\n")
      I64 => sb.write_string("  snap_push_i64(out, self.g_\{i})\n")
      F32 =>
        sb.write_string(
          "  snap_push_i32(out, self.g_\{i}.reinterpret_as_int())\n",
        )
      F64 =>
        sb.write_string(
          "  snap_push_i64(out, self.g_\{i}.reinterpret_as_int64())\n",
        )
    }
  }
  sb.write_string("  Bytes::from_array(out)\n}\n\n")

  sb.write_string(
    "///|\npub fn Snapshot::from_bytes(raw : Bytes) -> Snapshot? {\n",
  )
  sb.write_string("  if raw.length() < 12 {\n    return None\n  }\n")
  sb.write_string(
    "  if raw[0] != b'\\x57' || raw[1] != b'\\x32' || raw[2] != b'\\x4D' || raw[3] != b'\\x53' {\n    return None\n  }\n",
  )
  sb.write_string("  let pos : Ref[Int] = Ref(4)\n")
  sb.write_string(
    "  match snap_read_i32(raw, pos) {\n    Some(1) => ()\n    _ => return None\n  }\n",
  )
  sb.write_string(
    "  match snap_read_i32(raw, pos) {\n    Some(h) => if h != \{schema_hash} { return None }\n    None => return None\n  }\n",
  )
  sb.write_string(
    "  let mem_pages = match snap_read_i32(raw, pos) {\n    Some(v) => v\n    None => return None\n  }\n",
  )
  sb.write_string(
    "  let mem_len = match snap_read_i32(raw, pos) {\n    Some(v) => if v >= 0 { v } else { return None }\n    None => return None\n  }\n",
  )
  sb.write_string(
    "  let nz_count = match snap_read_i32(raw, pos) {\n    Some(v) => if v >= 0 { v } else { return None }\n    None => return None\n  }\n",
  )
  sb.write_string("  let mem_buf = FixedArray::make(mem_len, b'\\x00')\n")
  sb.write_string("  let page_size = 4096\n")
  sb.write_string("  for _i = 0; _i < nz_count; _i = _i + 1 {\n")
  sb.write_string(
    "    let c = match snap_read_i32(raw, pos) {\n      Some(v) => v\n      None => return None\n    }\n",
  )
  sb.write_string(
    "    let clen = match snap_read_i32(raw, pos) {\n      Some(v) => v\n      None => return None\n    }\n",
  )
  sb.write_string("    let base = c * page_size\n")
  sb.write_string(
    "    if c < 0 || clen < 0 || base + clen > mem_len || pos.val + clen > raw.length() {\n      return None\n    }\n",
  )
  sb.write_string("    for k = 0; k < clen; k = k + 1 {\n")
  sb.write_string("      mem_buf[base + k] = raw[pos.val + k]\n")
  sb.write_string("    }\n")
  sb.write_string("    pos.val = pos.val + clen\n")
  sb.write_string("  }\n")
  sb.write_string(
    "  let nt = match snap_read_i32(raw, pos) {\n    Some(v) => if v == \{plan.table_mins.length()} { v } else { return None }\n    None => return None\n  }\n",
  )
  sb.write_string(
    "  let tables : FixedArray[FixedArray[Int]] = FixedArray::make(nt, [])\n",
  )
  sb.write_string("  for i = 0; i < nt; i = i + 1 {\n")
  sb.write_string(
    "    let len = match snap_read_i32(raw, pos) {\n      Some(v) => if v >= 0 { v } else { return None }\n      None => return None\n    }\n",
  )
  sb.write_string("    let row = FixedArray::make(len, 0)\n")
  sb.write_string("    for j = 0; j < len; j = j + 1 {\n")
  sb.write_string(
    "      row[j] = match snap_read_i32(raw, pos) {\n        Some(v) => v\n        None => return None\n      }\n",
  )
  sb.write_string("    }\n")
  sb.write_string("    tables[i] = row\n")
  sb.write_string("  }\n")
  sb.write_string(
    "  let nd = match snap_read_i32(raw, pos) {\n    Some(v) => if v == \{m.datas.length()} { v } else { return None }\n    None => return None\n  }\n",
  )
  sb.write_string(
    "  let data_segs : FixedArray[Bytes] = FixedArray::make(nd, b\"\")\n",
  )
  sb.write_string("  for i = 0; i < nd; i = i + 1 {\n")
  sb.write_string(
    "    let len = match snap_read_i32(raw, pos) {\n      Some(v) => if v >= 0 && pos.val + v <= raw.length() { v } else { return None }\n      None => return None\n    }\n",
  )
  sb.write_string("    let buf = FixedArray::make(len, b'\\x00')\n")
  sb.write_string(
    "    for k = 0; k < len; k = k + 1 { buf[k] = raw[pos.val + k] }\n",
  )
  sb.write_string("    pos.val = pos.val + len\n")
  sb.write_string("    data_segs[i] = Bytes::from_array(buf)\n")
  sb.write_string("  }\n")
  sb.write_string(
    "  let ne = match snap_read_i32(raw, pos) {\n    Some(v) => if v == \{m.elems.length()} { v } else { return None }\n    None => return None\n  }\n",
  )
  sb.write_string(
    "  let elem_segs : FixedArray[FixedArray[Int]] = FixedArray::make(ne, [])\n",
  )
  sb.write_string("  for i = 0; i < ne; i = i + 1 {\n")
  sb.write_string(
    "    let len = match snap_read_i32(raw, pos) {\n      Some(v) => if v >= 0 { v } else { return None }\n      None => return None\n    }\n",
  )
  sb.write_string("    let row = FixedArray::make(len, 0)\n")
  sb.write_string("    for j = 0; j < len; j = j + 1 {\n")
  sb.write_string(
    "      row[j] = match snap_read_i32(raw, pos) {\n        Some(v) => v\n        None => return None\n      }\n",
  )
  sb.write_string("    }\n")
  sb.write_string("    elem_segs[i] = row\n")
  sb.write_string("  }\n")
  for i = 0; i < plan.global_types.length(); i = i + 1 {
    match plan.global_types[i] {
      I32 | FuncRef | ExternRef | V128 =>
        sb.write_string(
          "  let g_\{i} = match snap_read_i32(raw, pos) {\n    Some(v) => v\n    None => return None\n  }\n",
        )
      I64 =>
        sb.write_string(
          "  let g_\{i} = match snap_read_i64(raw, pos) {\n    Some(v) => v\n    None => return None\n  }\n",
        )
      F32 =>
        sb.write_string(
          "  let g_\{i} = match snap_read_i32(raw, pos) {\n    Some(v) => Float::reinterpret_from_int(v)\n    None => return None\n  }\n",
        )
      F64 =>
        sb.write_string(
          "  let g_\{i} = match snap_read_i64(raw, pos) {\n    Some(v) => v.reinterpret_as_double()\n    None => return None\n  }\n",
        )
    }
  }
  sb.write_string("  Some({\n")
  sb.write_string("    mem_pages,\n")
  sb.write_string("    mem_data: Bytes::from_array(mem_buf),\n")
  sb.write_string("    tables,\n")
  sb.write_string("    data_segs,\n")
  sb.write_string("    elem_segs,\n")
  for i = 0; i < plan.global_types.length(); i = i + 1 {
    sb.write_string("    g_\{i},\n")
  }
  sb.write_string("  })\n}\n\n")

  sb.to_string()
}

///|
fn emit_boot_files(
  m : WasmModule,
  plan : ModulePlan,
) -> (String, String, String, Bytes?) {
  // boot/moon.pkg
  let pkg_sb = StringBuilder(capacity=512)
  pkg_sb.write_string("import {\n")
  pkg_sb.write_string("  \"\{plan.mod_name}/rt\" @rt,\n")
  for c = 0; c < plan.num_chunks; c = c + 1 {
    let cname = chunk_pkg_name(c)
    pkg_sb.write_string("  \"\{plan.mod_name}/\{cname}\" @\{cname},\n")
  }
  pkg_sb.write_string("}\n")

  // Pack external data.bin if needed
  let data_offsets : Array[(Int32, Int32)] = Array(capacity=m.datas.length())
  let data_bin : Bytes? = if plan.use_external_data {
    let all = FixedArray::make(plan.total_data_bytes, b'\x00')
    let mut off = 0
    for d in m.datas {
      let n = d.data.length()
      data_offsets.push((off, n))
      for i = 0; i < n; i = i + 1 {
        all[off + i] = d.data[i]
      }
      off += n
    }
    Some(Bytes::from_array(all))
  } else {
    None
  }

  // boot/register.mbt (split into small top-level helper functions for fast compilation)
  let reg = StringBuilder(capacity=4096)
  let reg_batch = 500
  let num_batches = (plan.funcs.length() + reg_batch - 1) / reg_batch
  for b = 0; b < num_batches; b = b + 1 {
    reg.write_string(
      "///|\nfn register_funcs_\{b}(rt : @rt.Runtime) -> Unit {\n",
    )
    let start_f = b * reg_batch
    let end_f = if start_f + reg_batch < plan.funcs.length() {
      start_f + reg_batch
    } else {
      plan.funcs.length()
    }
    for fi = start_f; fi < end_f; fi = fi + 1 {
      let fp = plan.funcs[fi]
      if fp.chunk_id == -2 {
        continue
      }
      let packed = (fp.sig_id << 20) | fp.slot_in_sig
      reg.write_string("  rt.func_packed[\{fp.wasm_idx}] = \{packed}\n")
      match fp.import_field {
        Some(field) =>
          reg.write_string(
            "  rt.fn_sig_\{fp.sig_id}[\{fp.slot_in_sig}] = rt.host.\{field}\n",
          )
        None =>
          if fp.chunk_id == -3 {
            let ft = plan.canonical_sigs[fp.sig_id]
            let label = match fp.override_field {
              Some(f) => f
              None => fp.mbt_name
            }
            reg.write_string(
              "  rt.fn_sig_\{fp.sig_id}[\{fp.slot_in_sig}] = fn(_rt",
            )
            for p = 0; p < ft.params.length(); p = p + 1 {
              reg.write_string(", _p\{p}")
            }
            reg.write_string(
              ") { abort(\"unimplemented override: \{label}\") }\n",
            )
          } else {
            let cname = chunk_pkg_name(fp.chunk_id)
            reg.write_string(
              "  rt.fn_sig_\{fp.sig_id}[\{fp.slot_in_sig}] = @\{cname}.\{fp.mbt_name}\n",
            )
          }
      }
    }
    reg.write_string("}\n\n")
  }

  // apply_overrides
  reg.write_string(
    "///|\nfn apply_overrides(rt : @rt.Runtime, overrides : @rt.Overrides) -> Unit {\n",
  )
  let mut has_overrides = false
  for fp in plan.funcs {
    match fp.override_field {
      Some(field) => {
        has_overrides = true
        reg.write_string("  match overrides.\{field} {\n")
        reg.write_string(
          "    Some(f) => rt.fn_sig_\{fp.sig_id}[\{fp.slot_in_sig}] = f\n",
        )
        reg.write_string("    None => ()\n")
        reg.write_string("  }\n")
      }
      None => ()
    }
  }
  if !has_overrides {
    reg.write_string("  ignore(rt)\n  ignore(overrides)\n")
  }
  reg.write_string("}\n\n")

  reg.write_string(
    "///|\nfn register_all(rt : @rt.Runtime, data_bin : Bytes, overrides : @rt.Overrides) -> Unit {\n",
  )
  reg.write_string("  ignore(data_bin)\n")
  for b = 0; b < num_batches; b = b + 1 {
    reg.write_string("  register_funcs_\{b}(rt)\n")
  }
  reg.write_string("  apply_overrides(rt, overrides)\n")

  // Initialize defined globals
  for i = 0; i < m.globals.length(); i = i + 1 {
    let g = m.globals[i]
    let gidx = plan.num_imported_globals + i
    let expr = eval_const_expr_mbt(g.init, g.val_type)
    reg.write_string("  rt.g_\{gidx} = \{expr}\n")
  }

  // Initialize element segments & active table entries
  for i = 0; i < m.elems.length(); i = i + 1 {
    let seg = m.elems[i]
    match seg.mode {
      Active(tidx, offset_expr) => {
        let off = eval_const_i32(offset_expr)
        for j = 0; j < seg.func_indices.length(); j = j + 1 {
          reg.write_string(
            "  rt.table_set(\{tidx}, \{off + j}, \{seg.func_indices[j]})\n",
          )
        }
      }
      Passive => {
        reg.write_string("  rt.elem_segs[\{i}] = [")
        for j = 0; j < seg.func_indices.length(); j = j + 1 {
          if j > 0 {
            reg.write_string(", ")
          }
          reg.write_string(seg.func_indices[j].to_string())
        }
        reg.write_string("]\n")
      }
      Declarative => ()
    }
  }

  // Initialize data segments
  for i = 0; i < m.datas.length(); i = i + 1 {
    let seg = m.datas[i]
    if plan.use_external_data {
      let (bin_off, bin_len) = data_offsets[i]
      match seg.mode {
        Active(_, offset_expr) => {
          let mem_off = eval_const_i32(offset_expr)
          reg.write_string(
            "  rt.mem.write_slice(\{mem_off}, data_bin, \{bin_off}, \{bin_len})\n",
          )
        }
        Passive => {
          reg.write_string("  {\n")
          reg.write_string(
            "    let buf = FixedArray::make(\{bin_len}, b'\\x00')\n",
          )
          reg.write_string(
            "    for k = 0; k < \{bin_len}; k = k + 1 { buf[k] = data_bin[\{bin_off} + k] }\n",
          )
          reg.write_string("    rt.data_segs[\{i}] = Bytes::from_array(buf)\n")
          reg.write_string("  }\n")
        }
      }
    } else {
      let inline_chunk = 2048
      let total_len = seg.data.length()
      match seg.mode {
        Active(_, offset_expr) => {
          let mem_off = eval_const_i32(offset_expr)
          if total_len == 0 {
            ()
          } else {
            let mut off = 0
            while off < total_len {
              let n = if total_len - off < inline_chunk {
                total_len - off
              } else {
                inline_chunk
              }
              let lit = emit_bytes_literal_slice(seg.data, off, n)
              let dst = mem_off + off
              reg.write_string("  rt.mem.write_bytes(\{dst}, \{lit})\n")
              off = off + n
            }
          }
        }
        Passive =>
          if total_len <= inline_chunk {
            let lit = emit_bytes_literal_slice(seg.data, 0, total_len)
            reg.write_string("  rt.data_segs[\{i}] = \{lit}\n")
          } else {
            reg.write_string("  {\n")
            reg.write_string(
              "    let buf = FixedArray::make(\{total_len}, b'\\x00')\n",
            )
            let mut off = 0
            while off < total_len {
              let n = if total_len - off < inline_chunk {
                total_len - off
              } else {
                inline_chunk
              }
              let lit = emit_bytes_literal_slice(seg.data, off, n)
              reg.write_string(
                "    let c = \{lit}; for k = 0; k < \{n}; k = k + 1 { buf[\{off} + k] = c[k] }\n",
              )
              off = off + n
            }
            reg.write_string(
              "    rt.data_segs[\{i}] = Bytes::from_array(buf)\n",
            )
            reg.write_string("  }\n")
          }
      }
    }
  }

  // Start function
  match m.start {
    Some(fidx) => {
      let fp = plan.funcs[fidx]
      reg.write_string("  (rt.fn_sig_\{fp.sig_id}[\{fp.slot_in_sig}])(rt)\n")
    }
    None => ()
  }
  reg.write_string("}\n")

  // boot/module.mbt
  let mod_sb = StringBuilder(capacity=2048)
  mod_sb.write_string(
    (
      #|///|
      #|pub(all) struct Module {
      #|  rt : @rt.Runtime
      #|}
      #|
      #|///|
      #|pub fn Module::new(
      #|  host? : @rt.Host = @rt.Host::stub(),
      #|  overrides? : @rt.Overrides = @rt.Overrides::none(),
      #|  data_bin? : Bytes = b"",
      #|) -> Module {
      #|  let rt = @rt.Runtime::new(host)
      #|  register_all(rt, data_bin, overrides)
      #|  { rt, }
      #|}
      #|
      #|///|
      #|pub fn Module::snapshot(self : Module) -> @rt.Snapshot {
      #|  self.rt.snapshot()
      #|}
      #|
      #|///|
      #|pub fn Module::restore(self : Module, snap : @rt.Snapshot) -> Unit {
      #|  self.rt.restore(snap)
      #|}
      #|
    ),
  )

  let used_export_names : Map[String, Int32] = Map([])
  used_export_names["new"] = 1
  used_export_names["snapshot"] = 1
  used_export_names["restore"] = 1
  for exp in m.exports {
    let base = sanitize_ident(exp.name)
    let mname = match used_export_names.get(base) {
      None => {
        used_export_names[base] = 1
        base
      }
      Some(c) => {
        used_export_names[base] = c + 1
        base + "_" + c.to_string()
      }
    }
    match exp.kind {
      Func => {
        let fp = plan.funcs[exp.index]
        let ft = plan.canonical_sigs[fp.sig_id]
        mod_sb.write_string("\n///|\npub fn Module::\{mname}(self : Module")
        for i = 0; i < ft.params.length(); i = i + 1 {
          mod_sb.write_string(", p_\{i} : \{valtype_to_mbt(ft.params[i])}")
        }
        mod_sb.write_string(") -> \{results_to_mbt(ft.results)} {\n")
        mod_sb.write_string(
          "  (self.rt.fn_sig_\{fp.sig_id}[\{fp.slot_in_sig}])(self.rt",
        )
        for i = 0; i < ft.params.length(); i = i + 1 {
          mod_sb.write_string(", p_\{i}")
        }
        mod_sb.write_string(")\n}\n")
      }
      Global => {
        let vt = plan.global_types[exp.index]
        mod_sb.write_string(
          "\n///|\npub fn Module::\{mname}(self : Module) -> \{valtype_to_mbt(vt)} {\n",
        )
        mod_sb.write_string("  self.rt.g_\{exp.index}\n}\n")
      }
      Memory => {
        mod_sb.write_string(
          "\n///|\npub fn Module::\{mname}(self : Module) -> @rt.Memory {\n",
        )
        mod_sb.write_string("  self.rt.mem\n}\n")
      }
      Table => ()
    }
  }

  (pkg_sb.to_string(), reg.to_string(), mod_sb.to_string(), data_bin)
}

///|
fn json_escape_str(s : String) -> String {
  let sb = StringBuilder(capacity=s.length() + 2)
  sb.write_char('"')
  for ch in s {
    if ch == '"' {
      sb.write_string("\\\"")
    } else if ch == '\\' {
      sb.write_string("\\\\")
    } else if ch == '\n' {
      sb.write_string("\\n")
    } else if ch == '\r' {
      sb.write_string("\\r")
    } else if ch == '\t' {
      sb.write_string("\\t")
    } else {
      sb.write_char(ch)
    }
  }
  sb.write_char('"')
  sb.to_string()
}

///|
fn func_ref_symbol(plan : ModulePlan, fidx : Int32) -> String? {
  if fidx < 0 || fidx >= plan.funcs.length() {
    return None
  }
  let fp = plan.funcs[fidx]
  if fp.chunk_id == -2 {
    return None
  }
  match fp.import_field {
    Some(field) => Some("host." + field)
    None => Some(fp.mbt_name)
  }
}

///|
fn collect_fn_meta_edges(
  instrs : Array[Instr],
  plan : ModulePlan,
  direct : Map[String, Bool],
  indirect_sigs : Map[Int32, Bool],
  ref_funcs : Map[Int32, Bool],
) -> Unit {
  for instr in instrs {
    match instr {
      Call(fidx) =>
        match func_ref_symbol(plan, fidx) {
          Some(sym) => direct[sym] = true
          None => ()
        }
      CallIndirect(tidx, _) =>
        if tidx >= 0 && tidx < plan.type_to_sig.length() {
          indirect_sigs[plan.type_to_sig[tidx]] = true
        }
      RefFunc(fidx) => ref_funcs[fidx] = true
      Block(_, body) | Loop(_, body) =>
        collect_fn_meta_edges(body, plan, direct, indirect_sigs, ref_funcs)
      If(_, then_b, else_b) => {
        collect_fn_meta_edges(then_b, plan, direct, indirect_sigs, ref_funcs)
        collect_fn_meta_edges(else_b, plan, direct, indirect_sigs, ref_funcs)
      }
      _ => ()
    }
  }
}

///|
fn emit_w2m_meta_json(m : WasmModule, plan : ModulePlan) -> String {
  let sb = StringBuilder(capacity=8192)
  let min_pages = if plan.has_memory { plan.mem_min } else { 0 }
  let max_pages = if plan.has_memory { plan.mem_max } else { 0 }
  sb.write_string("{\n")
  sb.write_string("  \"schema\": 2,\n")
  sb.write_string("  \"module\": \{json_escape_str(plan.mod_name)},\n")
  sb.write_string("  \"memInitial\": \{min_pages},\n")
  sb.write_string("  \"memMax\": \{max_pages},\n")
  let shared_s = if plan.mem_shared { "true" } else { "false" }
  sb.write_string("  \"memShared\": \{shared_s},\n")

  // sigLengths
  sb.write_string("  \"sigLengths\": {")
  for sid = 0; sid < plan.canonical_sigs.length(); sid = sid + 1 {
    if sid > 0 {
      sb.write_string(", ")
    }
    sb.write_string("\"fn_sig_\{sid}\": \{plan.sig_counts[sid]}")
  }
  sb.write_string("},\n")

  // imports & hostAssigns & chunkAssigns & funcPacked
  sb.write_string("  \"imports\": [")
  let mut imp_first = true
  for fp in plan.funcs {
    match (fp.import_field, fp.import_origin) {
      (Some(field), Some((omod, oname))) => {
        if !imp_first {
          sb.write_string(", ")
        }
        imp_first = false
        sb.write_string(
          "[\{json_escape_str(omod)}, \{json_escape_str(oname)}, \{json_escape_str(field)}, \{fp.sig_id}, \{fp.slot_in_sig}]",
        )
      }
      _ => ()
    }
  }
  sb.write_string("],\n")

  sb.write_string("  \"hostAssigns\": [")
  let mut ha_first = true
  for fp in plan.funcs {
    match fp.import_field {
      Some(field) => {
        if !ha_first {
          sb.write_string(", ")
        }
        ha_first = false
        sb.write_string(
          "[\"fn_sig_\{fp.sig_id}\", \{fp.slot_in_sig}, \{json_escape_str(field)}]",
        )
      }
      None => ()
    }
  }
  sb.write_string("],\n")

  sb.write_string("  \"chunkAssigns\": [")
  let mut ca_first = true
  for fp in plan.funcs {
    if fp.chunk_id >= 0 {
      if !ca_first {
        sb.write_string(", ")
      }
      ca_first = false
      let cname = chunk_pkg_name(fp.chunk_id)
      let is_ov = if fp.override_field is Some(_) { "true" } else { "false" }
      sb.write_string(
        "[\"fn_sig_\{fp.sig_id}\", \{fp.slot_in_sig}, \"\{cname}\", \"\{fp.mbt_name}\", \{fp.wasm_idx}, \{is_ov}]",
      )
    }
  }
  sb.write_string("],\n")

  sb.write_string("  \"funcPacked\": [")
  for i = 0; i < plan.funcs.length(); i = i + 1 {
    if i > 0 {
      sb.write_string(",")
    }
    let fp = plan.funcs[i]
    if fp.chunk_id == -2 {
      sb.write_string("-1")
    } else {
      let packed = (fp.sig_id << 20) | fp.slot_in_sig
      sb.write_string(packed.to_string())
    }
  }
  sb.write_string("],\n")

  // table0
  sb.write_string("  \"table0\": [")
  if plan.table_mins.length() > 0 {
    let t0_len = plan.table_mins[0]
    let t0 = FixedArray::make(t0_len, -1)
    for elem in m.elems {
      match elem.mode {
        Active(table_idx, offset_expr) =>
          if table_idx == 0 {
            let off = eval_const_i32(offset_expr)
            for j = 0; j < elem.func_indices.length(); j = j + 1 {
              let idx = off + j
              if idx >= 0 && idx < t0_len {
                t0[idx] = elem.func_indices[j]
              }
            }
          }
        _ => ()
      }
    }
    for j = 0; j < t0_len; j = j + 1 {
      if j > 0 {
        sb.write_string(",")
      }
      sb.write_string(t0[j].to_string())
    }
  }
  sb.write_string("],\n")

  // dataWrites
  sb.write_string("  \"dataWrites\": [")
  if plan.use_external_data {
    let mut dw_first = true
    let mut bin_off = 0
    for d in m.datas {
      let dlen = d.data.length()
      match d.mode {
        Active(_, offset_expr) => {
          let mem_off = eval_const_i32(offset_expr)
          if !dw_first {
            sb.write_string(", ")
          }
          dw_first = false
          sb.write_string("[\{mem_off}, \{bin_off}, \{dlen}]")
        }
        Passive => ()
      }
      bin_off += dlen
    }
  }
  sb.write_string("],\n")

  // globalsInit & globalsTypes
  sb.write_string("  \"globalsInit\": {")
  let mut gi_first = true
  for i = 0; i < m.globals.length(); i = i + 1 {
    let gidx = plan.num_imported_globals + i
    let g = m.globals[i]
    let val_json = match g.init {
      [I32Const(v)] => v.to_string()
      [I64Const(v)] => json_escape_str(v.to_string() + "n")
      [F32Const(v)] =>
        json_escape_str("f32:" + v.reinterpret_as_int().to_string())
      [F64Const(v)] =>
        json_escape_str("f64:" + v.reinterpret_as_int64().to_string())
      [RefNull(_)] => "-1"
      [RefFunc(idx)] => idx.to_string()
      [GlobalGet(idx)] => json_escape_str("g_" + idx.to_string())
      _ => "0"
    }
    if !gi_first {
      sb.write_string(", ")
    }
    gi_first = false
    sb.write_string("\"g_\{gidx}\": \{val_json}")
  }
  sb.write_string("},\n")

  sb.write_string("  \"globalsTypes\": {")
  for i = 0; i < plan.global_types.length(); i = i + 1 {
    if i > 0 {
      sb.write_string(", ")
    }
    sb.write_string("\"g_\{i}\": \"\{valtype_to_mbt(plan.global_types[i])}\"")
  }
  sb.write_string("},\n")

  // startCall
  match m.start {
    Some(sidx) => {
      let fp = plan.funcs[sidx]
      sb.write_string(
        "  \"startCall\": [\"fn_sig_\{fp.sig_id}\", \{fp.slot_in_sig}],\n",
      )
    }
    None => sb.write_string("  \"startCall\": null,\n")
  }

  // exportsFn & exportsGlobal
  sb.write_string("  \"exportsFn\": {")
  let mut ef_first = true
  for exp in m.exports {
    match exp.kind {
      Func => {
        let fp = plan.funcs[exp.index]
        if fp.chunk_id != -2 {
          if !ef_first {
            sb.write_string(", ")
          }
          ef_first = false
          sb.write_string(
            "\{json_escape_str(exp.name)}: [\"fn_sig_\{fp.sig_id}\", \{fp.slot_in_sig}, \{fp.wasm_idx}]",
          )
        }
      }
      _ => ()
    }
  }
  sb.write_string("},\n")

  sb.write_string("  \"exportsGlobal\": {")
  let mut eg_first = true
  for exp in m.exports {
    match exp.kind {
      Global => {
        if !eg_first {
          sb.write_string(", ")
        }
        eg_first = false
        sb.write_string("\{json_escape_str(exp.name)}: \"g_\{exp.index}\"")
      }
      _ => ()
    }
  }
  sb.write_string("},\n")

  // Collect addressTakenBySig and callGraph
  let addr_taken_fidxs : Map[Int32, Bool] = Map([])
  for elem in m.elems {
    for fidx in elem.func_indices {
      if fidx >= 0 {
        addr_taken_fidxs[fidx] = true
      }
    }
  }
  for g in m.globals {
    match g.init {
      [RefFunc(fidx)] => addr_taken_fidxs[fidx] = true
      _ => ()
    }
  }

  sb.write_string("  \"callGraph\": {\n")
  let cg_entries : Array[(Int32, FuncPlan)] = []
  for def_i in plan.reachable_def_indices {
    let fidx = plan.num_imported_funcs + def_i
    cg_entries.push((def_i, plan.funcs[fidx]))
  }
  cg_entries.sort_by(fn(a, b) { a.1.wasm_idx.compare(b.1.wasm_idx) })
  for i = 0; i < cg_entries.length(); i = i + 1 {
    let (def_i, fp) = cg_entries[i]
    let direct_map : Map[String, Bool] = Map([])
    let ind_map : Map[Int32, Bool] = Map([])
    if def_i >= 0 && def_i < m.codes.length() {
      collect_fn_meta_edges(
        m.codes[def_i].body,
        plan,
        direct_map,
        ind_map,
        addr_taken_fidxs,
      )
    }
    let direct_list : Array[String] = []
    direct_map.each(fn(k, _) { direct_list.push(k) })
    direct_list.sort()
    let ind_list : Array[Int32] = []
    ind_map.each(fn(k, _) { ind_list.push(k) })
    ind_list.sort()

    let cname = chunk_pkg_name(fp.chunk_id)
    sb.write_string(
      "    \"\{fp.mbt_name}\": {\"chunk\": \"\{cname}\", \"sig\": \"fn_sig_\{fp.sig_id}\", \"slot\": \{fp.slot_in_sig}, \"direct\": [",
    )
    for j = 0; j < direct_list.length(); j = j + 1 {
      if j > 0 {
        sb.write_string(", ")
      }
      sb.write_string(json_escape_str(direct_list[j]))
    }
    sb.write_string("], \"indirectSigs\": [")
    for j = 0; j < ind_list.length(); j = j + 1 {
      if j > 0 {
        sb.write_string(", ")
      }
      sb.write_string("\"fn_sig_\{ind_list[j]}\"")
    }
    sb.write_string("]}")
    if i + 1 < cg_entries.length() {
      sb.write_string(",")
    }
    sb.write_string("\n")
  }
  sb.write_string("  },\n")

  // addressTakenBySig
  let by_sig : Map[Int32, Array[String]] = Map([])
  let taken_list : Array[Int32] = []
  addr_taken_fidxs.each(fn(fidx, _) { taken_list.push(fidx) })
  taken_list.sort()
  for fidx in taken_list {
    if fidx >= 0 && fidx < plan.funcs.length() {
      let fp = plan.funcs[fidx]
      match func_ref_symbol(plan, fidx) {
        Some(sym) =>
          match by_sig.get(fp.sig_id) {
            Some(arr) => arr.push(sym)
            None => by_sig[fp.sig_id] = [sym]
          }
        None => ()
      }
    }
  }
  sb.write_string("  \"addressTakenBySig\": {")
  let mut ats_first = true
  for sid = 0; sid < plan.canonical_sigs.length(); sid = sid + 1 {
    match by_sig.get(sid) {
      Some(arr) => {
        arr.sort()
        if !ats_first {
          sb.write_string(", ")
        }
        ats_first = false
        sb.write_string("\"fn_sig_\{sid}\": [")
        for j = 0; j < arr.length(); j = j + 1 {
          if j > 0 {
            sb.write_string(", ")
          }
          sb.write_string(json_escape_str(arr[j]))
        }
        sb.write_string("]")
      }
      None => ()
    }
  }
  sb.write_string("}\n")
  sb.write_string("}\n")
  sb.to_string()
}

///|
pub fn transpile(
  m : WasmModule,
  cfg : TranspileConfig,
) -> TranspileOutput raise TranspileError {
  let plan = build_module_plan(m, cfg)
  let files : Array[GeneratedFile] = []

  // Root moon.mod
  let moon_mod = "name = \"\{cfg.mod_name}\"\nversion = \"0.1.0\"\npreferred_target = \"native\"\n"
  files.push({ path: "moon.mod", content: moon_mod, })

  // rt/ package
  files.push({ path: "rt/moon.pkg", content: "\n", })
  files.push({ path: "rt/memory.mbt", content: emit_rt_memory(), })
  files.push({ path: "rt/ops.mbt", content: emit_rt_ops(), })
  files.push({ path: "rt/runtime.mbt", content: emit_rt_runtime(m, plan), })

  // chunk_NNN/ packages (only reachable functions!)
  let opt_stats = OptStats::new()
  let num_live = plan.reachable_def_indices.length()
  let chunk_pkg_content = "import {\n  \"\{cfg.mod_name}/rt\" @rt,\n}\n\nwarnings = \"-1-2-10-14-15-37\"\n"
  for c = 0; c < plan.num_chunks; c = c + 1 {
    let cname = chunk_pkg_name(c)
    files.push({ path: "\{cname}/moon.pkg", content: chunk_pkg_content, })
    let start_i = c * plan.chunk_size
    let end_i = if start_i + plan.chunk_size < num_live {
      start_i + plan.chunk_size
    } else {
      num_live
    }
    let sb = StringBuilder(capacity=4096)
    for k = start_i; k < end_i; k = k + 1 {
      let def_i = plan.reachable_def_indices[k]
      sb.write_string(emit_defined_function(m, plan, def_i, opt_stats))
    }
    files.push({ path: "\{cname}/funcs.mbt", content: sb.to_string(), })
  }

  // boot/ package
  let (boot_pkg, boot_reg, boot_mod, data_bin) = emit_boot_files(m, plan)
  files.push({ path: "boot/moon.pkg", content: boot_pkg, })
  files.push({ path: "boot/register.mbt", content: boot_reg, })
  files.push({ path: "boot/module.mbt", content: boot_mod, })
  files.push({ path: "w2m_meta.json", content: emit_w2m_meta_json(m, plan), })

  {
    files,
    data_bin,
    stats: {
      num_imports: plan.num_imported_funcs,
      num_defined_funcs: num_live,
      num_dropped_funcs: plan.num_dropped_funcs,
      num_overridden_funcs: plan.num_overridden_funcs,
      num_chunks: plan.num_chunks,
      num_canonical_sigs: plan.canonical_sigs.length(),
      total_data_bytes: plan.total_data_bytes,
      opt_mem_addr_elided: opt_stats.mem_addr_elided,
      opt_mem_bce_elided: opt_stats.mem_bce_elided,
      opt_mem_dom_bce_elided: opt_stats.mem_dom_bce_elided,
      opt_div_trap_elided: opt_stats.div_trap_elided,
      opt_atomic_align_elided: opt_stats.atomic_align_elided,
      opt_b2i_elided: opt_stats.b2i_elided,
      opt_stack_flushes_elided: opt_stats.stack_flushes_elided,
      opt_recover_r01_applied: opt_stats.recover_r01_applied,
      opt_recover_r02_applied: opt_stats.recover_r02_applied,
      opt_recover_r03_applied: opt_stats.recover_r03_applied,
      opt_recover_r04_applied: opt_stats.recover_r04_applied,
      opt_recover_r05_applied: opt_stats.recover_r05_applied,
      opt_recover_if_expr_applied: opt_stats.recover_if_expr_applied,
      opt_recover_candidates: opt_stats.recover_candidates,
      opt_recover_rejected: opt_stats.recover_rejected,
      direct_intra_chunk_calls: opt_stats.direct_intra_chunk_calls,
      indirect_cross_chunk_calls: opt_stats.indirect_cross_chunk_calls,
    },
  }
}
