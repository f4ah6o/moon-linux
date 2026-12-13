///|
priv struct OptStats {
  mut mem_addr_elided : Int32
  mut mem_bce_elided : Int32
  mut mem_dom_bce_elided : Int32
  mut div_trap_elided : Int32
  mut atomic_align_elided : Int32
  mut b2i_elided : Int32
  mut stack_flushes_elided : Int32
  mut recover_r01_applied : Int32
  mut recover_r02_applied : Int32
  mut recover_r03_applied : Int32
  mut recover_r04_applied : Int32
  mut recover_r05_applied : Int32
  mut recover_if_expr_applied : Int32
  mut recover_candidates : Int32
  mut recover_rejected : Int32
  mut direct_intra_chunk_calls : Int32
  mut indirect_cross_chunk_calls : Int32
}

///|
fn OptStats::new() -> OptStats {
  {
    mem_addr_elided: 0,
    mem_bce_elided: 0,
    mem_dom_bce_elided: 0,
    div_trap_elided: 0,
    atomic_align_elided: 0,
    b2i_elided: 0,
    stack_flushes_elided: 0,
    recover_r01_applied: 0,
    recover_r02_applied: 0,
    recover_r03_applied: 0,
    recover_r04_applied: 0,
    recover_r05_applied: 0,
    recover_if_expr_applied: 0,
    recover_candidates: 0,
    recover_rejected: 0,
    direct_intra_chunk_calls: 0,
    indirect_cross_chunk_calls: 0,
  }
}

///|
priv enum CmpOp {
  LtU
  LeU
  GtU
  GeU
  LtS
  LeS
  GtS
  GeS
  Eq
  Ne
}

///|
fn CmpOp::negate(self : CmpOp) -> CmpOp {
  match self {
    LtU => GeU
    LeU => GtU
    GtU => LeU
    GeU => LtU
    LtS => GeS
    LeS => GtS
    GtS => LeS
    GeS => LtS
    Eq => Ne
    Ne => Eq
  }
}

///|
fn CmpOp::swap(self : CmpOp) -> CmpOp {
  match self {
    LtU => GtU
    LeU => GeU
    GtU => LtU
    GeU => LeU
    LtS => GtS
    LeS => GeS
    GtS => LtS
    GeS => LeS
    Eq => Eq
    Ne => Ne
  }
}

///|
priv enum Pred {
  LocalCmpI32(Int32, CmpOp, Int32)
  LocalCmpI64(Int32, CmpOp, Int64)
  LocalTruthyI32(Int32)
  Not(Pred)
}

///|
priv struct I32Fact {
  umin : UInt64
  umax : UInt64
  smin : Int64
  smax : Int64
  non_zero : Bool
  known_zero : UInt32
  checked_end : UInt64
}

///|
priv struct I64Fact {
  umin : UInt64
  umax : UInt64
  smin : Int64
  smax : Int64
  non_zero : Bool
  known_zero : UInt64
}

///|
priv enum ValFact {
  Top
  FI32(I32Fact)
  FI64(I64Fact)
}

///|
fn u64_min(a : UInt64, b : UInt64) -> UInt64 {
  if a < b {
    a
  } else {
    b
  }
}

///|
fn u64_max(a : UInt64, b : UInt64) -> UInt64 {
  if a > b {
    a
  } else {
    b
  }
}

///|
fn i64_min(a : Int64, b : Int64) -> Int64 {
  if a < b {
    a
  } else {
    b
  }
}

///|
fn i64_max(a : Int64, b : Int64) -> Int64 {
  if a > b {
    a
  } else {
    b
  }
}

///|
fn trailing_ones_u32(v : UInt32) -> Int32 {
  let mut x = v
  let mut n = 0
  while n < 32 && (x & 1U) != 0U {
    n += 1
    x = x >> 1
  }
  n
}

///|
fn low_bits_mask_u32(n : Int32) -> UInt32 {
  if n <= 0 {
    0U
  } else if n >= 32 {
    0xFFFFFFFFU
  } else {
    (1U << n) - 1U
  }
}

///|
fn high_zero_mask_u32(umax : UInt64) -> UInt32 {
  if umax == 0UL {
    return 0xFFFFFFFFU
  }
  if umax >= 0x80000000UL {
    return 0U
  }
  let mut v = umax.to_uint()
  v = v | (v >> 1)
  v = v | (v >> 2)
  v = v | (v >> 4)
  v = v | (v >> 8)
  v = v | (v >> 16)
  v ^ 0xFFFFFFFFU
}

///|
fn I32Fact::top() -> I32Fact {
  {
    umin: 0UL,
    umax: 0xFFFFFFFFUL,
    smin: -2147483648L,
    smax: 2147483647L,
    non_zero: false,
    known_zero: 0U,
    checked_end: 0UL,
  }
}

