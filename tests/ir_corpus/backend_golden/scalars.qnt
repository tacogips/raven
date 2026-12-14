// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: tests/ir_corpus/valid/scalars.odin
// source-file: scalars.odin sha256=b2249f2261e06b25e80499bcebf27fafc764fdc0127164f76cb0aff2548a4387
// overflow-default: wrap
// body-sha256: b1ca3f82d860b9e82e85351c74be870129f44af0548c553b06bee9c80f9d3df1
module corpus {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  pure def wrap_modulo(x: int, modulus: int): int = if (x % modulus < 0) x % modulus + modulus else x % modulus
  pure def wrap_i64(x: int): int = if (wrap_modulo(x, 18446744073709551616) >= 9223372036854775808) wrap_modulo(x, 18446744073709551616) - 18446744073709551616 else wrap_modulo(x, 18446744073709551616)
  pure def wrap_u8(x: int): int = wrap_modulo(x, 256)
  pure def wrap_u32(x: int): int = wrap_modulo(x, 4294967296)
  pure def bit_at(v: int, i: int): int = (v / 2^i) % 2
  pure def bit_op(op: int, x: int, y: int): int = if (op == 0) x * y else if (op == 1) x + y - x * y else if (op == 2) (x + y) % 2 else x * (1 - y)
  pure def bit_combine(op: int, a: int, b: int, bits: int): int = {
    val ua = wrap_modulo(a, 2^bits)
    val ub = wrap_modulo(b, 2^bits)
    0.to(bits - 1).fold(0, (acc, i) => acc + bit_op(op, bit_at(ua, i), bit_at(ub, i)) * 2^i)
  }
  
  pure val U8_MAX = 255
  pure val I8_MIN = (-128)
  pure val BIG = 18446744073709551615
  pure val LOW = (-9223372036854775808)
  
  // scalars.odin:10:1
  pure def widen(a: int, b: int, c: int, d: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = (a + b)
    val t3 = (wrap_i64(t2) + c)
    val t4 = (wrap_i64(t3) + d)
    val f1 = { ...f0, ret: wrap_i64(t4), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // scalars.odin:14:1
  pure def narrow(x: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val f1 = { ...f0, ret: wrap_u8(x), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // scalars.odin:18:1
  pure def reinterpret(x: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val f1 = { ...f0, ret: wrap_u32(x), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // scalars.odin:22:1
  pure def mix(a: int, b: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = (a - b)
    val f1 = { ...f0, ret: wrap_i64(t2), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // scalars.odin:26:1
  pure def limits(a: int, b: int, c: int, d: int): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val f1 = { ...f0, ret: ((((a == U8_MAX) or (b == I8_MIN)) or (c == BIG)) or (d == LOW)), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // scalars.odin:30:1
  pure def hex_literals(x: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val f1 = { ...f0, ret: wrap_u32(bit_combine(1, wrap_u32(bit_combine(1, wrap_u32(bit_combine(0, x, 4278255360, 32)), 10, 32)), 15, 32)), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
}
