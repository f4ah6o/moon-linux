///|
priv struct FuncPlan {
  wasm_idx : Int32
  sig_id : Int32
  slot_in_sig : Int32
  chunk_id : Int32 // -1 for imported, -2 for dead/dropped, -3 for overridden w/ dropped body
  mbt_name : String
  import_field : String? // field name on Host struct if imported
  import_origin : (String, String)? // original (module_name, name) if imported
  override_field : String? // field name on Overrides struct if overridable
}

///|
priv struct ModulePlan {
  mod_name : String
  chunk_size : Int32
  num_chunks : Int32
  num_dropped_funcs : Int32
  num_overridden_funcs : Int32
  reachable_def_indices : Array[Int32]
  canonical_sigs : Array[FuncType]
  type_to_sig : Array[Int32] // wasm type_idx -> canonical sig_id
  sig_counts : Array[Int32] // number of functions per canonical sig_id
  funcs : Array[FuncPlan] // indexed by wasm func idx (imports first, then defined)
  num_imported_funcs : Int32
  global_types : Array[ValType]
  num_imported_globals : Int32
  mem_min : Int32
  mem_max : Int32
  mem_shared : Bool
  has_memory : Bool
  table_mins : Array[Int32]
  table_maxs : Array[Int32]
  use_external_data : Bool
  total_data_bytes : Int32
}

///|
fn build_module_plan(
  m : WasmModule,
  cfg : TranspileConfig,
) -> ModulePlan raise TranspileError {
  let sig_map : Map[String, Int32] = Map([])
  let canonical_sigs : Array[FuncType] = []
  let type_to_sig : Array[Int32] = Array(capacity=m.types.length())
  for ft in m.types {
    let k = sig_key(ft)
    let sid = match sig_map.get(k) {
      Some(id) => id
      None => {
        let id = canonical_sigs.length()
        sig_map[k] = id
        canonical_sigs.push(ft)
        id
      }
    }
    type_to_sig.push(sid)
  }

  let sig_counts = Array::make(canonical_sigs.length(), 0)
  let funcs : Array[FuncPlan] = []
  let used_import_fields : Map[String, Int32] = Map([])

  let mut mem_min = 0
  let mut mem_max = 65536
  let mut mem_shared = false
  let mut has_memory = false
  let global_types : Array[ValType] = []
  let table_mins : Array[Int32] = []
  let table_maxs : Array[Int32] = []

  for imp in m.imports {
    match imp.desc {
      Func(tidx) => {
        if tidx < 0 || tidx >= type_to_sig.length() {
          raise TranspileError("invalid import type index \{tidx}")
        }
        let sid = type_to_sig[tidx]
        let slot = sig_counts[sid]
        sig_counts[sid] = slot + 1
        let base_field = sanitize_ident(imp.module_name + "_" + imp.name)
        let field = match used_import_fields.get(base_field) {
          None => {
            used_import_fields[base_field] = 1
            base_field
          }
          Some(c) => {
            used_import_fields[base_field] = c + 1
            base_field + "_" + c.to_string()
          }
        }
        let fidx = funcs.length()
        funcs.push({
          wasm_idx: fidx,
          sig_id: sid,
          slot_in_sig: slot,
          chunk_id: -1,
          mbt_name: "imp_" + fidx.to_string(),
          import_field: Some(field),
          import_origin: Some((imp.module_name, imp.name)),
          override_field: None,
        })
      }
      Memory(lim) => {
        has_memory = true
        mem_min = lim.min
        mem_shared = lim.shared
        mem_max = match lim.max {
          Some(mx) => mx
          None => 65536
        }
      }
      Global(vt, _) => global_types.push(vt)
      Table(_, lim) => {
        table_mins.push(lim.min)
        table_maxs.push(
          match lim.max {
            Some(mx) => mx
            None => -1
          },
        )
      }
    }
  }
  let num_imported_funcs = funcs.length()
  let num_imported_globals = global_types.length()

  for mem in m.memories {
    if !has_memory {
      has_memory = true
      mem_min = mem.min
      mem_shared = mem.shared
      mem_max = match mem.max {
        Some(mx) => mx
        None => 65536
      }
    }
  }
  for g in m.globals {
    global_types.push(g.val_type)
  }
  for t in m.tables {
    table_mins.push(t.limits.min)
    table_maxs.push(
      match t.limits.max {
        Some(mx) => mx
        None => -1
      },
    )
  }

  let chunk_size = if cfg.chunk_size <= 0 { 250 } else { cfg.chunk_size }
  let num_defined = m.func_type_indices.length()

  let override_set : Map[String, Bool] = Map([])
  for name in cfg.override_funcs {
    override_set[name] = true
  }
  let export_func_names : Map[Int32, Array[String]] = Map([])
  for exp in m.exports {
    match exp.kind {
      Func =>
        match export_func_names.get(exp.index) {
          Some(arr) => arr.push(exp.name)
          None => export_func_names[exp.index] = [exp.name]
        }
      _ => ()
    }
  }
  let matched_overrides : Map[Int32, String] = Map([])
  let skip_body_fidxs : Map[Int32, Bool] = Map([])
  if override_set.length() > 0 {
    for i = 0; i < num_defined; i = i + 1 {
      let fidx = num_imported_funcs + i
      let mut hit : String? = None
      match m.func_names.get(fidx) {
        Some(n) => if override_set.contains(n) { hit = Some(n) }
        None => ()
      }
      if hit is None {
        match export_func_names.get(fidx) {
          Some(names) =>
            for n in names {
              if override_set.contains(n) {
                hit = Some(n)
                break
              }
            }
          None => ()
        }
      }
      match hit {
        Some(n) => {
          matched_overrides[fidx] = n
          if cfg.drop_overridden_bodies {
            skip_body_fidxs[fidx] = true
          }
        }
        None => ()
      }
    }
  }

  let reachable = if cfg.enable_dce {
    compute_reachable_funcs(m, num_imported_funcs, skip_body_fidxs)
  } else {
    FixedArray::make(num_imported_funcs + num_defined, true)
  }
  let reachable_def_indices : Array[Int32] = []
  let used_override_fields : Map[String, Int32] = Map([])
  let mut num_dropped_funcs = 0
  let mut num_overridden_funcs = 0

  for i = 0; i < num_defined; i = i + 1 {
    let fidx = num_imported_funcs + i
    let tidx = m.func_type_indices[i]
    let sid = type_to_sig[tidx]
    if reachable[fidx] {
      let slot = sig_counts[sid]
      sig_counts[sid] = slot + 1
      let override_field : String? = match matched_overrides.get(fidx) {
        Some(raw_name) => {
          num_overridden_funcs += 1
          let base = sanitize_ident(raw_name)
          let field = match used_override_fields.get(base) {
            None => {
              used_override_fields[base] = 1
              base
            }
            Some(c) => {
              used_override_fields[base] = c + 1
              base + "_" + c.to_string()
            }
          }
          Some(field)
        }
        None => None
      }
      if override_field is Some(_) && cfg.drop_overridden_bodies {
        funcs.push({
          wasm_idx: fidx,
          sig_id: sid,
          slot_in_sig: slot,
          chunk_id: -3,
          mbt_name: "f_" + fidx.to_string(),
          import_field: None,
          import_origin: None,
          override_field,
        })
      } else {
        let live_idx = reachable_def_indices.length()
        reachable_def_indices.push(i)
        let chunk_id = live_idx / chunk_size
        funcs.push({
          wasm_idx: fidx,
          sig_id: sid,
          slot_in_sig: slot,
          chunk_id,
          mbt_name: "f_" + fidx.to_string(),
          import_field: None,
          import_origin: None,
          override_field,
        })
      }
    } else {
      num_dropped_funcs += 1
      funcs.push({
        wasm_idx: fidx,
        sig_id: sid,
        slot_in_sig: -1,
        chunk_id: -2,
        mbt_name: "f_" + fidx.to_string(),
        import_field: None,
        import_origin: None,
        override_field: None,
      })
    }
  }
  let num_live = reachable_def_indices.length()
  let num_chunks = if num_live == 0 {
    0
  } else {
    (num_live + chunk_size - 1) / chunk_size
  }

  let mut total_data_bytes = 0
  for d in m.datas {
    total_data_bytes += d.data.length()
  }
  let use_external_data = total_data_bytes > cfg.external_data_threshold

  {
    mod_name: cfg.mod_name,
    chunk_size,
    num_chunks,
    num_dropped_funcs,
    num_overridden_funcs,
    reachable_def_indices,
    canonical_sigs,
    type_to_sig,
    sig_counts,
    funcs,
    num_imported_funcs,
    global_types,
    num_imported_globals,
    mem_min,
    mem_max,
    mem_shared,
    has_memory,
    table_mins,
    table_maxs,
    use_external_data,
    total_data_bytes,
  }
}