///|
fn I32Fact::normalize(self : I32Fact) -> I32Fact {
  let mut umin = self.umin
  let mut umax = if self.umax > 0xFFFFFFFFUL { 0xFFFFFFFFUL } else { self.umax }
  if umin > umax {
    umin = 0UL
    umax = 0xFFFFFFFFUL
  }
  let mut smin = if self.smin < -2147483648L { -2147483648L } else { self.smin }
  let mut smax = if self.smax > 2147483647L { 2147483647L } else { self.smax }
  if smin > smax {
    smin = -2147483648L
    smax = 2147483647L
  }
  if umax <= 0x7FFFFFFFUL {
    let us_min = umin.reinterpret_as_int64()
    let us_max = umax.reinterpret_as_int64()
    smin = i64_max(smin, us_min)
    smax = i64_min(smax, us_max)
  } else if umin >= 0x80000000UL {
    let us_min = umin.reinterpret_as_int64() - 0x100000000L
    let us_max = umax.reinterpret_as_int64() - 0x100000000L
    smin = i64_max(smin, us_min)
    smax = i64_min(smax, us_max)
  }
  if smin >= 0L {
    umin = u64_max(umin, smin.reinterpret_as_uint64())
    umax = u64_min(umax, smax.reinterpret_as_uint64())
  } else if smax < 0L {
    umin = u64_max(umin, (smin + 0x100000000L).reinterpret_as_uint64())
    umax = u64_min(umax, (smax + 0x100000000L).reinterpret_as_uint64())
  }
  if umin > umax || smin > smax {
    return I32Fact::top()
  }
  let known_zero = self.known_zero | high_zero_mask_u32(umax)
  let nz = self.non_zero || umin > 0UL || smin > 0L || smax < 0L
  {
    umin,
    umax,
    smin,
    smax,
    non_zero: nz,
    known_zero,
    checked_end: self.checked_end,
  }
}

///|
fn I32Fact::from_const(v : Int32) -> I32Fact {
  let u = v.reinterpret_as_uint().to_uint64()
  let s = v.to_int64()
  {
    umin: u,
    umax: u,
    smin: s,
    smax: s,
    non_zero: v != 0,
    known_zero: v.reinterpret_as_uint() ^ 0xFFFFFFFFU,
    checked_end: 0UL,
  }
}

///|
fn I32Fact::from_u_range(lo : UInt64, hi : UInt64) -> I32Fact {
  let f : I32Fact = {
    umin: lo,
    umax: hi,
    smin: -2147483648L,
    smax: 2147483647L,
    non_zero: lo > 0UL,
    known_zero: high_zero_mask_u32(hi),
    checked_end: 0UL,
  }
  f.normalize()
}

///|
fn I32Fact::from_s_range(lo : Int64, hi : Int64) -> I32Fact {
  let f : I32Fact = {
    umin: 0UL,
    umax: 0xFFFFFFFFUL,
    smin: lo,
    smax: hi,
    non_zero: lo > 0L || hi < 0L,
    known_zero: 0U,
    checked_end: 0UL,
  }
  f.normalize()
}

///|
fn I32Fact::as_const(self : I32Fact) -> Int32? {
  if self.umin == self.umax {
    Some(self.umin.to_uint().reinterpret_as_int())
  } else {
    None
  }
}

///|
fn I32Fact::is_aligned(self : I32Fact, mask : UInt32) -> Bool {
  (self.known_zero & mask) == mask
}

///|
fn I32Fact::join(self : I32Fact, other : I32Fact) -> I32Fact {
  {
    umin: u64_min(self.umin, other.umin),
    umax: u64_max(self.umax, other.umax),
    smin: i64_min(self.smin, other.smin),
    smax: i64_max(self.smax, other.smax),
    non_zero: self.non_zero && other.non_zero,
    known_zero: self.known_zero & other.known_zero,
    checked_end: u64_min(self.checked_end, other.checked_end),
  }
}

///|
fn I32Fact::add(a : I32Fact, b : I32Fact) -> I32Fact {
  match (a.as_const(), b.as_const()) {
    (Some(x), Some(y)) => return I32Fact::from_const(x + y)
    _ => ()
  }
  let (umin, umax) = if a.umax + b.umax <= 0xFFFFFFFFUL {
    (a.umin + b.umin, a.umax + b.umax)
  } else {
    (0UL, 0xFFFFFFFFUL)
  }
  let (smin, smax) = if a.smin + b.smin >= -2147483648L &&
    a.smax + b.smax <= 2147483647L {
    (a.smin + b.smin, a.smax + b.smax)
  } else {
    (-2147483648L, 2147483647L)
  }
  let tz_a = trailing_ones_u32(a.known_zero)
  let tz_b = trailing_ones_u32(b.known_zero)
  let tz = if tz_a < tz_b { tz_a } else { tz_b }
  let mut checked_end = 0UL
  match b.as_const() {
    Some(c) => {
      let cu = c.reinterpret_as_uint().to_uint64()
      if cu < a.checked_end {
        checked_end = a.checked_end - cu
      }
    }
    None =>
      match a.as_const() {
        Some(c) => {
          let cu = c.reinterpret_as_uint().to_uint64()
          if cu < b.checked_end {
            checked_end = b.checked_end - cu
          }
        }
        None => ()
      }
  }
  let f : I32Fact = {
    umin,
    umax,
    smin,
    smax,
    non_zero: false,
    known_zero: low_bits_mask_u32(tz),
    checked_end,
  }
  f.normalize()
}

