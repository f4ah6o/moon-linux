///|
priv struct Reader {
  data : Bytes
  mut pos : Int32
  len : Int32
}

///|
fn Reader::new(data : Bytes) -> Reader {
  { data, pos: 0, len: data.length(), }
}

///|
fn Reader::read_byte(self : Reader) -> Int32 raise DecodeError {
  if self.pos >= self.len {
    raise DecodeError("unexpected EOF at \{self.pos}")
  }
  let b = self.data[self.pos].to_int()
  self.pos += 1
  b
}

///|
fn Reader::read_bytes(self : Reader, n : Int32) -> Bytes raise DecodeError {
  if n < 0 || self.pos + n > self.len {
    raise DecodeError("unexpected EOF reading \{n} bytes at \{self.pos}")
  }
  let out = FixedArray::make(n, b'\x00')
  for i = 0; i < n; i = i + 1 {
    out[i] = self.data[self.pos + i]
  }
  self.pos += n
  Bytes::from_array(out)
}

///|
fn Reader::read_u32(self : Reader) -> Int32 raise DecodeError {
  let mut result = 0
  let mut shift = 0
  while true {
    let b = self.read_byte()
    result = result | ((b & 0x7F) << shift)
    if (b & 0x80) == 0 {
      return result
    }
    shift += 7
    if shift > 35 {
      raise DecodeError("u32 LEB128 overflow at \{self.pos}")
    }
  }
  result
}

///|
fn Reader::read_i32(self : Reader) -> Int32 raise DecodeError {
  let mut result = 0
  let mut shift = 0
  while true {
    let b = self.read_byte()
    result = result | ((b & 0x7F) << shift)
    shift += 7
    if (b & 0x80) == 0 {
      if shift < 32 && (b & 0x40) != 0 {
        result = result | (-1 << shift)
      }
      return result
    }
    if shift > 35 {
      raise DecodeError("i32 LEB128 overflow at \{self.pos}")
    }
  }
  result
}

///|
fn Reader::read_i64(self : Reader) -> Int64 raise DecodeError {
  let mut result : Int64 = 0L
  let mut shift = 0
  while true {
    let b = self.read_byte()
    result = result | ((b & 0x7F).to_int64() << shift)
    shift += 7
    if (b & 0x80) == 0 {
      if shift < 64 && (b & 0x40) != 0 {
        result = result | (-1L << shift)
      }
      return result
    }
    if shift > 70 {
      raise DecodeError("i64 LEB128 overflow at \{self.pos}")
    }
  }
  result
}

///|
fn Reader::read_f32(self : Reader) -> Float raise DecodeError {
  let b0 = self.read_byte()
  let b1 = self.read_byte()
  let b2 = self.read_byte()
  let b3 = self.read_byte()
  let bits = b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
  Float::reinterpret_from_int(bits)
}

///|
fn Reader::read_f64(self : Reader) -> Double raise DecodeError {
  let b0 = self.read_byte().to_int64()
  let b1 = self.read_byte().to_int64()
  let b2 = self.read_byte().to_int64()
  let b3 = self.read_byte().to_int64()
  let b4 = self.read_byte().to_int64()
  let b5 = self.read_byte().to_int64()
  let b6 = self.read_byte().to_int64()
  let b7 = self.read_byte().to_int64()
  let bits = b0 |
    (b1 << 8) |
    (b2 << 16) |
    (b3 << 24) |
    (b4 << 32) |
    (b5 << 40) |
    (b6 << 48) |
    (b7 << 56)
  bits.reinterpret_as_double()
}

