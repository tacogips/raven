// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: tests/ir_corpus/valid/division_shifts.odin
// source-file: division_shifts.odin sha256=090476d6872f8ac30112169f5d2c9c2bf921c8b152a2cc4cc86bcf6edc686a0b
// overflow-default: wrap
// body-sha256: 946b6da4dd943cca6e2e9a91ff065f9469dbb02bded5b5ee55211bae4e78b6c7
module corpus {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  pure def wrap_modulo(x: int, modulus: int): int = if (x % modulus < 0) x % modulus + modulus else x % modulus
  pure def wrap_u8(x: int): int = wrap_modulo(x, 256)
  pure def wrap_u16(x: int): int = wrap_modulo(x, 65536)
  pure def wrap_u32(x: int): int = wrap_modulo(x, 4294967296)
  pure def div_trunc(a: int, b: int): int = if (b == 0) 0 else a / b
  pure def rem_trunc(a: int, b: int): int = if (b == 0) 0 else a % b
  pure def floor_div(a: int, b: int): int = if (a >= 0) a / b else -((-a + b - 1) / b)
  pure def shift_amount(n: int): int = if (n < 0 or n > 127) 0 else n
  pure def shl_raw(a: int, n: int): int = a * 2^shift_amount(n)
  pure def shr_raw(a: int, n: int): int = floor_div(a, 2^shift_amount(n))
  pure def bit_at(v: int, i: int): int = (v / 2^i) % 2
  pure def bit_op(op: int, x: int, y: int): int = if (op == 0) x * y else if (op == 1) x + y - x * y else if (op == 2) (x + y) % 2 else x * (1 - y)
  pure def bit_combine(op: int, a: int, b: int, bits: int): int = {
    val ua = wrap_modulo(a, 2^bits)
    val ub = wrap_modulo(b, 2^bits)
    0.to(bits - 1).fold(0, (acc, i) => acc + bit_op(op, bit_at(ua, i), bit_at(ub, i)) * 2^i)
  }
  
  
  // division_shifts.odin:6:1
  pure def quotient(a: int, b: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val e2 = (b == 0) or (a == (-2147483648) and b == -1)
    val f1 = if (e2) { ...f0, done: true, fault: true } else { ...f0, ret: div_trunc(a, b), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // division_shifts.odin:10:1
  pure def remainder(a: int, b: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val e2 = (b == 0)
    val f1 = if (e2) { ...f0, done: true, fault: true } else { ...f0, ret: rem_trunc(a, b), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // division_shifts.odin:14:1
  pure def half(a: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val f1 = { ...f0, ret: div_trunc(a, 2), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // division_shifts.odin:18:1
  pure def shift_left(a: int, n: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val e2 = (n < 0 or n >= 32)
    val f1 = if (e2) { ...f0, done: true, fault: true } else { ...f0, ret: wrap_u32(shl_raw(a, n)), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // division_shifts.odin:22:1
  pure def shift_right(a: int, n: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val e2 = (n < 0 or n >= 64)
    val f1 = if (e2) { ...f0, done: true, fault: true } else { ...f0, ret: shr_raw(a, n), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // division_shifts.odin:26:1
  pure def top_byte(a: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val e2 = (24 < 0 or 24 >= 32)
    val f1 = if (e2) { ...f0, done: true, fault: true } else { ...f0, ret: wrap_u8(shr_raw(a, 24)), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // division_shifts.odin:30:1
  pure def mask(a: int, b: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val f1 = { ...f0, ret: wrap_u16(bit_combine(1, wrap_u16(bit_combine(1, wrap_u16(bit_combine(1, wrap_u16(bit_combine(0, a, b, 16)), wrap_u16(bit_combine(2, a, b, 16)), 16)), wrap_u16(bit_combine(3, a, b, 16)), 16)), wrap_u16(-a - 1), 16)), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // division_shifts.odin:34:1
  pure def set_bit(x: int, bit: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val e2 = (bit < 0 or bit >= 8)
    val f1 = if (e2) { ...f0, done: true, fault: true } else { ...f0, ret: wrap_u8(bit_combine(1, x, wrap_u8(shl_raw(1, bit)), 8)), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
}