///|
fn I32Fact::sub(a : I32Fact, b : I32Fact) -> I32Fact {
  match (a.as_const(), b.as_const()) {
    (Some(x), Some(y)) => return I32Fact::from_const(x - y)
    _ => ()
  }
  let (umin, umax) = if a.umin >= b.umax {
    (a.umin - b.umax, a.umax - b.umin)
  } else {
    (0UL, 0xFFFFFFFFUL)
  }
  let (smin, smax) = if a.smin - b.smax >= -2147483648L &&
    a.smax - b.smin <= 2147483647L {
    (a.smin - b.smax, a.smax - b.smin)
  } else {
    (-2147483648L, 2147483647L)
  }
  let tz_a = trailing_ones_u32(a.known_zero)
  let tz_b = trailing_ones_u32(b.known_zero)
  let tz = if tz_a < tz_b { tz_a } else { tz_b }
  let f : I32Fact = {
    umin,
    umax,
    smin,
    smax,
    non_zero: false,
    known_zero: low_bits_mask_u32(tz),
    checked_end: 0UL,
  }
  f.normalize()
}

///|
fn I32Fact::mul(a : I32Fact, b : I32Fact) -> I32Fact {
  match (a.as_const(), b.as_const()) {
    (Some(x), Some(y)) => return I32Fact::from_const(x * y)
    _ => ()
  }
  let (umin, umax) = if a.umax == 0UL || b.umax == 0UL {
    (0UL, 0UL)
  } else if a.umax <= 0xFFFFFFFFUL / b.umax {
    (a.umin * b.umin, a.umax * b.umax)
  } else {
    (0UL, 0xFFFFFFFFUL)
  }
  let (smin, smax) = if a.smin >= 0L &&
    b.smin >= 0L &&
    (b.smax == 0L || a.smax <= 2147483647L / b.smax) {
    (a.smin * b.smin, a.smax * b.smax)
  } else {
    (-2147483648L, 2147483647L)
  }
  let tz = trailing_ones_u32(a.known_zero) + trailing_ones_u32(b.known_zero)
  let f : I32Fact = {
    umin,
    umax,
    smin,
    smax,
    non_zero: false,
    known_zero: low_bits_mask_u32(tz),
    checked_end: 0UL,
  }
  f.normalize()
}

///|
fn I32Fact::bit_and(a : I32Fact, b : I32Fact) -> I32Fact {
  match (a.as_const(), b.as_const()) {
    (Some(x), Some(y)) => return I32Fact::from_const(x & y)
    _ => ()
  }
  let kz = a.known_zero | b.known_zero
  let max_from_bits = (kz ^ 0xFFFFFFFFU).to_uint64()
  let umax = u64_min(u64_min(a.umax, b.umax), max_from_bits)
  let f : I32Fact = {
    umin: 0UL,
    umax,
    smin: -2147483648L,
    smax: 2147483647L,
    non_zero: false,
    known_zero: kz,
    checked_end: 0UL,
  }
  f.normalize()
}

///|
fn I32Fact::bit_or(a : I32Fact, b : I32Fact) -> I32Fact {
  match (a.as_const(), b.as_const()) {
    (Some(x), Some(y)) => return I32Fact::from_const(x | y)
    _ => ()
  }
  let kz = a.known_zero & b.known_zero
  let umax = (kz ^ 0xFFFFFFFFU).to_uint64()
  let umin = u64_max(a.umin, b.umin)
  let f : I32Fact = {
    umin,
    umax,
    smin: -2147483648L,
    smax: 2147483647L,
    non_zero: a.non_zero || b.non_zero,
    known_zero: kz,
    checked_end: 0UL,
  }
  f.normalize()
}

///|
fn I32Fact::bit_xor(a : I32Fact, b : I32Fact) -> I32Fact {
  match (a.as_const(), b.as_const()) {
    (Some(x), Some(y)) => return I32Fact::from_const(x ^ y)
    _ => ()
  }
  let kz = a.known_zero & b.known_zero
  let umax = (kz ^ 0xFFFFFFFFU).to_uint64()
  let f : I32Fact = {
    umin: 0UL,
    umax,
    smin: -2147483648L,
    smax: 2147483647L,
    non_zero: false,
    known_zero: kz,
    checked_end: 0UL,
  }
  f.normalize()
}

///|
fn I32Fact::shl(a : I32Fact, b : I32Fact) -> I32Fact {
  match b.as_const() {
    Some(sh) => {
      let s = sh & 31
      match a.as_const() {
        Some(x) => return I32Fact::from_const(x << s)
        None => ()
      }
      let low_mask = low_bits_mask_u32(s)
      let kz = (a.known_zero << s) | low_mask
      let (umin, umax) = if s == 0 {
        (a.umin, a.umax)
      } else if a.umax <= 0xFFFFFFFFUL >> s {
        (a.umin << s, a.umax << s)
      } else {
        (0UL, (kz ^ 0xFFFFFFFFU).to_uint64())
      }
      let f : I32Fact = {
        umin,
        umax,
        smin: -2147483648L,
        smax: 2147483647L,
        non_zero: false,
        known_zero: kz,
        checked_end: 0UL,
      }
      f.normalize()
    }
    None => I32Fact::top()
  }
}