///|
fn Reader::read_string(self : Reader) -> String raise DecodeError {
  let n = self.read_u32()
  let buf = StringBuilder(capacity=n)
  let end = self.pos + n
  if end > self.len {
    raise DecodeError("unexpected EOF reading string of len \{n}")
  }
  while self.pos < end {
    let b0 = self.data[self.pos].to_int()
    self.pos += 1
    if b0 < 0x80 {
      buf.write_char(b0.unsafe_to_char())
    } else if (b0 & 0xE0) == 0xC0 && self.pos < end {
      let b1 = self.data[self.pos].to_int()
      self.pos += 1
      let cp = ((b0 & 0x1F) << 6) | (b1 & 0x3F)
      buf.write_char(cp.unsafe_to_char())
    } else if (b0 & 0xF0) == 0xE0 && self.pos + 1 < end {
      let b1 = self.data[self.pos].to_int()
      let b2 = self.data[self.pos + 1].to_int()
      self.pos += 2
      let cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F)
      buf.write_char(cp.unsafe_to_char())
    } else if (b0 & 0xF8) == 0xF0 && self.pos + 2 < end {
      let b1 = self.data[self.pos].to_int()
      let b2 = self.data[self.pos + 1].to_int()
      let b3 = self.data[self.pos + 2].to_int()
      self.pos += 3
      let cp = ((b0 & 0x07) << 18) |
        ((b1 & 0x3F) << 12) |
        ((b2 & 0x3F) << 6) |
        (b3 & 0x3F)
      buf.write_char(cp.unsafe_to_char())
    } else {
      buf.write_char('?')
    }
  }
  buf.to_string()
}

///|
fn decode_valtype(b : Int32) -> ValType raise DecodeError {
  match b {
    0x7F => I32
    0x7E => I64
    0x7D => F32
    0x7C => F64
    0x7B => V128
    0x70 => FuncRef
    0x6F => ExternRef
    _ => raise DecodeError("unknown valtype: \{b}")
  }
}

///|
fn Reader::read_valtype(self : Reader) -> ValType raise DecodeError {
  decode_valtype(self.read_byte())
}

///|
fn Reader::read_blocktype(self : Reader) -> BlockType raise DecodeError {
  let saved = self.pos
  let b = self.read_byte()
  if b == 0x40 {
    return Empty
  }
  if b == 0x7F ||
    b == 0x7E ||
    b == 0x7D ||
    b == 0x7C ||
    b == 0x7B ||
    b == 0x70 ||
    b == 0x6F {
    return Val(decode_valtype(b))
  }
  self.pos = saved
  let idx = self.read_i32()
  if idx < 0 {
    raise DecodeError("invalid negative blocktype \{idx} at \{saved}")
  }
  TypeIdx(idx)
}

///|
fn Reader::read_limits(self : Reader) -> Limits raise DecodeError {
  let flags = self.read_byte()
  let has_max = (flags & 1) != 0
  let shared = (flags & 2) != 0
  let is_memory64 = (flags & 4) != 0
  let min = self.read_u32()
  let max = if has_max { Some(self.read_u32()) } else { None }
  { min, max, is_memory64, shared, }
}

///|
fn Reader::read_memarg(self : Reader) -> MemArg raise DecodeError {
  let align = self.read_u32()
  let offset = self.read_u32()
  { align, offset, }
}

///|
fn Reader::read_expr(self : Reader) -> Array[Instr] raise DecodeError {
  let (instrs, ended_with_else) = self.read_instrs(false)
  if ended_with_else {
    raise DecodeError("unexpected else in expr at \{self.pos}")
  }
  instrs
}

