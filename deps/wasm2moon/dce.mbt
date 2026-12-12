///|
fn collect_instr_refs(instrs : Array[Instr], out : Array[Int32]) -> Unit {
  for instr in instrs {
    match instr {
      Call(fidx) | RefFunc(fidx) => out.push(fidx)
      Block(_, body) | Loop(_, body) => collect_instr_refs(body, out)
      If(_, then_b, else_b) => {
        collect_instr_refs(then_b, out)
        collect_instr_refs(else_b, out)
      }
      _ => ()
    }
  }
}

///|
/// Computes the set of reachable Wasm function indices starting from exports,
/// start function, element segments (indirect call tables), and global inits.
/// Functions in `skip_body_fidxs` are kept reachable if referenced, but their
/// bodies are not traversed (used when overridden bodies are dropped).
fn compute_reachable_funcs(
  m : WasmModule,
  num_imported_funcs : Int32,
  skip_body_fidxs : Map[Int32, Bool],
) -> FixedArray[Bool] {
  let total = num_imported_funcs + m.codes.length()
  let visited = FixedArray::make(total, false)
  let queue : Array[Int32] = []

  fn mark(fidx : Int32) -> Unit {
    if fidx >= 0 && fidx < total && !visited[fidx] {
      visited[fidx] = true
      queue.push(fidx)
    }
  }

  for exp in m.exports {
    match exp.kind {
      Func => mark(exp.index)
      _ => ()
    }
  }
  match m.start {
    Some(fidx) => mark(fidx)
    None => ()
  }
  for seg in m.elems {
    for fidx in seg.func_indices {
      if fidx >= 0 {
        mark(fidx)
      }
    }
  }
  let init_refs : Array[Int32] = []
  for g in m.globals {
    collect_instr_refs(g.init, init_refs)
  }
  for fidx in init_refs {
    mark(fidx)
  }

  let mut head = 0
  let refs : Array[Int32] = []
  while head < queue.length() {
    let fidx = queue[head]
    head += 1
    if fidx >= num_imported_funcs && !skip_body_fidxs.contains(fidx) {
      let def_idx = fidx - num_imported_funcs
      refs.clear()
      collect_instr_refs(m.codes[def_idx].body, refs)
      for target in refs {
        mark(target)
      }
    }
  }
  visited
}