///|
fn I32Fact::shr_u(a : I32Fact, b : I32Fact) -> I32Fact {
  match b.as_const() {
    Some(sh) => {
      let s = sh & 31
      let umin = a.umin >> s
      let umax = a.umax >> s
      let high_mask = if s == 0 { 0U } else { 0xFFFFFFFFU << (32 - s) }
      let kz = (a.known_zero >> s) | high_mask
      let f : I32Fact = {
        umin,
        umax,
        smin: -2147483648L,
        smax: 2147483647L,
        non_zero: umin > 0UL,
        known_zero: kz,
        checked_end: 0UL,
      }
      f.normalize()
    }
    None => I32Fact::top()
  }
}

///|
fn I32Fact::shr_s(a : I32Fact, b : I32Fact) -> I32Fact {
  match b.as_const() {
    Some(sh) => {
      let s = sh & 31
      let smin = a.smin >> s
      let smax = a.smax >> s
      I32Fact::from_s_range(smin, smax)
    }
    None => I32Fact::top()
  }
}

///|
fn I32Fact::div_u(a : I32Fact, b : I32Fact) -> I32Fact {
  if b.umin > 0UL {
    I32Fact::from_u_range(a.umin / b.umax, a.umax / b.umin)
  } else {
    I32Fact::top()
  }
}

///|
fn I32Fact::rem_u(a : I32Fact, b : I32Fact) -> I32Fact {
  if b.umax > 0UL {
    I32Fact::from_u_range(0UL, u64_min(a.umax, b.umax - 1UL))
  } else {
    I32Fact::top()
  }
}

///|
fn I32Fact::refine(
  self : I32Fact,
  op : CmpOp,
  c : Int32,
  is_true : Bool,
) -> I32Fact {
  let eff = if is_true { op } else { op.negate() }
  let cu = c.reinterpret_as_uint().to_uint64()
  let cs = c.to_int64()
  let mut umin = self.umin
  let mut umax = self.umax
  let mut smin = self.smin
  let mut smax = self.smax
  let mut nz = self.non_zero
  let mut kz = self.known_zero
  match eff {
    LtU => if cu > 0UL { umax = u64_min(umax, cu - 1UL) }
    LeU => umax = u64_min(umax, cu)
    GtU => if cu < 0xFFFFFFFFUL { umin = u64_max(umin, cu + 1UL) }
    GeU => umin = u64_max(umin, cu)
    LtS => if cs > -2147483648L { smax = i64_min(smax, cs - 1L) }
    LeS => smax = i64_min(smax, cs)
    GtS => if cs < 2147483647L { smin = i64_max(smin, cs + 1L) }
    GeS => smin = i64_max(smin, cs)
    Eq => return { ..I32Fact::from_const(c), checked_end: self.checked_end, }
    Ne => {
      if c == 0 {
        nz = true
        umin = u64_max(umin, 1UL)
      }
      if cs == smin && smin < 2147483647L {
        smin = smin + 1L
      }
      if cs == smax && smax > -2147483648L {
        smax = smax - 1L
      }
      if cu == umin && umin < 0xFFFFFFFFUL {
        umin = umin + 1UL
      }
      if cu == umax && umax > 0UL {
        umax = umax - 1UL
      }
    }
  }
  kz = kz | high_zero_mask_u32(umax)
  let f : I32Fact = {
    umin,
    umax,
    smin,
    smax,
    non_zero: nz,
    known_zero: kz,
    checked_end: self.checked_end,
  }
  f.normalize()
}

///|
fn trailing_ones_u64(v : UInt64) -> Int32 {
  let mut x = v
  let mut n = 0
  while n < 64 && (x & 1UL) != 0UL {
    n += 1
    x = x >> 1
  }
  n
}

///|
fn low_bits_mask_u64(n : Int32) -> UInt64 {
  if n <= 0 {
    0UL
  } else if n >= 64 {
    0xFFFFFFFFFFFFFFFFUL
  } else {
    (1UL << n) - 1UL
  }
}

///|
fn high_zero_mask_u64(umax : UInt64) -> UInt64 {
  if umax == 0UL {
    return 0xFFFFFFFFFFFFFFFFUL
  }
  if umax >= 0x8000000000000000UL {
    return 0UL
  }
  let mut v = umax
  v = v | (v >> 1)
  v = v | (v >> 2)
  v = v | (v >> 4)
  v = v | (v >> 8)
  v = v | (v >> 16)
  v = v | (v >> 32)
  v ^ 0xFFFFFFFFFFFFFFFFUL
}

///|
fn I64Fact::top() -> I64Fact {
  {
    umin: 0UL,
    umax: 0xFFFFFFFFFFFFFFFFUL,
    smin: -9223372036854775808L,
    smax: 9223372036854775807L,
    non_zero: false,
    known_zero: 0UL,
  }
}

