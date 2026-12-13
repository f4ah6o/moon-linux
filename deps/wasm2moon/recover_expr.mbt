///|
/// Single-basic-block typed expression metadata carried alongside virtual stack
/// slots for safe, local expression recovery (R01-R05).
///
/// Invariant: every `String` operand stored inside `RecoverExpr` is already
/// evaluated or is a pure local/literal expression that does not depend on any
/// mutable state mutated after it was pushed. Whenever a stack flush,
/// side-effecting instruction, or control-flow boundary occurs, `RecoverExpr`
/// metadata on affected slots is cleared.
priv enum RecoverExpr {
  I64Clz(String)
  I64Ctz(String)
  I64Popcnt(String)
  I64ExtendI32S(String)
  I64ExtendI32U(String)
  I32WrapI64(String, ValFact)
}

///|
/// Checks whether `fact` proves that an `i64` value has all upper 32 bits clear
/// (`0 <= v <= 0xffffffffL`), which makes `i32.wrap_i64 -> i64.extend_i32_u`
/// an exact identity (R05).
fn i64_fact_upper32_zero(fact : ValFact) -> Bool {
  match fact {
    FI64(f) =>
      f.umax <= 0xffffffffUL ||
      (f.known_zero & 0xffffffff00000000UL) == 0xffffffff00000000UL
    _ => false
  }
}

///|
/// Returns true if `expr` references local `l_<idx>` as an identifier token.
fn recover_expr_refs_local(expr : RecoverExpr, idx : Int32) -> Bool {
  let target = "l_\{idx}"
  match expr {
    I64Clz(s)
    | I64Ctz(s)
    | I64Popcnt(s)
    | I64ExtendI32S(s)
    | I64ExtendI32U(s)
    | I32WrapI64(s, _) => s == target || s.contains(target)
  }
}

///|
/// Checks whether a `BlockType` / branch body of an `If` instruction is a
/// pure, straight-line single-value expression that can be emitted directly
/// as a MoonBit value-returning `if` expression.
///
/// Any control flow (`br`, `return`, `unreachable`, nested blocks/loops/ifs),
/// calls, mutations (`local.set/tee`, `global.set`), memory/table operations,
/// or potentially trapping operations (integer division/rem, trunc) are
/// conservatively rejected.
fn is_straightline_pure_if_branch(body : Array[Instr]) -> Bool {
  if body.length() == 0 || body.length() > 16 {
    return false
  }
  for instr in body {
    match instr {
      Nop
      | LocalGet(_)
      | GlobalGet(_)
      | I32Const(_)
      | I64Const(_)
      | F32Const(_)
      | F64Const(_)
      | I32Eqz
      | I32Eq
      | I32Ne
      | I32LtS
      | I32LtU
      | I32GtS
      | I32GtU
      | I32LeS
      | I32LeU
      | I32GeS
      | I32GeU
      | I64Eqz
      | I64Eq
      | I64Ne
      | I64LtS
      | I64LtU
      | I64GtS
      | I64GtU
      | I64LeS
      | I64LeU
      | I64GeS
      | I64GeU
      | I32Clz
      | I32Ctz
      | I32Popcnt
      | I32Add
      | I32Sub
      | I32Mul
      | I32And
      | I32Or
      | I32Xor
      | I32Shl
      | I32ShrS
      | I32ShrU
      | I32Rotl
      | I32Rotr
      | I64Clz
      | I64Ctz
      | I64Popcnt
      | I64Add
      | I64Sub
      | I64Mul
      | I64And
      | I64Or
      | I64Xor
      | I64Shl
      | I64ShrS
      | I64ShrU
      | I64Rotl
      | I64Rotr
      | I32WrapI64
      | I64ExtendI32S
      | I64ExtendI32U
      | I32Extend8S
      | I32Extend16S
      | I64Extend8S
      | I64Extend16S
      | I64Extend32S => ()
      _ => return false
    }
  }
  true
}
