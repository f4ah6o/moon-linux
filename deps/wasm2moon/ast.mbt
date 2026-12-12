///|
#derive(Eq, Debug, Hash)
pub(all) enum ValType {
  I32
  I64
  F32
  F64
  V128
  FuncRef
  ExternRef
}

///|
#derive(Eq, Debug)
pub(all) struct FuncType {
  params : Array[ValType]
  results : Array[ValType]
}

///|
#derive(Eq, Debug)
pub(all) enum BlockType {
  Empty
  Val(ValType)
  TypeIdx(Int32)
}

///|
#derive(Eq, Debug)
pub(all) struct Limits {
  min : Int32
  max : Int32?
  is_memory64 : Bool
  shared : Bool
}

///|
#derive(Eq, Debug)
pub(all) enum ImportDesc {
  Func(Int32) // type index
  Table(ValType, Limits)
  Memory(Limits)
  Global(ValType, Bool) // valtype, mutable
}

///|
#derive(Eq, Debug)
pub(all) struct Import {
  module_name : String
  name : String
  desc : ImportDesc
}

///|
#derive(Eq, Debug)
pub(all) enum ExportKind {
  Func
  Table
  Memory
  Global
}

///|
#derive(Eq, Debug)
pub(all) struct Export {
  name : String
  kind : ExportKind
  index : Int32
}

///|
#derive(Debug)
pub(all) struct GlobalDef {
  val_type : ValType
  is_mut : Bool
  init : Array[Instr]
}

///|
#derive(Debug)
pub(all) struct TableDef {
  elem_type : ValType
  limits : Limits
}

///|
#derive(Debug)
pub(all) enum ElemMode {
  Passive
  Active(Int32, Array[Instr]) // table_idx, offset_expr
  Declarative
}

///|
#derive(Debug)
pub(all) struct ElemSeg {
  mode : ElemMode
  elem_type : ValType
  func_indices : Array[Int32] // -1 for ref.null
}

///|
#derive(Debug)
pub(all) enum DataMode {
  Passive
  Active(Int32, Array[Instr]) // mem_idx, offset_expr
}

///|
#derive(Debug)
pub(all) struct DataSeg {
  mode : DataMode
  data : Bytes
}

///|
#derive(Eq, Debug)
pub(all) struct MemArg {
  align : Int32
  offset : Int32
}

///|
#derive(Debug)
pub(all) enum Instr {
  // Control
  Unreachable
  Nop
  Block(BlockType, Array[Instr])
  Loop(BlockType, Array[Instr])
  If(BlockType, Array[Instr], Array[Instr])
  Br(Int32)
  BrIf(Int32)
  BrTable(Array[Int32], Int32)
  Return
  Call(Int32)
  CallIndirect(Int32, Int32) // type_idx, table_idx

  // Reference
  RefNull(ValType)
  RefIsNull
  RefFunc(Int32)

  // Parametric
  Drop
  Select(Array[ValType]?)

  // Variable
  LocalGet(Int32)
  LocalSet(Int32)
  LocalTee(Int32)
  GlobalGet(Int32)
  GlobalSet(Int32)

  // Table
  TableGet(Int32)
  TableSet(Int32)
  TableInit(Int32, Int32) // elem_idx, table_idx
  ElemDrop(Int32)
  TableCopy(Int32, Int32) // dst, src
  TableGrow(Int32)
  TableSize(Int32)
  TableFill(Int32)

  // Memory
  I32Load(MemArg)
  I64Load(MemArg)
  F32Load(MemArg)
  F64Load(MemArg)
  I32Load8S(MemArg)
  I32Load8U(MemArg)
  I32Load16S(MemArg)
  I32Load16U(MemArg)
  I64Load8S(MemArg)
  I64Load8U(MemArg)
  I64Load16S(MemArg)
  I64Load16U(MemArg)
  I64Load32S(MemArg)
  I64Load32U(MemArg)
  I32Store(MemArg)
  I64Store(MemArg)
  F32Store(MemArg)
  F64Store(MemArg)
  I32Store8(MemArg)
  I32Store16(MemArg)
  I64Store8(MemArg)
  I64Store16(MemArg)
  I64Store32(MemArg)
  MemorySize(Int32)
  MemoryGrow(Int32)
  MemoryInit(Int32, Int32) // data_idx, mem_idx
  DataDrop(Int32)
  MemoryCopy(Int32, Int32) // dst, src
  MemoryFill(Int32)