///|
fn I64Fact::normalize(self : I64Fact) -> I64Fact {
  let mut umin = self.umin
  let mut umax = self.umax
  if umin > umax {
    umin = 0UL
    umax = 0xFFFFFFFFFFFFFFFFUL
  }
  let mut smin = self.smin
  let mut smax = self.smax
  if smin > smax {
    smin = -9223372036854775808L
    smax = 9223372036854775807L
  }
  if umax <= 0x7FFFFFFFFFFFFFFFUL {
    let us_min = umin.reinterpret_as_int64()
    let us_max = umax.reinterpret_as_int64()
    smin = i64_max(smin, us_min)
    smax = i64_min(smax, us_max)
  } else if umin >= 0x8000000000000000UL {
    let us_min = umin.reinterpret_as_int64()
    let us_max = umax.reinterpret_as_int64()
    smin = i64_max(smin, us_min)
    smax = i64_min(smax, us_max)
  }
  if smin >= 0L {
    umin = u64_max(umin, smin.reinterpret_as_uint64())
    umax = u64_min(umax, smax.reinterpret_as_uint64())
  } else if smax < 0L {
    umin = u64_max(umin, smin.reinterpret_as_uint64())
    umax = u64_min(umax, smax.reinterpret_as_uint64())
  }
  if umin > umax || smin > smax {
    return I64Fact::top()
  }
  let known_zero = self.known_zero | high_zero_mask_u64(umax)
  let nz = self.non_zero || umin > 0UL || smin > 0L || smax < 0L
  { umin, umax, smin, smax, non_zero: nz, known_zero, }
}

///|
fn I64Fact::from_const(v : Int64) -> I64Fact {
  let u = v.reinterpret_as_uint64()
  {
    umin: u,
    umax: u,
    smin: v,
    smax: v,
    non_zero: v != 0L,
    known_zero: u ^ 0xFFFFFFFFFFFFFFFFUL,
  }
}

///|
fn I64Fact::from_u_range(lo : UInt64, hi : UInt64) -> I64Fact {
  let f : I64Fact = {
    umin: lo,
    umax: hi,
    smin: -9223372036854775808L,
    smax: 9223372036854775807L,
    non_zero: lo > 0UL,
    known_zero: 0UL,
  }
  f.normalize()
}

///|
fn I64Fact::from_s_range(lo : Int64, hi : Int64) -> I64Fact {
  let f : I64Fact = {
    umin: 0UL,
    umax: 0xFFFFFFFFFFFFFFFFUL,
    smin: lo,
    smax: hi,
    non_zero: lo > 0L || hi < 0L,
    known_zero: 0UL,
  }
  f.normalize()
}

///|
fn I64Fact::as_const(self : I64Fact) -> Int64? {
  if self.umin == self.umax {
    Some(self.umin.reinterpret_as_int64())
  } else {
    None
  }
}

///|
fn I64Fact::join(self : I64Fact, other : I64Fact) -> I64Fact {
  {
    umin: u64_min(self.umin, other.umin),
    umax: u64_max(self.umax, other.umax),
    smin: i64_min(self.smin, other.smin),
    smax: i64_max(self.smax, other.smax),
    non_zero: self.non_zero && other.non_zero,
    known_zero: self.known_zero & other.known_zero,
  }
}

///|
fn I64Fact::add(a : I64Fact, b : I64Fact) -> I64Fact {
  match (a.as_const(), b.as_const()) {
    (Some(x), Some(y)) => return I64Fact::from_const(x + y)
    _ => ()
  }
  let tz_a = trailing_ones_u64(a.known_zero)
  let tz_b = trailing_ones_u64(b.known_zero)
  let tz = if tz_a < tz_b { tz_a } else { tz_b }
  let kz = low_bits_mask_u64(tz)
  if a.umax <= 0xFFFFFFFFFFFFFFFFUL - b.umax {
    let umin = a.umin + b.umin
    let umax = a.umax + b.umax
    let f : I64Fact = {
      umin,
      umax,
      smin: -9223372036854775808L,
      smax: 9223372036854775807L,
      non_zero: umin > 0UL,
      known_zero: kz,
    }
    return f.normalize()
  }
  { ..I64Fact::top(), known_zero: kz, }
}

///|
fn I64Fact::sub(a : I64Fact, b : I64Fact) -> I64Fact {
  match (a.as_const(), b.as_const()) {
    (Some(x), Some(y)) => return I64Fact::from_const(x - y)
    _ => ()
  }
  let tz_a = trailing_ones_u64(a.known_zero)
  let tz_b = trailing_ones_u64(b.known_zero)
  let tz = if tz_a < tz_b { tz_a } else { tz_b }
  let kz = low_bits_mask_u64(tz)
  if a.umin >= b.umax {
    let umin = a.umin - b.umax
    let umax = a.umax - b.umin
    let f : I64Fact = {
      umin,
      umax,
      smin: -9223372036854775808L,
      smax: 9223372036854775807L,
      non_zero: umin > 0UL,
      known_zero: kz,
    }
    return f.normalize()
  }
  { ..I64Fact::top(), known_zero: kz, }
}