///|
priv struct Frame {
  label : String
  is_loop : Bool
  base_height : Int32
  params : Array[ValType]
  results : Array[ValType]
}

///|
priv struct FuncEmitter {
  m : WasmModule
  plan : ModulePlan
  cur_chunk : Int32
  fn_results : Array[ValType]
  local_types : Array[ValType]
  sb : StringBuilder
  mut label_counter : Int32
  stack : Array[(ValType, String?)]
  frames : Array[Frame]
  mut is_unreachable : Bool
  mut max_i32 : Int32
  mut max_i64 : Int32
  mut max_f32 : Int32
  mut max_f64 : Int32
}

///|
fn FuncEmitter::slot_name(
  self : FuncEmitter,
  depth : Int32,
  vt : ValType,
) -> String {
  match vt {
    I32 | FuncRef | ExternRef | V128 => {
      if depth + 1 > self.max_i32 {
        self.max_i32 = depth + 1
      }
      "s_i32_" + depth.to_string()
    }
    I64 => {
      if depth + 1 > self.max_i64 {
        self.max_i64 = depth + 1
      }
      "s_i64_" + depth.to_string()
    }
    F32 => {
      if depth + 1 > self.max_f32 {
        self.max_f32 = depth + 1
      }
      "s_f32_" + depth.to_string()
    }
    F64 => {
      if depth + 1 > self.max_f64 {
        self.max_f64 = depth + 1
      }
      "s_f64_" + depth.to_string()
    }
  }
}

///|
fn FuncEmitter::line(self : FuncEmitter, s : String) -> Unit {
  self.sb.write_string(s)
  self.sb.write_char('\n')
}

///|
fn FuncEmitter::flush_stack(self : FuncEmitter) -> Unit {
  for i = 0; i < self.stack.length(); i = i + 1 {
    let (vt, pending) = self.stack[i]
    match pending {
      Some(expr) => {
        let slot = self.slot_name(i, vt)
        if expr != slot {
          self.line(slot + " = " + expr)
        }
        self.stack[i] = (vt, None)
      }
      None => ()
    }
  }
}

///|
fn FuncEmitter::push_val(
  self : FuncEmitter,
  vt : ValType,
  expr : String,
) -> Unit {
  if expr.length() <= 240 {
    self.stack.push((vt, Some(expr)))
  } else {
    let depth = self.stack.length()
    let slot = self.slot_name(depth, vt)
    self.line(slot + " = " + expr)
    self.stack.push((vt, None))
  }
}

///|
fn FuncEmitter::push_mat(
  self : FuncEmitter,
  vt : ValType,
  expr : String,
) -> Unit {
  let depth = self.stack.length()
  let slot = self.slot_name(depth, vt)
  self.line(slot + " = " + expr)
  self.stack.push((vt, None))
}

///|
fn FuncEmitter::pop_slot(
  self : FuncEmitter,
) -> (String, ValType) raise TranspileError {
  if self.stack.length() == 0 {
    raise TranspileError("virtual stack underflow")
  }
  let (vt, pending) = self.stack.pop().unwrap()
  let depth = self.stack.length()
  match pending {
    Some(expr) => (expr, vt)
    None => (self.slot_name(depth, vt), vt)
  }
}

///|
fn FuncEmitter::block_sig(
  self : FuncEmitter,
  bt : BlockType,
) -> (Array[ValType], Array[ValType]) raise TranspileError {
  match bt {
    Empty => ([], [])
    Val(vt) => ([], [vt])
    TypeIdx(idx) => {
      if idx < 0 || idx >= self.m.types.length() {
        raise TranspileError("invalid block type idx \{idx}")
      }
      let ft = self.m.types[idx]
      (ft.params, ft.results)
    }
  }
}

///|
fn FuncEmitter::next_label(self : FuncEmitter, prefix : String) -> String {
  let id = self.label_counter
  self.label_counter += 1
  prefix + id.to_string()
}

///|
fn FuncEmitter::emit_branch(
  self : FuncEmitter,
  rel_depth : Int32,
) -> Unit raise TranspileError {
  self.flush_stack()
  let nframes = self.frames.length()
  if rel_depth == nframes {
    // Branch to function top-level = return
    self.emit_return_stmt()
    return
  }
  if rel_depth < 0 || rel_depth > nframes {
    raise TranspileError("invalid branch depth \{rel_depth}")
  }
  let target = self.frames[nframes - 1 - rel_depth]
  let arity_types = if target.is_loop { target.params } else { target.results }
  let arity = arity_types.length()
  if arity > 0 {
    let cur_h = self.stack.length()
    if cur_h < arity {
      raise TranspileError("stack underflow on branch")
    }
    let src_base = cur_h - arity
    if src_base != target.base_height {
      for i = 0; i < arity; i = i + 1 {
        let vt = arity_types[i]
        let src = self.slot_name(src_base + i, vt)
        self.line("let _br_\{i} = \{src}")
      }
      for i = 0; i < arity; i = i + 1 {
        let vt = arity_types[i]
        let dst = self.slot_name(target.base_height + i, vt)
        self.line("\{dst} = _br_\{i}")
      }
    }
  }
  if target.is_loop {
    self.line("continue \{target.label}~")
  } else {
    self.line("break \{target.label}~")
  }
}

///|
fn FuncEmitter::emit_return_stmt(self : FuncEmitter) -> Unit {
  self.flush_stack()
  let n = self.fn_results.length()
  if n == 0 {
    self.line("return")
  } else if n == 1 {
    let cur_h = self.stack.length()
    let src = self.slot_name(cur_h - 1, self.fn_results[0])
    self.line("return \{src}")
  } else {
    let cur_h = self.stack.length()
    let sb = StringBuilder(capacity=32)
    sb.write_string("return (")
    for i = 0; i < n; i = i + 1 {
      if i > 0 {
        sb.write_string(", ")
      }
      sb.write_string(self.slot_name(cur_h - n + i, self.fn_results[i]))
    }
    sb.write_char(')')
    self.line(sb.to_string())
  }
}

///|
fn emit_mem_addr(base : String, offset : Int32) -> String {
  if offset == 0 {
    base
  } else {
    "@rt.mem_addr(\{base}, \{offset})"
  }
}

///|
fn FuncEmitter::emit_call_expr(
  self : FuncEmitter,
  fidx : Int32,
  args : Array[String],
) -> String raise TranspileError {
  if fidx < 0 || fidx >= self.plan.funcs.length() {
    raise TranspileError("invalid func idx \{fidx}")
  }
  let fp = self.plan.funcs[fidx]
  let sb = StringBuilder(capacity=64)
  if fp.chunk_id == self.cur_chunk && fp.override_field is None {
    // Direct intra-chunk call
    sb.write_string(fp.mbt_name)
    sb.write_string("(rt")
  } else {
    // Cross-chunk, imported, or overridable call via rt.fn_sig_K
    sb.write_string("(rt.fn_sig_\{fp.sig_id}[\{fp.slot_in_sig}])(rt")
  }
  for a in args {
    sb.write_string(", ")
    sb.write_string(a)
  }
  sb.write_char(')')
  sb.to_string()
}