  // Constants
  I32Const(Int32)
  I64Const(Int64)
  F32Const(Float)
  F64Const(Double)

  // i32 comparisons
  I32Eqz
  I32Eq
  I32Ne
  I32LtS
  I32LtU
  I32GtS
  I32GtU
  I32LeS
  I32LeU
  I32GeS
  I32GeU

  // i64 comparisons
  I64Eqz
  I64Eq
  I64Ne
  I64LtS
  I64LtU
  I64GtS
  I64GtU
  I64LeS
  I64LeU
  I64GeS
  I64GeU

  // f32 comparisons
  F32Eq
  F32Ne
  F32Lt
  F32Gt
  F32Le
  F32Ge

  // f64 comparisons
  F64Eq
  F64Ne
  F64Lt
  F64Gt
  F64Le
  F64Ge

  // i32 numeric
  I32Clz
  I32Ctz
  I32Popcnt
  I32Add
  I32Sub
  I32Mul
  I32DivS
  I32DivU
  I32RemS
  I32RemU
  I32And
  I32Or
  I32Xor
  I32Shl
  I32ShrS
  I32ShrU
  I32Rotl
  I32Rotr

  // i64 numeric
  I64Clz
  I64Ctz
  I64Popcnt
  I64Add
  I64Sub
  I64Mul
  I64DivS
  I64DivU
  I64RemS
  I64RemU
  I64And
  I64Or
  I64Xor
  I64Shl
  I64ShrS
  I64ShrU
  I64Rotl
  I64Rotr

  // f32 numeric
  F32Abs
  F32Neg
  F32Ceil
  F32Floor
  F32Trunc
  F32Nearest
  F32Sqrt
  F32Add
  F32Sub
  F32Mul
  F32Div
  F32Min
  F32Max
  F32Copysign

  // f64 numeric
  F64Abs
  F64Neg
  F64Ceil
  F64Floor
  F64Trunc
  F64Nearest
  F64Sqrt
  F64Add
  F64Sub
  F64Mul
  F64Div
  F64Min
  F64Max
  F64Copysign

  // Conversions
  I32WrapI64
  I32TruncF32S
  I32TruncF32U
  I32TruncF64S
  I32TruncF64U
  I64ExtendI32S
  I64ExtendI32U
  I64TruncF32S
  I64TruncF32U
  I64TruncF64S
  I64TruncF64U
  F32ConvertI32S
  F32ConvertI32U
  F32ConvertI64S
  F32ConvertI64U
  F32DemoteF64
  F64ConvertI32S
  F64ConvertI32U
  F64ConvertI64S
  F64ConvertI64U
  F64PromoteF32
  I32ReinterpretF32
  I64ReinterpretF64
  F32ReinterpretI32
  F64ReinterpretI64

  // Sign-extension (0xC0..0xC4)
  I32Extend8S
  I32Extend16S
  I64Extend8S
  I64Extend16S
  I64Extend32S

  // Saturating float-to-int (0xFC 0..7)
  I32TruncSatF32S
  I32TruncSatF32U
  I32TruncSatF64S
  I32TruncSatF64U
  I64TruncSatF32S
  I64TruncSatF32U
  I64TruncSatF64S
  I64TruncSatF64U