///|
fn I64Fact::mul(a : I64Fact, b : I64Fact) -> I64Fact {
  match (a.as_const(), b.as_const()) {
    (Some(x), Some(y)) => return I64Fact::from_const(x * y)
    _ => ()
  }
  let tz = trailing_ones_u64(a.known_zero) + trailing_ones_u64(b.known_zero)
  let kz = low_bits_mask_u64(if tz > 64 { 64 } else { tz })
  if b.umax == 0UL || a.umax <= 0xFFFFFFFFFFFFFFFFUL / b.umax {
    let umin = a.umin * b.umin
    let umax = a.umax * b.umax
    let f : I64Fact = {
      umin,
      umax,
      smin: -9223372036854775808L,
      smax: 9223372036854775807L,
      non_zero: umin > 0UL,
      known_zero: kz,
    }
    return f.normalize()
  }
  { ..I64Fact::top(), known_zero: kz, }
}

///|
fn I64Fact::bit_and(a : I64Fact, b : I64Fact) -> I64Fact {
  match (a.as_const(), b.as_const()) {
    (Some(x), Some(y)) => return I64Fact::from_const(x & y)
    _ => ()
  }
  let kz = a.known_zero | b.known_zero
  let umax = u64_min(u64_min(a.umax, b.umax), kz ^ 0xFFFFFFFFFFFFFFFFUL)
  let f : I64Fact = {
    umin: 0UL,
    umax,
    smin: -9223372036854775808L,
    smax: 9223372036854775807L,
    non_zero: false,
    known_zero: kz,
  }
  f.normalize()
}

///|
fn I64Fact::bit_or(a : I64Fact, b : I64Fact) -> I64Fact {
  match (a.as_const(), b.as_const()) {
    (Some(x), Some(y)) => return I64Fact::from_const(x | y)
    _ => ()
  }
  let kz = a.known_zero & b.known_zero
  let f : I64Fact = {
    umin: u64_max(a.umin, b.umin),
    umax: kz ^ 0xFFFFFFFFFFFFFFFFUL,
    smin: -9223372036854775808L,
    smax: 9223372036854775807L,
    non_zero: a.non_zero || b.non_zero,
    known_zero: kz,
  }
  f.normalize()
}

///|
fn I64Fact::bit_xor(a : I64Fact, b : I64Fact) -> I64Fact {
  match (a.as_const(), b.as_const()) {
    (Some(x), Some(y)) => return I64Fact::from_const(x ^ y)
    _ => ()
  }
  let kz = a.known_zero & b.known_zero
  let f : I64Fact = {
    umin: 0UL,
    umax: kz ^ 0xFFFFFFFFFFFFFFFFUL,
    smin: -9223372036854775808L,
    smax: 9223372036854775807L,
    non_zero: false,
    known_zero: kz,
  }
  f.normalize()
}

///|
fn I64Fact::shl(a : I64Fact, b : I64Fact) -> I64Fact {
  match (a.as_const(), b.as_const()) {
    (Some(x), Some(y)) => return I64Fact::from_const(x << (y.to_int() & 63))
    _ => ()
  }
  match b.as_const() {
    Some(sh_raw) => {
      let sh = sh_raw.to_int() & 63
      if sh == 0 {
        return a
      }
      let kz = (a.known_zero << sh) | low_bits_mask_u64(sh)
      let limit = 0xFFFFFFFFFFFFFFFFUL >> sh
      if a.umax <= limit {
        let f : I64Fact = {
          umin: a.umin << sh,
          umax: a.umax << sh,
          smin: -9223372036854775808L,
          smax: 9223372036854775807L,
          non_zero: a.umin << sh > 0UL,
          known_zero: kz,
        }
        return f.normalize()
      }
      { ..I64Fact::top(), known_zero: kz, }
    }
    None => I64Fact::top()
  }
}

///|
fn I64Fact::shr_u(a : I64Fact, b : I64Fact) -> I64Fact {
  match (a.as_const(), b.as_const()) {
    (Some(x), Some(y)) => {
      let sh = y.to_int() & 63
      return I64Fact::from_const(
        (x.reinterpret_as_uint64() >> sh).reinterpret_as_int64(),
      )
    }
    _ => ()
  }
  match b.as_const() {
    Some(sh_raw) => {
      let sh = sh_raw.to_int() & 63
      if sh == 0 {
        return a
      }
      let top_zeros = 0xFFFFFFFFFFFFFFFFUL << (64 - sh)
      let kz = (a.known_zero >> sh) | top_zeros
      let f : I64Fact = {
        umin: a.umin >> sh,
        umax: a.umax >> sh,
        smin: -9223372036854775808L,
        smax: 9223372036854775807L,
        non_zero: a.umin >> sh > 0UL,
        known_zero: kz,
      }
      f.normalize()
    }
    None => I64Fact::from_u_range(0UL, a.umax)
  }
}