///|
fn Reader::read_instrs(
  self : Reader,
  allow_else : Bool,
) -> (Array[Instr], Bool) raise DecodeError {
  let out : Array[Instr] = []
  while true {
    let op = self.read_byte()
    if op == 0x0B {
      return (out, false)
    }
    if op == 0x05 {
      if allow_else {
        return (out, true)
      }
      raise DecodeError("unexpected else opcode at \{self.pos}")
    }
    let instr : Instr = match op {
      0x00 => Unreachable
      0x01 => Nop
      0x02 => {
        let bt = self.read_blocktype()
        let (body, _) = self.read_instrs(false)
        Block(bt, body)
      }
      0x03 => {
        let bt = self.read_blocktype()
        let (body, _) = self.read_instrs(false)
        Loop(bt, body)
      }
      0x04 => {
        let bt = self.read_blocktype()
        let (then_body, has_else) = self.read_instrs(true)
        let else_body = if has_else {
          let (eb, _) = self.read_instrs(false)
          eb
        } else {
          []
        }
        If(bt, then_body, else_body)
      }
      0x0C => Br(self.read_u32())
      0x0D => BrIf(self.read_u32())
      0x0E => {
        let cnt = self.read_u32()
        let targets : Array[Int32] = Array(capacity=cnt)
        for _i = 0; _i < cnt; _i = _i + 1 {
          targets.push(self.read_u32())
        }
        let def = self.read_u32()
        BrTable(targets, def)
      }
      0x0F => Return
      0x10 => Call(self.read_u32())
      0x11 => {
        let tidx = self.read_u32()
        let tbl = self.read_u32()
        CallIndirect(tidx, tbl)
      }
      0x1A => Drop
      0x1B => Select(None)
      0x1C => {
        let cnt = self.read_u32()
        let ts : Array[ValType] = Array(capacity=cnt)
        for _i = 0; _i < cnt; _i = _i + 1 {
          ts.push(self.read_valtype())
        }
        Select(Some(ts))
      }
      0x20 => LocalGet(self.read_u32())
      0x21 => LocalSet(self.read_u32())
      0x22 => LocalTee(self.read_u32())
      0x23 => GlobalGet(self.read_u32())
      0x24 => GlobalSet(self.read_u32())
      0x25 => TableGet(self.read_u32())
      0x26 => TableSet(self.read_u32())
      0x28 => I32Load(self.read_memarg())
      0x29 => I64Load(self.read_memarg())
      0x2A => F32Load(self.read_memarg())
      0x2B => F64Load(self.read_memarg())
      0x2C => I32Load8S(self.read_memarg())
      0x2D => I32Load8U(self.read_memarg())
      0x2E => I32Load16S(self.read_memarg())
      0x2F => I32Load16U(self.read_memarg())
      0x30 => I64Load8S(self.read_memarg())
      0x31 => I64Load8U(self.read_memarg())
      0x32 => I64Load16S(self.read_memarg())
      0x33 => I64Load16U(self.read_memarg())
      0x34 => I64Load32S(self.read_memarg())
      0x35 => I64Load32U(self.read_memarg())
      0x36 => I32Store(self.read_memarg())
      0x37 => I64Store(self.read_memarg())
      0x38 => F32Store(self.read_memarg())
      0x39 => F64Store(self.read_memarg())
      0x3A => I32Store8(self.read_memarg())
      0x3B => I32Store16(self.read_memarg())
      0x3C => I64Store8(self.read_memarg())
      0x3D => I64Store16(self.read_memarg())
      0x3E => I64Store32(self.read_memarg())
      0x3F => MemorySize(self.read_u32())
      0x40 => MemoryGrow(self.read_u32())
      0x41 => I32Const(self.read_i32())
      0x42 => I64Const(self.read_i64())
      0x43 => F32Const(self.read_f32())
      0x44 => F64Const(self.read_f64())
      0x45 => I32Eqz
      0x46 => I32Eq
      0x47 => I32Ne
      0x48 => I32LtS
      0x49 => I32LtU
      0x4A => I32GtS
      0x4B => I32GtU
      0x4C => I32LeS
      0x4D => I32LeU
      0x4E => I32GeS
      0x4F => I32GeU
      0x50 => I64Eqz
      0x51 => I64Eq
      0x52 => I64Ne
      0x53 => I64LtS
      0x54 => I64LtU
      0x55 => I64GtS
      0x56 => I64GtU
      0x57 => I64LeS
      0x58 => I64LeU
      0x59 => I64GeS
      0x5A => I64GeU
      0x5B => F32Eq
      0x5C => F32Ne
      0x5D => F32Lt
      0x5E => F32Gt
      0x5F => F32Le
      0x60 => F32Ge
      0x61 => F64Eq
      0x62 => F64Ne
      0x63 => F64Lt
      0x64 => F64Gt
      0x65 => F64Le
      0x66 => F64Ge
      0x67 => I32Clz
      0x68 => I32Ctz
      0x69 => I32Popcnt
      0x6A => I32Add
      0x6B => I32Sub
      0x6C => I32Mul
      0x6D => I32DivS
      0x6E => I32DivU
      0x6F => I32RemS
      0x70 => I32RemU
      0x71 => I32And
      0x72 => I32Or
      0x73 => I32Xor
      0x74 => I32Shl
      0x75 => I32ShrS
      0x76 => I32ShrU
      0x77 => I32Rotl
      0x78 => I32Rotr
      0x79 => I64Clz
      0x7A => I64Ctz
      0x7B => I64Popcnt
      0x7C => I64Add
      0x7D => I64Sub
      0x7E => I64Mul
      0x7F => I64DivS
      0x80 => I64DivU
      0x81 => I64RemS
      0x82 => I64RemU
      0x83 => I64And
      0x84 => I64Or
      0x85 => I64Xor
      0x86 => I64Shl
      0x87 => I64ShrS
      0x88 => I64ShrU
      0x89 => I64Rotl
      0x8A => I64Rotr
      0x8B => F32Abs
      0x8C => F32Neg
      0x8D => F32Ceil
      0x8E => F32Floor
      0x8F => F32Trunc
      0x90 => F32Nearest
      0x91 => F32Sqrt
      0x92 => F32Add
      0x93 => F32Sub
      0x94 => F32Mul
      0x95 => F32Div
      0x96 => F32Min
      0x97 => F32Max
      0x98 => F32Copysign
      0x99 => F64Abs
      0x9A => F64Neg
      0x9B => F64Ceil
      0x9C => F64Floor
      0x9D => F64Trunc
      0x9E => F64Nearest
      0x9F => F64Sqrt
      0xA0 => F64Add
      0xA1 => F64Sub
      0xA2 => F64Mul
      0xA3 => F64Div
      0xA4 => F64Min
      0xA5 => F64Max
      0xA6 => F64Copysign
      0xA7 => I32WrapI64
      0xA8 => I32TruncF32S
      0xA9 => I32TruncF32U
      0xAA => I32TruncF64S
      0xAB => I32TruncF64U
      0xAC => I64ExtendI32S
      0xAD => I64ExtendI32U
      0xAE => I64TruncF32S
      0xAF => I64TruncF32U
      0xB0 => I64TruncF64S
      0xB1 => I64TruncF64U
      0xB2 => F32ConvertI32S
      0xB3 => F32ConvertI32U
      0xB4 => F32ConvertI64S
      0xB5 => F32ConvertI64U
      0xB6 => F32DemoteF64
      0xB7 => F64ConvertI32S
      0xB8 => F64ConvertI32U
      0xB9 => F64ConvertI64S
      0xBA => F64ConvertI64U
      0xBB => F64PromoteF32
      0xBC => I32ReinterpretF32
      0xBD => I64ReinterpretF64
      0xBE => F32ReinterpretI32
      0xBF => F64ReinterpretI64
      0xC0 => I32Extend8S
      0xC1 => I32Extend16S
      0xC2 => I64Extend8S
      0xC3 => I64Extend16S
      0xC4 => I64Extend32S
      0xD0 => RefNull(self.read_valtype())
      0xD1 => RefIsNull
      0xD2 => RefFunc(self.read_u32())
      0xFC => {
        let sub = self.read_u32()
        match sub {
          0 => I32TruncSatF32S
          1 => I32TruncSatF32U
          2 => I32TruncSatF64S
          3 => I32TruncSatF64U
          4 => I64TruncSatF32S
          5 => I64TruncSatF32U
          6 => I64TruncSatF64S
          7 => I64TruncSatF64U
          8 => {
            let didx = self.read_u32()
            let midx = self.read_u32()
            MemoryInit(didx, midx)
          }
          9 => DataDrop(self.read_u32())
          10 => {
            let dst = self.read_u32()
            let src = self.read_u32()
            MemoryCopy(dst, src)
          }
          11 => MemoryFill(self.read_u32())
          12 => {
            let eidx = self.read_u32()
            let tidx = self.read_u32()
            TableInit(eidx, tidx)
          }
          13 => ElemDrop(self.read_u32())
          14 => {
            let dst = self.read_u32()
            let src = self.read_u32()
            TableCopy(dst, src)
          }
          15 => TableGrow(self.read_u32())
          16 => TableSize(self.read_u32())
          17 => TableFill(self.read_u32())
          _ =>
            raise DecodeError(
              "unsupported 0xFC sub-opcode \{sub} at \{self.pos}",
            )
        }
      }
      0xFE => {
        let sub = self.read_u32()
        match sub {
          0x00 => MemoryAtomicNotify(self.read_memarg())
          0x01 => MemoryAtomicWait32(self.read_memarg())
          0x02 => MemoryAtomicWait64(self.read_memarg())
          0x03 => {
            let flags = self.read_byte()
            if flags != 0 {
              raise DecodeError(
                "atomic.fence expects 0x00 immediate, got \{flags} at \{self.pos}",
              )
            }
            AtomicFence
          }
          0x10 => I32AtomicLoad(self.read_memarg())
          0x11 => I64AtomicLoad(self.read_memarg())
          0x12 => I32AtomicLoad8U(self.read_memarg())
          0x13 => I32AtomicLoad16U(self.read_memarg())
          0x14 => I64AtomicLoad8U(self.read_memarg())
          0x15 => I64AtomicLoad16U(self.read_memarg())
          0x16 => I64AtomicLoad32U(self.read_memarg())
          0x17 => I32AtomicStore(self.read_memarg())
          0x18 => I64AtomicStore(self.read_memarg())
          0x19 => I32AtomicStore8(self.read_memarg())
          0x1A => I32AtomicStore16(self.read_memarg())
          0x1B => I64AtomicStore8(self.read_memarg())
          0x1C => I64AtomicStore16(self.read_memarg())
          0x1D => I64AtomicStore32(self.read_memarg())
          0x1E => I32AtomicRmwAdd(self.read_memarg())
          0x1F => I64AtomicRmwAdd(self.read_memarg())
          0x20 => I32AtomicRmw8AddU(self.read_memarg())
          0x21 => I32AtomicRmw16AddU(self.read_memarg())
          0x22 => I64AtomicRmw8AddU(self.read_memarg())
          0x23 => I64AtomicRmw16AddU(self.read_memarg())
          0x24 => I64AtomicRmw32AddU(self.read_memarg())
          0x25 => I32AtomicRmwSub(self.read_memarg())
          0x26 => I64AtomicRmwSub(self.read_memarg())
          0x27 => I32AtomicRmw8SubU(self.read_memarg())
          0x28 => I32AtomicRmw16SubU(self.read_memarg())
          0x29 => I64AtomicRmw8SubU(self.read_memarg())
          0x2A => I64AtomicRmw16SubU(self.read_memarg())
          0x2B => I64AtomicRmw32SubU(self.read_memarg())
          0x2C => I32AtomicRmwAnd(self.read_memarg())
          0x2D => I64AtomicRmwAnd(self.read_memarg())
          0x2E => I32AtomicRmw8AndU(self.read_memarg())
          0x2F => I32AtomicRmw16AndU(self.read_memarg())
          0x30 => I64AtomicRmw8AndU(self.read_memarg())
          0x31 => I64AtomicRmw16AndU(self.read_memarg())
          0x32 => I64AtomicRmw32AndU(self.read_memarg())
          0x33 => I32AtomicRmwOr(self.read_memarg())
          0x34 => I64AtomicRmwOr(self.read_memarg())
          0x35 => I32AtomicRmw8OrU(self.read_memarg())
          0x36 => I32AtomicRmw16OrU(self.read_memarg())
          0x37 => I64AtomicRmw8OrU(self.read_memarg())
          0x38 => I64AtomicRmw16OrU(self.read_memarg())
          0x39 => I64AtomicRmw32OrU(self.read_memarg())
          0x3A => I32AtomicRmwXor(self.read_memarg())
          0x3B => I64AtomicRmwXor(self.read_memarg())
          0x3C => I32AtomicRmw8XorU(self.read_memarg())
          0x3D => I32AtomicRmw16XorU(self.read_memarg())
          0x3E => I64AtomicRmw8XorU(self.read_memarg())
          0x3F => I64AtomicRmw16XorU(self.read_memarg())
          0x40 => I64AtomicRmw32XorU(self.read_memarg())
          0x41 => I32AtomicRmwXchg(self.read_memarg())
          0x42 => I64AtomicRmwXchg(self.read_memarg())
          0x43 => I32AtomicRmw8XchgU(self.read_memarg())
          0x44 => I32AtomicRmw16XchgU(self.read_memarg())
          0x45 => I64AtomicRmw8XchgU(self.read_memarg())
          0x46 => I64AtomicRmw16XchgU(self.read_memarg())
          0x47 => I64AtomicRmw32XchgU(self.read_memarg())
          0x48 => I32AtomicRmwCmpxchg(self.read_memarg())
          0x49 => I64AtomicRmwCmpxchg(self.read_memarg())
          0x4A => I32AtomicRmw8CmpxchgU(self.read_memarg())
          0x4B => I32AtomicRmw16CmpxchgU(self.read_memarg())
          0x4C => I64AtomicRmw8CmpxchgU(self.read_memarg())
          0x4D => I64AtomicRmw16CmpxchgU(self.read_memarg())
          0x4E => I64AtomicRmw32CmpxchgU(self.read_memarg())
          _ =>
            raise DecodeError(
              "unsupported 0xFE sub-opcode \{sub} at \{self.pos}",
            )
        }
      }
      _ => raise DecodeError("unsupported opcode 0x\{op} at \{self.pos}")
    }
    out.push(instr)
  }
  (out, false)
}