  // Threads / Atomics (0xFE)
  MemoryAtomicNotify(MemArg)
  MemoryAtomicWait32(MemArg)
  MemoryAtomicWait64(MemArg)
  AtomicFence
  I32AtomicLoad(MemArg)
  I64AtomicLoad(MemArg)
  I32AtomicLoad8U(MemArg)
  I32AtomicLoad16U(MemArg)
  I64AtomicLoad8U(MemArg)
  I64AtomicLoad16U(MemArg)
  I64AtomicLoad32U(MemArg)
  I32AtomicStore(MemArg)
  I64AtomicStore(MemArg)
  I32AtomicStore8(MemArg)
  I32AtomicStore16(MemArg)
  I64AtomicStore8(MemArg)
  I64AtomicStore16(MemArg)
  I64AtomicStore32(MemArg)
  I32AtomicRmwAdd(MemArg)
  I64AtomicRmwAdd(MemArg)
  I32AtomicRmw8AddU(MemArg)
  I32AtomicRmw16AddU(MemArg)
  I64AtomicRmw8AddU(MemArg)
  I64AtomicRmw16AddU(MemArg)
  I64AtomicRmw32AddU(MemArg)
  I32AtomicRmwSub(MemArg)
  I64AtomicRmwSub(MemArg)
  I32AtomicRmw8SubU(MemArg)
  I32AtomicRmw16SubU(MemArg)
  I64AtomicRmw8SubU(MemArg)
  I64AtomicRmw16SubU(MemArg)
  I64AtomicRmw32SubU(MemArg)
  I32AtomicRmwAnd(MemArg)
  I64AtomicRmwAnd(MemArg)
  I32AtomicRmw8AndU(MemArg)
  I32AtomicRmw16AndU(MemArg)
  I64AtomicRmw8AndU(MemArg)
  I64AtomicRmw16AndU(MemArg)
  I64AtomicRmw32AndU(MemArg)
  I32AtomicRmwOr(MemArg)
  I64AtomicRmwOr(MemArg)
  I32AtomicRmw8OrU(MemArg)
  I32AtomicRmw16OrU(MemArg)
  I64AtomicRmw8OrU(MemArg)
  I64AtomicRmw16OrU(MemArg)
  I64AtomicRmw32OrU(MemArg)
  I32AtomicRmwXor(MemArg)
  I64AtomicRmwXor(MemArg)
  I32AtomicRmw8XorU(MemArg)
  I32AtomicRmw16XorU(MemArg)
  I64AtomicRmw8XorU(MemArg)
  I64AtomicRmw16XorU(MemArg)
  I64AtomicRmw32XorU(MemArg)
  I32AtomicRmwXchg(MemArg)
  I64AtomicRmwXchg(MemArg)
  I32AtomicRmw8XchgU(MemArg)
  I32AtomicRmw16XchgU(MemArg)
  I64AtomicRmw8XchgU(MemArg)
  I64AtomicRmw16XchgU(MemArg)
  I64AtomicRmw32XchgU(MemArg)
  I32AtomicRmwCmpxchg(MemArg)
  I64AtomicRmwCmpxchg(MemArg)
  I32AtomicRmw8CmpxchgU(MemArg)
  I32AtomicRmw16CmpxchgU(MemArg)
  I64AtomicRmw8CmpxchgU(MemArg)
  I64AtomicRmw16CmpxchgU(MemArg)
  I64AtomicRmw32CmpxchgU(MemArg)
}

///|
#derive(Debug)
pub(all) struct FuncBody {
  locals : Array[ValType] // non-parameter locals, flattened
  body : Array[Instr]
}

///|
pub(all) struct CustomSection {
  name : String
  data : Bytes
}

///|
pub(all) struct WasmModule {
  types : Array[FuncType]
  imports : Array[Import]
  func_type_indices : Array[Int32] // for defined functions only
  tables : Array[TableDef]
  memories : Array[Limits]
  globals : Array[GlobalDef]
  exports : Array[Export]
  start : Int32?
  elems : Array[ElemSeg]
  codes : Array[FuncBody]
  datas : Array[DataSeg]
  customs : Array[CustomSection]
  func_names : Map[Int32, String]
}

///|
#derive(Debug)
pub(all) suberror DecodeError {
  DecodeError(String)
}

///|
#derive(Debug)
pub(all) suberror TranspileError {
  TranspileError(String)
}