///|
fn FuncEmitter::bind_call_results(
  self : FuncEmitter,
  results : Array[ValType],
  call_expr : String,
) -> Unit {
  match results.length() {
    0 => self.line(call_expr)
    1 => self.push_mat(results[0], call_expr)
    n => {
      let names : Array[String] = Array(capacity=n)
      for i = 0; i < n; i = i + 1 {
        names.push("_r_\{i}")
      }
      let lhs = StringBuilder(capacity=32)
      lhs.write_string("let (")
      for i = 0; i < n; i = i + 1 {
        if i > 0 {
          lhs.write_string(", ")
        }
        lhs.write_string(names[i])
      }
      lhs.write_string(") = ")
      lhs.write_string(call_expr)
      self.line(lhs.to_string())
      for i = 0; i < n; i = i + 1 {
        self.push_val(results[i], names[i])
      }
    }
  }
}

///|
fn FuncEmitter::emit_atomic_rmw(
  self : FuncEmitter,
  ma : MemArg,
  out_vt : ValType,
  method_name : String,
  i64_subword : Bool,
) -> Unit raise TranspileError {
  let (v, _) = self.pop_slot()
  let (a, _) = self.pop_slot()
  self.flush_stack()
  let addr = emit_mem_addr(a, ma.offset)
  if i64_subword {
    self.push_mat(
      out_vt,
      "rt.mem.\{method_name}(\{addr}, \{v}.to_int()).to_int64()",
    )
  } else {
    self.push_mat(out_vt, "rt.mem.\{method_name}(\{addr}, \{v})")
  }
}

///|
fn FuncEmitter::emit_atomic_cmpxchg(
  self : FuncEmitter,
  ma : MemArg,
  out_vt : ValType,
  method_name : String,
  i64_subword : Bool,
) -> Unit raise TranspileError {
  let (rep, _) = self.pop_slot()
  let (exp, _) = self.pop_slot()
  let (a, _) = self.pop_slot()
  self.flush_stack()
  let addr = emit_mem_addr(a, ma.offset)
  if i64_subword {
    self.push_mat(
      out_vt,
      "rt.mem.\{method_name}(\{addr}, \{exp}.to_int(), \{rep}.to_int()).to_int64()",
    )
  } else {
    self.push_mat(out_vt, "rt.mem.\{method_name}(\{addr}, \{exp}, \{rep})")
  }
}

///|
fn FuncEmitter::emit_instrs(
  self : FuncEmitter,
  instrs : Array[Instr],
) -> Unit raise TranspileError {
  for instr in instrs {
    if self.is_unreachable {
      return
    }
    self.emit_instr(instr)
  }
}