///|
fn I64Fact::shr_s(a : I64Fact, b : I64Fact) -> I64Fact {
  match (a.as_const(), b.as_const()) {
    (Some(x), Some(y)) => return I64Fact::from_const(x >> (y.to_int() & 63))
    _ => ()
  }
  match b.as_const() {
    Some(sh_raw) => {
      let sh = sh_raw.to_int() & 63
      if sh == 0 {
        return a
      }
      I64Fact::from_s_range(a.smin >> sh, a.smax >> sh)
    }
    None => I64Fact::top()
  }
}

///|
fn I64Fact::div_u(a : I64Fact, b : I64Fact) -> I64Fact {
  if b.umin == 0UL {
    return I64Fact::top()
  }
  match (a.as_const(), b.as_const()) {
    (Some(x), Some(y)) =>
      return I64Fact::from_const(
        (x.reinterpret_as_uint64() / y.reinterpret_as_uint64()).reinterpret_as_int64(),
      )
    _ => ()
  }
  I64Fact::from_u_range(a.umin / b.umax, a.umax / b.umin)
}

///|
fn I64Fact::rem_u(a : I64Fact, b : I64Fact) -> I64Fact {
  if b.umin == 0UL {
    return I64Fact::top()
  }
  match (a.as_const(), b.as_const()) {
    (Some(x), Some(y)) =>
      return I64Fact::from_const(
        (x.reinterpret_as_uint64() % y.reinterpret_as_uint64()).reinterpret_as_int64(),
      )
    _ => ()
  }
  let hi = u64_min(a.umax, b.umax - 1UL)
  I64Fact::from_u_range(0UL, hi)
}

///|
fn I64Fact::extend_i32_u(fa : I32Fact) -> I64Fact {
  let kz = fa.known_zero.to_uint64() | 0xFFFFFFFF00000000UL
  let f : I64Fact = {
    umin: fa.umin,
    umax: fa.umax,
    smin: fa.umin.reinterpret_as_int64(),
    smax: fa.umax.reinterpret_as_int64(),
    non_zero: fa.non_zero,
    known_zero: kz,
  }
  f.normalize()
}

///|
fn I64Fact::extend_i32_s(fa : I32Fact) -> I64Fact {
  let kz = if fa.smin >= 0L {
    fa.known_zero.to_uint64() | 0xFFFFFFFF00000000UL
  } else {
    fa.known_zero.to_uint64()
  }
  let f : I64Fact = {
    umin: 0UL,
    umax: 0xFFFFFFFFFFFFFFFFUL,
    smin: fa.smin,
    smax: fa.smax,
    non_zero: fa.non_zero,
    known_zero: kz,
  }
  f.normalize()
}

///|
fn I32Fact::wrap_i64(fa : I64Fact) -> I32Fact {
  let kz32 = (fa.known_zero & 0xFFFFFFFFUL).to_uint()
  let mut umin = 0UL
  let mut umax = 0xFFFFFFFFUL
  let mut smin = -2147483648L
  let mut smax = 2147483647L
  let mut nz = false
  if fa.umax <= 0xFFFFFFFFUL {
    umin = fa.umin
    umax = fa.umax
    nz = fa.non_zero
  }
  if fa.smin >= -2147483648L && fa.smax <= 2147483647L {
    smin = fa.smin
    smax = fa.smax
    nz = nz || fa.non_zero
  }
  let f : I32Fact = {
    umin,
    umax,
    smin,
    smax,
    non_zero: nz,
    known_zero: kz32,
    checked_end: 0UL,
  }
  f.normalize()
}

///|
fn I64Fact::refine(
  self : I64Fact,
  op : CmpOp,
  c : Int64,
  is_true : Bool,
) -> I64Fact {
  let eff = if is_true { op } else { op.negate() }
  let cu = c.reinterpret_as_uint64()
  let mut umin = self.umin
  let mut umax = self.umax
  let mut smin = self.smin
  let mut smax = self.smax
  let mut nz = self.non_zero
  match eff {
    LtU => if cu > 0UL { umax = u64_min(umax, cu - 1UL) }
    LeU => umax = u64_min(umax, cu)
    GtU => if cu < 0xFFFFFFFFFFFFFFFFUL { umin = u64_max(umin, cu + 1UL) }
    GeU => umin = u64_max(umin, cu)
    LtS => if c > -9223372036854775808L { smax = i64_min(smax, c - 1L) }
    LeS => smax = i64_min(smax, c)
    GtS => if c < 9223372036854775807L { smin = i64_max(smin, c + 1L) }
    GeS => smin = i64_max(smin, c)
    Eq => return I64Fact::from_const(c)
    Ne => {
      if c == 0L {
        nz = true
        umin = u64_max(umin, 1UL)
      }
      if c == smin && smin < 9223372036854775807L {
        smin = smin + 1L
      }
      if c == smax && smax > -9223372036854775808L {
        smax = smax - 1L
      }
    }
  }
  let f : I64Fact = {
    umin,
    umax,
    smin,
    smax,
    non_zero: nz,
    known_zero: self.known_zero,
  }
  f.normalize()
}

///|
fn ValFact::i32_or_top(self : ValFact) -> I32Fact {
  match self {
    FI32(f) => f
    _ => I32Fact::top()
  }
}