///|
fn parse_name_section(data : Bytes, func_names : Map[Int32, String]) -> Unit {
  let r = Reader::new(data)
  while r.pos < r.len {
    try {
      let sub_id = r.read_byte()
      let sub_len = r.read_u32()
      let sub_end = r.pos + sub_len
      if sub_id == 1 {
        let cnt = r.read_u32()
        for _i = 0; _i < cnt; _i = _i + 1 {
          let idx = r.read_u32()
          let nm = r.read_string()
          func_names[idx] = nm
        }
      }
      r.pos = sub_end
    } catch {
      _ => break
    }
  }
}

///|
pub fn decode(bytes : Bytes) -> WasmModule raise DecodeError {
  if bytes.length() < 8 ||
    bytes[0] != b'\x00' ||
    bytes[1] != b'\x61' ||
    bytes[2] != b'\x73' ||
    bytes[3] != b'\x6D' ||
    bytes[4] != b'\x01' ||
    bytes[5] != b'\x00' ||
    bytes[6] != b'\x00' ||
    bytes[7] != b'\x00' {
    raise DecodeError("invalid WebAssembly magic/version header")
  }
  let r = Reader::new(bytes)
  r.pos = 8
  let types : Array[FuncType] = []
  let imports : Array[Import] = []
  let func_type_indices : Array[Int32] = []
  let tables : Array[TableDef] = []
  let memories : Array[Limits] = []
  let globals : Array[GlobalDef] = []
  let exports : Array[Export] = []
  let mut start : Int32? = None
  let elems : Array[ElemSeg] = []
  let codes : Array[FuncBody] = []
  let datas : Array[DataSeg] = []
  let customs : Array[CustomSection] = []
  let func_names : Map[Int32, String] = Map([])

  while r.pos < r.len {
    let sec_id = r.read_byte()
    let sec_len = r.read_u32()
    let sec_end = r.pos + sec_len
    match sec_id {
      0 => {
        let cname = r.read_string()
        let payload = r.read_bytes(sec_end - r.pos)
        if cname == "name" {
          parse_name_section(payload, func_names)
        } else {
          customs.push({ name: cname, data: payload, })
        }
      }
      1 => {
        let cnt = r.read_u32()
        for _i = 0; _i < cnt; _i = _i + 1 {
          let form = r.read_byte()
          if form != 0x60 {
            raise DecodeError("expected functype 0x60, got \{form}")
          }
          let np = r.read_u32()
          let params : Array[ValType] = Array(capacity=np)
          for _j = 0; _j < np; _j = _j + 1 {
            params.push(r.read_valtype())
          }
          let nr = r.read_u32()
          let results : Array[ValType] = Array(capacity=nr)
          for _j = 0; _j < nr; _j = _j + 1 {
            results.push(r.read_valtype())
          }
          types.push({ params, results, })
        }
      }
      2 => {
        let cnt = r.read_u32()
        for _i = 0; _i < cnt; _i = _i + 1 {
          let module_name = r.read_string()
          let name = r.read_string()
          let kind = r.read_byte()
          let desc : ImportDesc = match kind {
            0 => Func(r.read_u32())
            1 => {
              let et = r.read_valtype()
              let lim = r.read_limits()
              Table(et, lim)
            }
            2 => Memory(r.read_limits())
            3 => {
              let vt = r.read_valtype()
              let is_mut = r.read_byte() != 0
              Global(vt, is_mut)
            }
            _ => raise DecodeError("unknown import kind \{kind}")
          }
          imports.push({ module_name, name, desc, })
        }
      }
      3 => {
        let cnt = r.read_u32()
        for _i = 0; _i < cnt; _i = _i + 1 {
          func_type_indices.push(r.read_u32())
        }
      }
      4 => {
        let cnt = r.read_u32()
        for _i = 0; _i < cnt; _i = _i + 1 {
          let elem_type = r.read_valtype()
          let limits = r.read_limits()
          tables.push({ elem_type, limits, })
        }
      }
      5 => {
        let cnt = r.read_u32()
        for _i = 0; _i < cnt; _i = _i + 1 {
          memories.push(r.read_limits())
        }
      }
      6 => {
        let cnt = r.read_u32()
        for _i = 0; _i < cnt; _i = _i + 1 {
          let val_type = r.read_valtype()
          let is_mut = r.read_byte() != 0
          let init = r.read_expr()
          globals.push({ val_type, is_mut, init, })
        }
      }
      7 => {
        let cnt = r.read_u32()
        for _i = 0; _i < cnt; _i = _i + 1 {
          let name = r.read_string()
          let k = r.read_byte()
          let kind : ExportKind = match k {
            0 => Func
            1 => Table
            2 => Memory
            3 => Global
            _ => raise DecodeError("unknown export kind \{k}")
          }
          let index = r.read_u32()
          exports.push({ name, kind, index, })
        }
      }
      8 => start = Some(r.read_u32())
      9 => {
        let cnt = r.read_u32()
        for _i = 0; _i < cnt; _i = _i + 1 {
          let flags = r.read_u32()
          let (mode, elem_type, func_indices) : (
            ElemMode,
            ValType,
            Array[Int32],
          ) = match flags {
            0 => {
              let offset = r.read_expr()
              let n = r.read_u32()
              let idxs : Array[Int32] = Array(capacity=n)
              for _j = 0; _j < n; _j = _j + 1 {
                idxs.push(r.read_u32())
              }
              (Active(0, offset), FuncRef, idxs)
            }
            1 => {
              let _ek = r.read_byte()
              let n = r.read_u32()
              let idxs : Array[Int32] = Array(capacity=n)
              for _j = 0; _j < n; _j = _j + 1 {
                idxs.push(r.read_u32())
              }
              (Passive, FuncRef, idxs)
            }
            2 => {
              let tidx = r.read_u32()
              let offset = r.read_expr()
              let _ek = r.read_byte()
              let n = r.read_u32()
              let idxs : Array[Int32] = Array(capacity=n)
              for _j = 0; _j < n; _j = _j + 1 {
                idxs.push(r.read_u32())
              }
              (Active(tidx, offset), FuncRef, idxs)
            }
            3 => {
              let _ek = r.read_byte()
              let n = r.read_u32()
              let idxs : Array[Int32] = Array(capacity=n)
              for _j = 0; _j < n; _j = _j + 1 {
                idxs.push(r.read_u32())
              }
              (Declarative, FuncRef, idxs)
            }
            4 | 5 | 6 | 7 => {
              let mode : ElemMode = if flags == 4 {
                Active(0, r.read_expr())
              } else if flags == 5 {
                Passive
              } else if flags == 6 {
                let tidx = r.read_u32()
                Active(tidx, r.read_expr())
              } else {
                Declarative
              }
              let et = if flags == 4 { FuncRef } else { r.read_valtype() }
              let n = r.read_u32()
              let idxs : Array[Int32] = Array(capacity=n)
              for _j = 0; _j < n; _j = _j + 1 {
                let expr = r.read_expr()
                let fidx = match expr {
                  [RefFunc(f)] => f
                  _ => -1
                }
                idxs.push(fidx)
              }
              (mode, et, idxs)
            }
            _ => raise DecodeError("unknown elem segment flags \{flags}")
          }
          elems.push({ mode, elem_type, func_indices, })
        }
      }
      10 => {
        let cnt = r.read_u32()
        for _i = 0; _i < cnt; _i = _i + 1 {
          let body_size = r.read_u32()
          let body_end = r.pos + body_size
          let local_decl_cnt = r.read_u32()
          let locals : Array[ValType] = []
          for _j = 0; _j < local_decl_cnt; _j = _j + 1 {
            let n = r.read_u32()
            let vt = r.read_valtype()
            for _k = 0; _k < n; _k = _k + 1 {
              locals.push(vt)
            }
          }
          let body = r.read_expr()
          if r.pos != body_end {
            raise DecodeError(
              "function body size mismatch: pos=\{r.pos}, end=\{body_end}",
            )
          }
          codes.push({ locals, body, })
        }
      }
      11 => {
        let cnt = r.read_u32()
        for _i = 0; _i < cnt; _i = _i + 1 {
          let flags = r.read_u32()
          let mode : DataMode = match flags {
            0 => Active(0, r.read_expr())
            1 => Passive
            2 => {
              let midx = r.read_u32()
              Active(midx, r.read_expr())
            }
            _ => raise DecodeError("unknown data segment flags \{flags}")
          }
          let dlen = r.read_u32()
          let seg = r.read_bytes(dlen)
          datas.push({ mode, data: seg, })
        }
      }
      12 => {
        let _dc = r.read_u32()
      }
      _ => raise DecodeError("unsupported section id \{sec_id}")
    }
    r.pos = sec_end
  }

  {
    types,
    imports,
    func_type_indices,
    tables,
    memories,
    globals,
    exports,
    start,
    elems,
    codes,
    datas,
    customs,
    func_names,
  }
}