///|
fn FuncEmitter::emit_instr(
  self : FuncEmitter,
  instr : Instr,
) -> Unit raise TranspileError {
  match instr {
    Unreachable => {
      self.line("abort(\"wasm trap: unreachable\")")
      self.is_unreachable = true
    }
    Nop => ()
    Block(bt, body) => {
      self.flush_stack()
      let (params, results) = self.block_sig(bt)
      let base = self.stack.length() - params.length()
      let lbl = self.next_label("b")
      self.frames.push({
        label: lbl,
        is_loop: false,
        base_height: base,
        params,
        results,
      })
      self.line("\{lbl}~: {")
      self.emit_instrs(body)
      if !self.is_unreachable {
        self.flush_stack()
        // Ensure results sit at base..base+results.length()-1
        let cur_h = self.stack.length()
        let arity = results.length()
        if arity > 0 && cur_h - arity != base {
          let src_base = cur_h - arity
          for i = 0; i < arity; i = i + 1 {
            let src = self.slot_name(src_base + i, results[i])
            self.line("let _end_\{i} = \{src}")
          }
          for i = 0; i < arity; i = i + 1 {
            let dst = self.slot_name(base + i, results[i])
            self.line("\{dst} = _end_\{i}")
          }
        }
      }
      self.line("}")
      let _ = self.frames.pop()
      self.is_unreachable = false
      while self.stack.length() > base {
        let _ = self.stack.pop()
      }
      for r in results {
        let _ = self.slot_name(self.stack.length(), r)
        self.stack.push((r, None))
      }
    }
    Loop(bt, body) => {
      self.flush_stack()
      let (params, results) = self.block_sig(bt)
      let base = self.stack.length() - params.length()
      let lbl = self.next_label("l")
      self.frames.push({
        label: lbl,
        is_loop: true,
        base_height: base,
        params,
        results,
      })
      self.line("\{lbl}~: while true {")
      self.emit_instrs(body)
      if !self.is_unreachable {
        self.flush_stack()
        let cur_h = self.stack.length()
        let arity = results.length()
        if arity > 0 && cur_h - arity != base {
          let src_base = cur_h - arity
          for i = 0; i < arity; i = i + 1 {
            let src = self.slot_name(src_base + i, results[i])
            self.line("let _end_\{i} = \{src}")
          }
          for i = 0; i < arity; i = i + 1 {
            let dst = self.slot_name(base + i, results[i])
            self.line("\{dst} = _end_\{i}")
          }
        }
        self.line("break \{lbl}~")
      }
      self.line("}")
      let _ = self.frames.pop()
      self.is_unreachable = false
      while self.stack.length() > base {
        let _ = self.stack.pop()
      }
      for r in results {
        let _ = self.slot_name(self.stack.length(), r)
        self.stack.push((r, None))
      }
    }
    If(bt, then_body, else_body) => {
      self.flush_stack()
      let (cond, _) = self.pop_slot()
      let (params, results) = self.block_sig(bt)
      let base = self.stack.length() - params.length()
      let lbl = self.next_label("i")
      let saved_stack = self.stack.copy()
      self.frames.push({
        label: lbl,
        is_loop: false,
        base_height: base,
        params,
        results,
      })
      self.line("\{lbl}~: {")
      self.line("if \{cond} != 0 {")
      self.emit_instrs(then_body)
      if !self.is_unreachable {
        self.flush_stack()
        let cur_h = self.stack.length()
        let arity = results.length()
        if arity > 0 && cur_h - arity != base {
          let src_base = cur_h - arity
          for i = 0; i < arity; i = i + 1 {
            let src = self.slot_name(src_base + i, results[i])
            self.line("let _end_\{i} = \{src}")
          }
          for i = 0; i < arity; i = i + 1 {
            let dst = self.slot_name(base + i, results[i])
            self.line("\{dst} = _end_\{i}")
          }
        }
      }
      if else_body.length() > 0 {
        self.line("} else {")
        self.stack.clear()
        for item in saved_stack {
          self.stack.push(item)
        }
        self.is_unreachable = false
        self.emit_instrs(else_body)
        if !self.is_unreachable {
          self.flush_stack()
          let cur_h = self.stack.length()
          let arity = results.length()
          if arity > 0 && cur_h - arity != base {
            let src_base = cur_h - arity
            for i = 0; i < arity; i = i + 1 {
              let src = self.slot_name(src_base + i, results[i])
              self.line("let _end_\{i} = \{src}")
            }
            for i = 0; i < arity; i = i + 1 {
              let dst = self.slot_name(base + i, results[i])
              self.line("\{dst} = _end_\{i}")
            }
          }
        }
      }
      self.line("}")
      self.line("}")
      let _ = self.frames.pop()
      self.is_unreachable = false
      while self.stack.length() > base {
        let _ = self.stack.pop()
      }
      for r in results {
        let _ = self.slot_name(self.stack.length(), r)
        self.stack.push((r, None))
      }
    }
    Br(depth) => {
      self.emit_branch(depth)
      self.is_unreachable = true
    }
    BrIf(depth) => {
      self.flush_stack()
      let (cond, _) = self.pop_slot()
      self.line("if \{cond} != 0 {")
      self.emit_branch(depth)
      self.line("}")
    }
    BrTable(targets, def) => {
      self.flush_stack()
      let (idx, _) = self.pop_slot()
      self.line("match \{idx} {")
      for i = 0; i < targets.length(); i = i + 1 {
        self.line("\{i} => {")
        self.emit_branch(targets[i])
        self.line("}")
      }
      self.line("_ => {")
      self.emit_branch(def)
      self.line("}")
      self.line("}")
      self.is_unreachable = true
    }
    Return => {
      self.emit_return_stmt()
      self.is_unreachable = true
    }
    Call(fidx) => {
      let fp = self.plan.funcs[fidx]
      let ft = self.plan.canonical_sigs[fp.sig_id]
      let np = ft.params.length()
      let args : Array[String] = Array::make(np, "")
      for i = np - 1; i >= 0; i = i - 1 {
        let (a, _) = self.pop_slot()
        args[i] = a
      }
      self.flush_stack()
      let call_expr = self.emit_call_expr(fidx, args)
      self.bind_call_results(ft.results, call_expr)
    }
    CallIndirect(tidx, tbl_idx) => {
      let (elem_idx, _) = self.pop_slot()
      let sid = self.plan.type_to_sig[tidx]
      let ft = self.plan.canonical_sigs[sid]
      let np = ft.params.length()
      let args : Array[String] = Array::make(np, "")
      for i = np - 1; i >= 0; i = i - 1 {
        let (a, _) = self.pop_slot()
        args[i] = a
      }
      self.flush_stack()
      self.line("let _ci_fidx = rt.table_get(\{tbl_idx}, \{elem_idx})")
      self.line(
        "if _ci_fidx < 0 || rt.func_sig[_ci_fidx] != \{sid} { abort(\"wasm trap: indirect call type mismatch\") }",
      )
      let sb = StringBuilder(capacity=64)
      sb.write_string("(rt.fn_sig_\{sid}[rt.func_slot[_ci_fidx]])(rt")
      for a in args {
        sb.write_string(", ")
        sb.write_string(a)
      }
      sb.write_char(')')
      self.bind_call_results(ft.results, sb.to_string())
    }
    RefNull(vt) => self.push_val(vt, "-1")
    RefIsNull => {
      let (v, _) = self.pop_slot()
      self.push_val(I32, "@rt.b2i(\{v} < 0)")
    }
    RefFunc(fidx) => self.push_val(FuncRef, fidx.to_string())
    Drop => {
      let (v, _) = self.pop_slot()
      self.line("ignore(\{v})")
    }
    Select(_) => {
      self.flush_stack()
      let (c, _) = self.pop_slot()
      let (v2, vt) = self.pop_slot()
      let (v1, _) = self.pop_slot()
      self.push_val(vt, "(if \{c} != 0 { \{v1} } else { \{v2} })")
    }
    LocalGet(idx) => {
      let vt = self.local_types[idx]
      self.push_val(vt, "l_\{idx}")
    }
    LocalSet(idx) => {
      let (v, _) = self.pop_slot()
      self.flush_stack()
      self.line("l_\{idx} = \{v}")
    }
    LocalTee(idx) => {
      let (v, vt) = self.pop_slot()
      self.flush_stack()
      self.line("l_\{idx} = \{v}")
      self.stack.push((vt, Some("l_\{idx}")))
    }
    GlobalGet(idx) => {
      let vt = self.plan.global_types[idx]
      self.push_val(vt, "rt.g_\{idx}")
    }
    GlobalSet(idx) => {
      let (v, _) = self.pop_slot()
      self.flush_stack()
      self.line("rt.g_\{idx} = \{v}")
    }
    TableGet(tidx) => {
      let (i, _) = self.pop_slot()
      self.push_val(FuncRef, "rt.table_get(\{tidx}, \{i})")
    }
    TableSet(tidx) => {
      let (v, _) = self.pop_slot()
      let (i, _) = self.pop_slot()
      self.flush_stack()
      self.line("rt.table_set(\{tidx}, \{i}, \{v})")
    }
    TableSize(tidx) => self.push_val(I32, "rt.table_size(\{tidx})")
    TableGrow(tidx) => {
      let (n, _) = self.pop_slot()
      let (init_v, _) = self.pop_slot()
      self.flush_stack()
      self.push_mat(I32, "rt.table_grow(\{tidx}, \{init_v}, \{n})")
    }
    TableFill(tidx) => {
      let (n, _) = self.pop_slot()
      let (v, _) = self.pop_slot()
      let (i, _) = self.pop_slot()
      self.flush_stack()
      self.line("rt.table_fill(\{tidx}, \{i}, \{v}, \{n})")
    }
    TableCopy(dst, src) => {
      let (n, _) = self.pop_slot()
      let (s, _) = self.pop_slot()
      let (d, _) = self.pop_slot()
      self.flush_stack()
      self.line("rt.table_copy(\{dst}, \{src}, \{d}, \{s}, \{n})")
    }
    TableInit(eidx, tidx) => {
      let (n, _) = self.pop_slot()
      let (s, _) = self.pop_slot()
      let (d, _) = self.pop_slot()
      self.flush_stack()
      self.line("rt.table_init(\{eidx}, \{tidx}, \{d}, \{s}, \{n})")
    }
    ElemDrop(eidx) => self.line("rt.elem_drop(\{eidx})")

    // Memory loads
    I32Load(ma) => {
      let (a, _) = self.pop_slot()
      self.push_val(I32, "rt.mem.load_i32(\{emit_mem_addr(a, ma.offset)})")
    }
    I64Load(ma) => {
      let (a, _) = self.pop_slot()
      self.push_val(I64, "rt.mem.load_i64(\{emit_mem_addr(a, ma.offset)})")
    }
    F32Load(ma) => {
      let (a, _) = self.pop_slot()
      self.push_val(F32, "rt.mem.load_f32(\{emit_mem_addr(a, ma.offset)})")
    }
    F64Load(ma) => {
      let (a, _) = self.pop_slot()
      self.push_val(F64, "rt.mem.load_f64(\{emit_mem_addr(a, ma.offset)})")
    }
    I32Load8S(ma) => {
      let (a, _) = self.pop_slot()
      self.push_val(I32, "rt.mem.load_i8_s(\{emit_mem_addr(a, ma.offset)})")
    }
    I32Load8U(ma) => {
      let (a, _) = self.pop_slot()
      self.push_val(I32, "rt.mem.load_i8_u(\{emit_mem_addr(a, ma.offset)})")
    }
    I32Load16S(ma) => {
      let (a, _) = self.pop_slot()
      self.push_val(I32, "rt.mem.load_i16_s(\{emit_mem_addr(a, ma.offset)})")
    }
    I32Load16U(ma) => {
      let (a, _) = self.pop_slot()
      self.push_val(I32, "rt.mem.load_i16_u(\{emit_mem_addr(a, ma.offset)})")
    }
    I64Load8S(ma) => {
      let (a, _) = self.pop_slot()
      self.push_val(I64, "rt.mem.load_i64_8_s(\{emit_mem_addr(a, ma.offset)})")
    }
    I64Load8U(ma) => {
      let (a, _) = self.pop_slot()
      self.push_val(I64, "rt.mem.load_i64_8_u(\{emit_mem_addr(a, ma.offset)})")
    }
    I64Load16S(ma) => {
      let (a, _) = self.pop_slot()
      self.push_val(I64, "rt.mem.load_i64_16_s(\{emit_mem_addr(a, ma.offset)})")
    }
    I64Load16U(ma) => {
      let (a, _) = self.pop_slot()
      self.push_val(I64, "rt.mem.load_i64_16_u(\{emit_mem_addr(a, ma.offset)})")
    }
    I64Load32S(ma) => {
      let (a, _) = self.pop_slot()
      self.push_val(I64, "rt.mem.load_i64_32_s(\{emit_mem_addr(a, ma.offset)})")
    }
    I64Load32U(ma) => {
      let (a, _) = self.pop_slot()
      self.push_val(I64, "rt.mem.load_i64_32_u(\{emit_mem_addr(a, ma.offset)})")
    }

    // Memory stores
    I32Store(ma) => {
      let (v, _) = self.pop_slot()
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.line("rt.mem.store_i32(\{emit_mem_addr(a, ma.offset)}, \{v})")
    }
    I64Store(ma) => {
      let (v, _) = self.pop_slot()
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.line("rt.mem.store_i64(\{emit_mem_addr(a, ma.offset)}, \{v})")
    }
    F32Store(ma) => {
      let (v, _) = self.pop_slot()
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.line("rt.mem.store_f32(\{emit_mem_addr(a, ma.offset)}, \{v})")
    }
    F64Store(ma) => {
      let (v, _) = self.pop_slot()
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.line("rt.mem.store_f64(\{emit_mem_addr(a, ma.offset)}, \{v})")
    }
    I32Store8(ma) => {
      let (v, _) = self.pop_slot()
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.line("rt.mem.store_8(\{emit_mem_addr(a, ma.offset)}, \{v})")
    }
    I32Store16(ma) => {
      let (v, _) = self.pop_slot()
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.line("rt.mem.store_16(\{emit_mem_addr(a, ma.offset)}, \{v})")
    }
    I64Store8(ma) => {
      let (v, _) = self.pop_slot()
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.line("rt.mem.store_8(\{emit_mem_addr(a, ma.offset)}, \{v}.to_int())")
    }
    I64Store16(ma) => {
      let (v, _) = self.pop_slot()
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.line(
        "rt.mem.store_16(\{emit_mem_addr(a, ma.offset)}, \{v}.to_int())",
      )
    }
    I64Store32(ma) => {
      let (v, _) = self.pop_slot()
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.line(
        "rt.mem.store_i32(\{emit_mem_addr(a, ma.offset)}, \{v}.to_int())",
      )
    }
    MemorySize(_) => self.push_val(I32, "rt.mem.size()")
    MemoryGrow(_) => {
      let (d, _) = self.pop_slot()
      self.flush_stack()
      self.push_mat(I32, "rt.mem.grow(\{d})")
    }
    MemoryCopy(_, _) => {
      let (n, _) = self.pop_slot()
      let (s, _) = self.pop_slot()
      let (d, _) = self.pop_slot()
      self.flush_stack()
      self.line("rt.mem.copy(\{d}, \{s}, \{n})")
    }
    MemoryFill(_) => {
      let (n, _) = self.pop_slot()
      let (v, _) = self.pop_slot()
      let (d, _) = self.pop_slot()
      self.flush_stack()
      self.line("rt.mem.fill(\{d}, \{v}, \{n})")
    }
    MemoryInit(didx, _) => {
      let (n, _) = self.pop_slot()
      let (s, _) = self.pop_slot()
      let (d, _) = self.pop_slot()
      self.flush_stack()
      self.line("rt.memory_init(\{didx}, \{d}, \{s}, \{n})")
    }
    DataDrop(didx) => self.line("rt.data_drop(\{didx})")

    // Threads / Atomics (0xFE)
    MemoryAtomicNotify(ma) => {
      let (cnt, _) = self.pop_slot()
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.push_mat(
        I32,
        "rt.mem.atomic_notify(\{emit_mem_addr(a, ma.offset)}, \{cnt})",
      )
    }
    MemoryAtomicWait32(ma) => {
      let (timeout, _) = self.pop_slot()
      let (expected, _) = self.pop_slot()
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.push_mat(
        I32,
        "rt.mem.atomic_wait32(\{emit_mem_addr(a, ma.offset)}, \{expected}, \{timeout})",
      )
    }
    MemoryAtomicWait64(ma) => {
      let (timeout, _) = self.pop_slot()
      let (expected, _) = self.pop_slot()
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.push_mat(
        I32,
        "rt.mem.atomic_wait64(\{emit_mem_addr(a, ma.offset)}, \{expected}, \{timeout})",
      )
    }
    AtomicFence => {
      self.flush_stack()
      self.line("rt.mem.atomic_fence()")
    }
    I32AtomicLoad(ma) => {
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.push_mat(
        I32,
        "rt.mem.atomic_load_i32(\{emit_mem_addr(a, ma.offset)})",
      )
    }
    I64AtomicLoad(ma) => {
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.push_mat(
        I64,
        "rt.mem.atomic_load_i64(\{emit_mem_addr(a, ma.offset)})",
      )
    }
    I32AtomicLoad8U(ma) => {
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.push_mat(
        I32,
        "rt.mem.atomic_load_i8_u(\{emit_mem_addr(a, ma.offset)})",
      )
    }
    I32AtomicLoad16U(ma) => {
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.push_mat(
        I32,
        "rt.mem.atomic_load_i16_u(\{emit_mem_addr(a, ma.offset)})",
      )
    }
    I64AtomicLoad8U(ma) => {
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.push_mat(
        I64,
        "rt.mem.atomic_load_i64_8_u(\{emit_mem_addr(a, ma.offset)})",
      )
    }
    I64AtomicLoad16U(ma) => {
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.push_mat(
        I64,
        "rt.mem.atomic_load_i64_16_u(\{emit_mem_addr(a, ma.offset)})",
      )
    }
    I64AtomicLoad32U(ma) => {
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.push_mat(
        I64,
        "rt.mem.atomic_load_i64_32_u(\{emit_mem_addr(a, ma.offset)})",
      )
    }
    I32AtomicStore(ma) => {
      let (v, _) = self.pop_slot()
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.line("rt.mem.atomic_store_i32(\{emit_mem_addr(a, ma.offset)}, \{v})")
    }
    I64AtomicStore(ma) => {
      let (v, _) = self.pop_slot()
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.line("rt.mem.atomic_store_i64(\{emit_mem_addr(a, ma.offset)}, \{v})")
    }
    I32AtomicStore8(ma) => {
      let (v, _) = self.pop_slot()
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.line("rt.mem.atomic_store_8(\{emit_mem_addr(a, ma.offset)}, \{v})")
    }
    I32AtomicStore16(ma) => {
      let (v, _) = self.pop_slot()
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.line("rt.mem.atomic_store_16(\{emit_mem_addr(a, ma.offset)}, \{v})")
    }
    I64AtomicStore8(ma) => {
      let (v, _) = self.pop_slot()
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.line(
        "rt.mem.atomic_store_8(\{emit_mem_addr(a, ma.offset)}, \{v}.to_int())",
      )
    }
    I64AtomicStore16(ma) => {
      let (v, _) = self.pop_slot()
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.line(
        "rt.mem.atomic_store_16(\{emit_mem_addr(a, ma.offset)}, \{v}.to_int())",
      )
    }
    I64AtomicStore32(ma) => {
      let (v, _) = self.pop_slot()
      let (a, _) = self.pop_slot()
      self.flush_stack()
      self.line(
        "rt.mem.atomic_store_i32(\{emit_mem_addr(a, ma.offset)}, \{v}.to_int())",
      )
    }
    I32AtomicRmwAdd(ma) =>
      self.emit_atomic_rmw(ma, I32, "atomic_rmw_add_i32", false)
    I64AtomicRmwAdd(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw_add_i64", false)
    I32AtomicRmw8AddU(ma) =>
      self.emit_atomic_rmw(ma, I32, "atomic_rmw8_add_u", false)
    I32AtomicRmw16AddU(ma) =>
      self.emit_atomic_rmw(ma, I32, "atomic_rmw16_add_u", false)
    I64AtomicRmw8AddU(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw8_add_u", true)
    I64AtomicRmw16AddU(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw16_add_u", true)
    I64AtomicRmw32AddU(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw32_add_u", false)
    I32AtomicRmwSub(ma) =>
      self.emit_atomic_rmw(ma, I32, "atomic_rmw_sub_i32", false)
    I64AtomicRmwSub(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw_sub_i64", false)
    I32AtomicRmw8SubU(ma) =>
      self.emit_atomic_rmw(ma, I32, "atomic_rmw8_sub_u", false)
    I32AtomicRmw16SubU(ma) =>
      self.emit_atomic_rmw(ma, I32, "atomic_rmw16_sub_u", false)
    I64AtomicRmw8SubU(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw8_sub_u", true)
    I64AtomicRmw16SubU(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw16_sub_u", true)
    I64AtomicRmw32SubU(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw32_sub_u", false)
    I32AtomicRmwAnd(ma) =>
      self.emit_atomic_rmw(ma, I32, "atomic_rmw_and_i32", false)
    I64AtomicRmwAnd(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw_and_i64", false)
    I32AtomicRmw8AndU(ma) =>
      self.emit_atomic_rmw(ma, I32, "atomic_rmw8_and_u", false)
    I32AtomicRmw16AndU(ma) =>
      self.emit_atomic_rmw(ma, I32, "atomic_rmw16_and_u", false)
    I64AtomicRmw8AndU(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw8_and_u", true)
    I64AtomicRmw16AndU(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw16_and_u", true)
    I64AtomicRmw32AndU(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw32_and_u", false)
    I32AtomicRmwOr(ma) =>
      self.emit_atomic_rmw(ma, I32, "atomic_rmw_or_i32", false)
    I64AtomicRmwOr(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw_or_i64", false)
    I32AtomicRmw8OrU(ma) =>
      self.emit_atomic_rmw(ma, I32, "atomic_rmw8_or_u", false)
    I32AtomicRmw16OrU(ma) =>
      self.emit_atomic_rmw(ma, I32, "atomic_rmw16_or_u", false)
    I64AtomicRmw8OrU(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw8_or_u", true)
    I64AtomicRmw16OrU(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw16_or_u", true)
    I64AtomicRmw32OrU(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw32_or_u", false)
    I32AtomicRmwXor(ma) =>
      self.emit_atomic_rmw(ma, I32, "atomic_rmw_xor_i32", false)
    I64AtomicRmwXor(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw_xor_i64", false)
    I32AtomicRmw8XorU(ma) =>
      self.emit_atomic_rmw(ma, I32, "atomic_rmw8_xor_u", false)
    I32AtomicRmw16XorU(ma) =>
      self.emit_atomic_rmw(ma, I32, "atomic_rmw16_xor_u", false)
    I64AtomicRmw8XorU(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw8_xor_u", true)
    I64AtomicRmw16XorU(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw16_xor_u", true)
    I64AtomicRmw32XorU(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw32_xor_u", false)
    I32AtomicRmwXchg(ma) =>
      self.emit_atomic_rmw(ma, I32, "atomic_rmw_xchg_i32", false)
    I64AtomicRmwXchg(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw_xchg_i64", false)
    I32AtomicRmw8XchgU(ma) =>
      self.emit_atomic_rmw(ma, I32, "atomic_rmw8_xchg_u", false)
    I32AtomicRmw16XchgU(ma) =>
      self.emit_atomic_rmw(ma, I32, "atomic_rmw16_xchg_u", false)
    I64AtomicRmw8XchgU(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw8_xchg_u", true)
    I64AtomicRmw16XchgU(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw16_xchg_u", true)
    I64AtomicRmw32XchgU(ma) =>
      self.emit_atomic_rmw(ma, I64, "atomic_rmw32_xchg_u", false)
    I32AtomicRmwCmpxchg(ma) =>
      self.emit_atomic_cmpxchg(ma, I32, "atomic_rmw_cmpxchg_i32", false)
    I64AtomicRmwCmpxchg(ma) =>
      self.emit_atomic_cmpxchg(ma, I64, "atomic_rmw_cmpxchg_i64", false)
    I32AtomicRmw8CmpxchgU(ma) =>
      self.emit_atomic_cmpxchg(ma, I32, "atomic_rmw8_cmpxchg_u", false)
    I32AtomicRmw16CmpxchgU(ma) =>
      self.emit_atomic_cmpxchg(ma, I32, "atomic_rmw16_cmpxchg_u", false)
    I64AtomicRmw8CmpxchgU(ma) =>
      self.emit_atomic_cmpxchg(ma, I64, "atomic_rmw8_cmpxchg_u", true)
    I64AtomicRmw16CmpxchgU(ma) =>
      self.emit_atomic_cmpxchg(ma, I64, "atomic_rmw16_cmpxchg_u", true)
    I64AtomicRmw32CmpxchgU(ma) =>
      self.emit_atomic_cmpxchg(ma, I64, "atomic_rmw32_cmpxchg_u", false)

    // Constants
    I32Const(v) => self.push_val(I32, "(\{v})")
    I64Const(v) => self.push_val(I64, "(\{v}L)")
    F32Const(v) =>
      self.push_val(
        F32,
        "Float::reinterpret_from_int(\{v.reinterpret_as_int()})",
      )
    F64Const(v) =>
      self.push_val(
        F64,
        "(\{v.reinterpret_as_int64()}L).reinterpret_as_double()",
      )

    // Comparisons
    I32Eqz => {
      let (a, _) = self.pop_slot()
      self.push_val(I32, "@rt.b2i(\{a} == 0)")
    }
    I32Eq => self.emit_bin(I32, fn(a, b) { "@rt.b2i(\{a} == \{b})" })
    I32Ne => self.emit_bin(I32, fn(a, b) { "@rt.b2i(\{a} != \{b})" })
    I32LtS => self.emit_bin(I32, fn(a, b) { "@rt.b2i(\{a} < \{b})" })
    I32LtU =>
      self.emit_bin(I32, fn(a, b) {
        "@rt.b2i(\{a}.reinterpret_as_uint() < \{b}.reinterpret_as_uint())"
      })
    I32GtS => self.emit_bin(I32, fn(a, b) { "@rt.b2i(\{a} > \{b})" })
    I32GtU =>
      self.emit_bin(I32, fn(a, b) {
        "@rt.b2i(\{a}.reinterpret_as_uint() > \{b}.reinterpret_as_uint())"
      })
    I32LeS => self.emit_bin(I32, fn(a, b) { "@rt.b2i(\{a} <= \{b})" })
    I32LeU =>
      self.emit_bin(I32, fn(a, b) {
        "@rt.b2i(\{a}.reinterpret_as_uint() <= \{b}.reinterpret_as_uint())"
      })
    I32GeS => self.emit_bin(I32, fn(a, b) { "@rt.b2i(\{a} >= \{b})" })
    I32GeU =>
      self.emit_bin(I32, fn(a, b) {
        "@rt.b2i(\{a}.reinterpret_as_uint() >= \{b}.reinterpret_as_uint())"
      })
    I64Eqz => {
      let (a, _) = self.pop_slot()
      self.push_val(I32, "@rt.b2i(\{a} == 0L)")
    }
    I64Eq => self.emit_bin(I32, fn(a, b) { "@rt.b2i(\{a} == \{b})" })
    I64Ne => self.emit_bin(I32, fn(a, b) { "@rt.b2i(\{a} != \{b})" })
    I64LtS => self.emit_bin(I32, fn(a, b) { "@rt.b2i(\{a} < \{b})" })
    I64LtU =>
      self.emit_bin(I32, fn(a, b) {
        "@rt.b2i(\{a}.reinterpret_as_uint64() < \{b}.reinterpret_as_uint64())"
      })
    I64GtS => self.emit_bin(I32, fn(a, b) { "@rt.b2i(\{a} > \{b})" })
    I64GtU =>
      self.emit_bin(I32, fn(a, b) {
        "@rt.b2i(\{a}.reinterpret_as_uint64() > \{b}.reinterpret_as_uint64())"
      })
    I64LeS => self.emit_bin(I32, fn(a, b) { "@rt.b2i(\{a} <= \{b})" })
    I64LeU =>
      self.emit_bin(I32, fn(a, b) {
        "@rt.b2i(\{a}.reinterpret_as_uint64() <= \{b}.reinterpret_as_uint64())"
      })
    I64GeS => self.emit_bin(I32, fn(a, b) { "@rt.b2i(\{a} >= \{b})" })
    I64GeU =>
      self.emit_bin(I32, fn(a, b) {
        "@rt.b2i(\{a}.reinterpret_as_uint64() >= \{b}.reinterpret_as_uint64())"
      })
    F32Eq | F64Eq => self.emit_bin(I32, fn(a, b) { "@rt.b2i(\{a} == \{b})" })
    F32Ne | F64Ne => self.emit_bin(I32, fn(a, b) { "@rt.b2i(\{a} != \{b})" })
    F32Lt | F64Lt => self.emit_bin(I32, fn(a, b) { "@rt.b2i(\{a} < \{b})" })
    F32Gt | F64Gt => self.emit_bin(I32, fn(a, b) { "@rt.b2i(\{a} > \{b})" })
    F32Le | F64Le => self.emit_bin(I32, fn(a, b) { "@rt.b2i(\{a} <= \{b})" })
    F32Ge | F64Ge => self.emit_bin(I32, fn(a, b) { "@rt.b2i(\{a} >= \{b})" })

    // i32 numeric
    I32Clz => self.emit_un(I32, fn(a) { "@rt.i32_clz(\{a})" })
    I32Ctz => self.emit_un(I32, fn(a) { "@rt.i32_ctz(\{a})" })
    I32Popcnt => self.emit_un(I32, fn(a) { "@rt.i32_popcnt(\{a})" })
    I32Add => self.emit_bin(I32, fn(a, b) { "(\{a} + \{b})" })
    I32Sub => self.emit_bin(I32, fn(a, b) { "(\{a} - \{b})" })
    I32Mul => self.emit_bin(I32, fn(a, b) { "(\{a} * \{b})" })
    I32DivS => self.emit_bin(I32, fn(a, b) { "@rt.i32_div_s(\{a}, \{b})" })
    I32DivU => self.emit_bin(I32, fn(a, b) { "@rt.i32_div_u(\{a}, \{b})" })
    I32RemS => self.emit_bin(I32, fn(a, b) { "@rt.i32_rem_s(\{a}, \{b})" })
    I32RemU => self.emit_bin(I32, fn(a, b) { "@rt.i32_rem_u(\{a}, \{b})" })
    I32And => self.emit_bin(I32, fn(a, b) { "(\{a} & \{b})" })
    I32Or => self.emit_bin(I32, fn(a, b) { "(\{a} | \{b})" })
    I32Xor => self.emit_bin(I32, fn(a, b) { "(\{a} ^ \{b})" })
    I32Shl => self.emit_bin(I32, fn(a, b) { "@rt.i32_shl(\{a}, \{b})" })
    I32ShrS => self.emit_bin(I32, fn(a, b) { "@rt.i32_shr_s(\{a}, \{b})" })
    I32ShrU => self.emit_bin(I32, fn(a, b) { "@rt.i32_shr_u(\{a}, \{b})" })
    I32Rotl => self.emit_bin(I32, fn(a, b) { "@rt.i32_rotl(\{a}, \{b})" })
    I32Rotr => self.emit_bin(I32, fn(a, b) { "@rt.i32_rotr(\{a}, \{b})" })

    // i64 numeric
    I64Clz => self.emit_un(I64, fn(a) { "@rt.i64_clz(\{a})" })
    I64Ctz => self.emit_un(I64, fn(a) { "@rt.i64_ctz(\{a})" })
    I64Popcnt => self.emit_un(I64, fn(a) { "@rt.i64_popcnt(\{a})" })
    I64Add => self.emit_bin(I64, fn(a, b) { "(\{a} + \{b})" })
    I64Sub => self.emit_bin(I64, fn(a, b) { "(\{a} - \{b})" })
    I64Mul => self.emit_bin(I64, fn(a, b) { "(\{a} * \{b})" })
    I64DivS => self.emit_bin(I64, fn(a, b) { "@rt.i64_div_s(\{a}, \{b})" })
    I64DivU => self.emit_bin(I64, fn(a, b) { "@rt.i64_div_u(\{a}, \{b})" })
    I64RemS => self.emit_bin(I64, fn(a, b) { "@rt.i64_rem_s(\{a}, \{b})" })
    I64RemU => self.emit_bin(I64, fn(a, b) { "@rt.i64_rem_u(\{a}, \{b})" })
    I64And => self.emit_bin(I64, fn(a, b) { "(\{a} & \{b})" })
    I64Or => self.emit_bin(I64, fn(a, b) { "(\{a} | \{b})" })
    I64Xor => self.emit_bin(I64, fn(a, b) { "(\{a} ^ \{b})" })
    I64Shl => self.emit_bin(I64, fn(a, b) { "@rt.i64_shl(\{a}, \{b})" })
    I64ShrS => self.emit_bin(I64, fn(a, b) { "@rt.i64_shr_s(\{a}, \{b})" })
    I64ShrU => self.emit_bin(I64, fn(a, b) { "@rt.i64_shr_u(\{a}, \{b})" })
    I64Rotl => self.emit_bin(I64, fn(a, b) { "@rt.i64_rotl(\{a}, \{b})" })
    I64Rotr => self.emit_bin(I64, fn(a, b) { "@rt.i64_rotr(\{a}, \{b})" })

    // f32 numeric
    F32Abs => self.emit_un(F32, fn(a) { "@rt.f32_abs(\{a})" })
    F32Neg => self.emit_un(F32, fn(a) { "@rt.f32_neg(\{a})" })
    F32Ceil =>
      self.emit_un(F32, fn(a) {
        "Float::from_double(@rt.f64_ceil(\{a}.to_double()))"
      })
    F32Floor =>
      self.emit_un(F32, fn(a) {
        "Float::from_double(@rt.f64_floor(\{a}.to_double()))"
      })
    F32Trunc =>
      self.emit_un(F32, fn(a) {
        "Float::from_double(@rt.f64_trunc(\{a}.to_double()))"
      })
    F32Nearest => self.emit_un(F32, fn(a) { "@rt.f32_nearest(\{a})" })
    F32Sqrt => self.emit_un(F32, fn(a) { "\{a}.sqrt()" })
    F32Add => self.emit_bin(F32, fn(a, b) { "(\{a} + \{b})" })
    F32Sub => self.emit_bin(F32, fn(a, b) { "(\{a} - \{b})" })
    F32Mul => self.emit_bin(F32, fn(a, b) { "(\{a} * \{b})" })
    F32Div => self.emit_bin(F32, fn(a, b) { "(\{a} / \{b})" })
    F32Min => self.emit_bin(F32, fn(a, b) { "@rt.f32_min(\{a}, \{b})" })
    F32Max => self.emit_bin(F32, fn(a, b) { "@rt.f32_max(\{a}, \{b})" })
    F32Copysign =>
      self.emit_bin(F32, fn(a, b) { "@rt.f32_copysign(\{a}, \{b})" })

    // f64 numeric
    F64Abs => self.emit_un(F64, fn(a) { "@rt.f64_abs(\{a})" })
    F64Neg => self.emit_un(F64, fn(a) { "@rt.f64_neg(\{a})" })
    F64Ceil => self.emit_un(F64, fn(a) { "@rt.f64_ceil(\{a})" })
    F64Floor => self.emit_un(F64, fn(a) { "@rt.f64_floor(\{a})" })
    F64Trunc => self.emit_un(F64, fn(a) { "@rt.f64_trunc(\{a})" })
    F64Nearest => self.emit_un(F64, fn(a) { "@rt.f64_nearest(\{a})" })
    F64Sqrt => self.emit_un(F64, fn(a) { "\{a}.sqrt()" })
    F64Add => self.emit_bin(F64, fn(a, b) { "(\{a} + \{b})" })
    F64Sub => self.emit_bin(F64, fn(a, b) { "(\{a} - \{b})" })
    F64Mul => self.emit_bin(F64, fn(a, b) { "(\{a} * \{b})" })
    F64Div => self.emit_bin(F64, fn(a, b) { "(\{a} / \{b})" })
    F64Min => self.emit_bin(F64, fn(a, b) { "@rt.f64_min(\{a}, \{b})" })
    F64Max => self.emit_bin(F64, fn(a, b) { "@rt.f64_max(\{a}, \{b})" })
    F64Copysign =>
      self.emit_bin(F64, fn(a, b) { "@rt.f64_copysign(\{a}, \{b})" })

    // Conversions
    I32WrapI64 => self.emit_un(I32, fn(a) { "\{a}.to_int()" })
    I32TruncF32S =>
      self.emit_un(I32, fn(a) { "@rt.i32_trunc_f64_s(\{a}.to_double())" })
    I32TruncF32U =>
      self.emit_un(I32, fn(a) { "@rt.i32_trunc_f64_u(\{a}.to_double())" })
    I32TruncF64S => self.emit_un(I32, fn(a) { "@rt.i32_trunc_f64_s(\{a})" })
    I32TruncF64U => self.emit_un(I32, fn(a) { "@rt.i32_trunc_f64_u(\{a})" })
    I64ExtendI32S => self.emit_un(I64, fn(a) { "\{a}.to_int64()" })
    I64ExtendI32U =>
      self.emit_un(I64, fn(a) {
        "\{a}.reinterpret_as_uint().to_uint64().reinterpret_as_int64()"
      })
    I64TruncF32S =>
      self.emit_un(I64, fn(a) { "@rt.i64_trunc_f64_s(\{a}.to_double())" })
    I64TruncF32U =>
      self.emit_un(I64, fn(a) { "@rt.i64_trunc_f64_u(\{a}.to_double())" })
    I64TruncF64S => self.emit_un(I64, fn(a) { "@rt.i64_trunc_f64_s(\{a})" })
    I64TruncF64U => self.emit_un(I64, fn(a) { "@rt.i64_trunc_f64_u(\{a})" })
    F32ConvertI32S => self.emit_un(F32, fn(a) { "Float::from_int(\{a})" })
    F32ConvertI32U => self.emit_un(F32, fn(a) { "@rt.f32_convert_i32_u(\{a})" })
    F32ConvertI64S => self.emit_un(F32, fn(a) { "@rt.f32_convert_i64_s(\{a})" })
    F32ConvertI64U => self.emit_un(F32, fn(a) { "@rt.f32_convert_i64_u(\{a})" })
    F32DemoteF64 => self.emit_un(F32, fn(a) { "Float::from_double(\{a})" })
    F64ConvertI32S => self.emit_un(F64, fn(a) { "\{a}.to_double()" })
    F64ConvertI32U => self.emit_un(F64, fn(a) { "@rt.f64_convert_i32_u(\{a})" })
    F64ConvertI64S => self.emit_un(F64, fn(a) { "\{a}.to_double()" })
    F64ConvertI64U => self.emit_un(F64, fn(a) { "@rt.f64_convert_i64_u(\{a})" })
    F64PromoteF32 => self.emit_un(F64, fn(a) { "\{a}.to_double()" })
    I32ReinterpretF32 =>
      self.emit_un(I32, fn(a) { "\{a}.reinterpret_as_int()" })
    I64ReinterpretF64 =>
      self.emit_un(I64, fn(a) { "\{a}.reinterpret_as_int64()" })
    F32ReinterpretI32 =>
      self.emit_un(F32, fn(a) { "Float::reinterpret_from_int(\{a})" })
    F64ReinterpretI64 =>
      self.emit_un(F64, fn(a) { "\{a}.reinterpret_as_double()" })

    // Sign-extension
    I32Extend8S => self.emit_un(I32, fn(a) { "@rt.i32_extend8_s(\{a})" })
    I32Extend16S => self.emit_un(I32, fn(a) { "@rt.i32_extend16_s(\{a})" })
    I64Extend8S => self.emit_un(I64, fn(a) { "@rt.i64_extend8_s(\{a})" })
    I64Extend16S => self.emit_un(I64, fn(a) { "@rt.i64_extend16_s(\{a})" })
    I64Extend32S => self.emit_un(I64, fn(a) { "@rt.i64_extend32_s(\{a})" })

    // Saturating trunc
    I32TruncSatF32S =>
      self.emit_un(I32, fn(a) { "@rt.i32_trunc_sat_f64_s(\{a}.to_double())" })
    I32TruncSatF32U =>
      self.emit_un(I32, fn(a) { "@rt.i32_trunc_sat_f64_u(\{a}.to_double())" })
    I32TruncSatF64S =>
      self.emit_un(I32, fn(a) { "@rt.i32_trunc_sat_f64_s(\{a})" })
    I32TruncSatF64U =>
      self.emit_un(I32, fn(a) { "@rt.i32_trunc_sat_f64_u(\{a})" })
    I64TruncSatF32S =>
      self.emit_un(I64, fn(a) { "@rt.i64_trunc_sat_f64_s(\{a}.to_double())" })
    I64TruncSatF32U =>
      self.emit_un(I64, fn(a) { "@rt.i64_trunc_sat_f64_u(\{a}.to_double())" })
    I64TruncSatF64S =>
      self.emit_un(I64, fn(a) { "@rt.i64_trunc_sat_f64_s(\{a})" })
    I64TruncSatF64U =>
      self.emit_un(I64, fn(a) { "@rt.i64_trunc_sat_f64_u(\{a})" })
  }
}

///|
fn FuncEmitter::emit_un(
  self : FuncEmitter,
  out_vt : ValType,
  f : (String) -> String,
) -> Unit raise TranspileError {
  let (a, _) = self.pop_slot()
  self.push_val(out_vt, f(a))
}

///|
fn FuncEmitter::emit_bin(
  self : FuncEmitter,
  out_vt : ValType,
  f : (String, String) -> String,
) -> Unit raise TranspileError {
  let (b, _) = self.pop_slot()
  let (a, _) = self.pop_slot()
  self.push_val(out_vt, f(a, b))
}

///|
fn emit_defined_function(
  m : WasmModule,
  plan : ModulePlan,
  def_idx : Int32,
) -> String raise TranspileError {
  let fidx = plan.num_imported_funcs + def_idx
  let fp = plan.funcs[fidx]
  let ft = plan.canonical_sigs[fp.sig_id]
  let body = m.codes[def_idx]

  let local_types : Array[ValType] = Array(
    capacity=ft.params.length() + body.locals.length(),
  )
  for p in ft.params {
    local_types.push(p)
  }
  for l in body.locals {
    local_types.push(l)
  }

  let fe : FuncEmitter = {
    m,
    plan,
    cur_chunk: fp.chunk_id,
    fn_results: ft.results,
    local_types,
    sb: StringBuilder(capacity=256),
    label_counter: 0,
    stack: [],
    frames: [],
    is_unreachable: false,
    max_i32: 0,
    max_i64: 0,
    max_f32: 0,
    max_f64: 0,
  }

  fe.emit_instrs(body.body)
  if !fe.is_unreachable {
    fe.emit_return_stmt()
  }

  let out = StringBuilder(capacity=512)
  match m.func_names.get(fidx) {
    Some(orig_name) => out.write_string("// wasm func #\{fidx}: \{orig_name}\n")
    None => ()
  }
  out.write_string("///|\n")
  out.write_string("pub fn \{fp.mbt_name}(rt : @rt.Runtime")
  for i = 0; i < ft.params.length(); i = i + 1 {
    out.write_string(", p_\{i} : \{valtype_to_mbt(ft.params[i])}")
  }
  out.write_string(") -> \{results_to_mbt(ft.results)} {\n")

  // Mutable parameter copies
  for i = 0; i < ft.params.length(); i = i + 1 {
    out.write_string(
      "  let mut l_\{i} : \{valtype_to_mbt(ft.params[i])} = p_\{i}\n",
    )
  }
  // Zero-initialized locals
  let p_len = ft.params.length()
  for i = 0; i < body.locals.length(); i = i + 1 {
    let vt = body.locals[i]
    let idx = p_len + i
    out.write_string(
      "  let mut l_\{idx} : \{valtype_to_mbt(vt)} = \{valtype_zero(vt)}\n",
    )
  }
  // Virtual stack slots
  for i = 0; i < fe.max_i32; i = i + 1 {
    out.write_string("  let mut s_i32_\{i} : Int = 0\n")
  }
  for i = 0; i < fe.max_i64; i = i + 1 {
    out.write_string("  let mut s_i64_\{i} : Int64 = 0L\n")
  }
  for i = 0; i < fe.max_f32; i = i + 1 {
    out.write_string("  let mut s_f32_\{i} : Float = 0.0F\n")
  }
  for i = 0; i < fe.max_f64; i = i + 1 {
    out.write_string("  let mut s_f64_\{i} : Double = 0.0\n")
  }

  out.write_string(fe.sb.to_string())
  if fe.is_unreachable && ft.results.length() > 0 {
    out.write_string("  abort(\"unreachable\")\n")
  }
  out.write_string("}\n\n")
  out.to_string()
}
