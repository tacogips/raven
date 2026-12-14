// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: tests/ir_corpus/valid/pure_calls.odin
// source-file: pure_calls.odin sha256=850b0f75deb961c72144d41647368ee01dfcbcf99d62cf9d14d3004169105099
// overflow-default: wrap
// body-sha256: 3817c2ad2ddcfa2c518fd7076bcff667bf892e87ae84104c14bed29d13a82519
module corpus {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  pure def wrap_modulo(x: int, modulus: int): int = if (x % modulus < 0) x % modulus + modulus else x % modulus
  pure def wrap_i32(x: int): int = if (wrap_modulo(x, 4294967296) >= 2147483648) wrap_modulo(x, 4294967296) - 4294967296 else wrap_modulo(x, 4294967296)
  pure def wrap_u8(x: int): int = wrap_modulo(x, 256)
  pure def wrap_u16(x: int): int = wrap_modulo(x, 65536)
  pure def min_int(a: int, b: int): int = if (a < b) a else b
  pure def max_int(a: int, b: int): int = if (a > b) a else b
  
  pure val SCALE = 10
  pure val OFFSET = (-5)
  pure val LIMIT = 1000
  
  // pure_calls.odin:9:1
  pure def scale(x: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = (x * SCALE)
    val f1 = { ...f0, ret: min_int(wrap_u16(t2), LIMIT), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // pure_calls.odin:13:1
  pure def offset(x: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = scale(x)
    val t3 = (t2.ret + OFFSET)
    val f1 = if (t2.fault) { ...f0, done: true, fault: true } else { ...f0, ret: wrap_i32(t3), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // pure_calls.odin:17:1
  pure def lo_hi(a: int, b: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = (max_int(a, b) - min_int(a, b))
    val f1 = { ...f0, ret: wrap_u8(t2), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // pure_calls.odin:21:1
  pure def squash(x: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val f1 = { ...f0, ret: min_int(max_int(x, (-100)), 100), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // pure_calls.odin:25:1
  pure def pipeline(x: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0, l1_y: 0 }
    val t1 = offset(x)
    val f2 = if (t1.fault) { ...f0, done: true, fault: true } else { ...f0, l1_y: t1.ret }
    val f3 = if (f2.done) f2 else {
      val t5 = squash(f2.l1_y)
      val t6 = (0 - f2.l1_y)
      val t7 = squash(wrap_i32(t6))
      val t8 = (t5.ret + t7.ret)
      val f4 = if (t5.fault or t7.fault) { ...f2, done: true, fault: true } else { ...f2, ret: wrap_i32(t8), done: true }
      f4
    }
    { ret: f3.ret, fault: f3.fault }
  }
  
}