///|
fn ValFact::i64_or_top(self : ValFact) -> I64Fact {
  match self {
    FI64(f) => f
    _ => I64Fact::top()
  }
}

///|
fn ValFact::join(self : ValFact, other : ValFact) -> ValFact {
  match (self, other) {
    (FI32(a), FI32(b)) => FI32(a.join(b))
    (FI64(a), FI64(b)) => FI64(a.join(b))
    _ => Top
  }
}

///|
fn ValFact::zero_for(vt : ValType) -> ValFact {
  match vt {
    I32 => FI32(I32Fact::from_const(0))
    I64 => FI64(I64Fact::from_const(0L))
    _ => Top
  }
}

///|
fn refine_locals(locals : Array[ValFact], pred : Pred?, is_true : Bool) -> Unit {
  match pred {
    None => ()
    Some(p) =>
      match p {
        Not(inner) => refine_locals(locals, Some(inner), !is_true)
        LocalTruthyI32(idx) =>
          if idx >= 0 && idx < locals.length() {
            let cur = locals[idx].i32_or_top()
            locals[idx] = FI32(cur.refine(Ne, 0, is_true))
          }
        LocalCmpI32(idx, op, c) =>
          if idx >= 0 && idx < locals.length() {
            let cur = locals[idx].i32_or_top()
            locals[idx] = FI32(cur.refine(op, c, is_true))
          }
        LocalCmpI64(idx, op, c) =>
          if idx >= 0 && idx < locals.length() {
            let cur = locals[idx].i64_or_top()
            locals[idx] = FI64(cur.refine(op, c, is_true))
          }
      }
  }
}

///|
fn join_locals(a : Array[ValFact], b : Array[ValFact]) -> Array[ValFact] {
  let n = a.length()
  let out : Array[ValFact] = Array(capacity=n)
  for i = 0; i < n; i = i + 1 {
    out.push(a[i].join(b[i]))
  }
  out
}

///|
fn collect_modified_locals(
  instrs : Array[Instr],
  modified : Map[Int32, Bool],
) -> Unit {
  for instr in instrs {
    match instr {
      LocalSet(idx) | LocalTee(idx) => modified[idx] = true
      Block(_, body) | Loop(_, body) => collect_modified_locals(body, modified)
      If(_, then_b, else_b) => {
        collect_modified_locals(then_b, modified)
        collect_modified_locals(else_b, modified)
      }
      _ => ()
    }
  }
}

///|
fn invalidate_locals(
  locals : Array[ValFact],
  modified : Map[Int32, Bool],
) -> Unit {
  modified.each(fn(idx, _) {
    if idx >= 0 && idx < locals.length() {
      locals[idx] = Top
    }
  })
}

///|
fn I32Fact::record_checked_end(self : I32Fact, req_end : UInt64) -> I32Fact {
  if req_end == 0UL || req_end > 0x7FFFFFFFUL {
    return self
  }
  let new_end = u64_max(self.checked_end, req_end)
  let new_umax = u64_min(self.umax, 0x7FFFFFF0UL)
  let f : I32Fact = { ..self, umax: new_umax, checked_end: new_end, }
  f.normalize()
}

///|
fn can_elide_dom_bce(base : I32Fact, offset : Int32, width : Int32) -> Bool {
  let off_u = offset.reinterpret_as_uint().to_uint64()
  let req_end = off_u + width.to_uint64()
  req_end > 0UL && base.checked_end >= req_end
}

///|
fn can_elide_mem_addr(base : I32Fact, offset : Int32) -> Bool {
  let off_u = offset.reinterpret_as_uint().to_uint64()
  base.umax + off_u <= 0x7FFFFFF0UL || off_u < base.checked_end
}

///|
fn can_elide_mem_bce(
  base : I32Fact,
  offset : Int32,
  width : Int32,
  has_memory : Bool,
  mem_min_pages : Int32,
) -> Bool {
  if !has_memory || mem_min_pages <= 0 {
    return false
  }
  let off_u = offset.reinterpret_as_uint().to_uint64()
  let sum_max = base.umax + off_u
  if sum_max > 0x7FFFFFF0UL {
    return false
  }
  let mem_min_bytes = mem_min_pages.to_uint64() * 65536UL
  sum_max + width.to_uint64() <= mem_min_bytes
}

///|
fn can_elide_i32_div_s(a : I32Fact, b : I32Fact) -> Bool {
  b.non_zero && (a.smin > -2147483648L || b.smin > -1L || b.smax < -1L)
}

///|
fn can_elide_i32_div_u(b : I32Fact) -> Bool {
  b.non_zero
}

///|
fn can_elide_i64_div_s(a : I64Fact, b : I64Fact) -> Bool {
  b.non_zero && (a.smin > -9223372036854775808L || b.smin > -1L || b.smax < -1L)
}

///|
fn can_elide_i64_div_u(b : I64Fact) -> Bool {
  b.non_zero
}

///|
fn eff_addr_fact(base : I32Fact, offset : Int32) -> I32Fact {
  if offset == 0 {
    base
  } else {
    I32Fact::add(base, I32Fact::from_const(offset))
  }
}
