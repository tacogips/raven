// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: tests/ir_corpus/valid/overflow_modes.odin
// source-file: overflow_modes.odin sha256=a15c87165fae2efc7fe48594e6c02e8aa7aaad3e907d34c3f91d245a4f8a8634
// overflow-default: wrap
// body-sha256: a777b67034f1f15f73ceeda9d76c2983e91ea25a016cf17c4ee8a609ff41ea23
module corpus {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  pure def wrap_modulo(x: int, modulus: int): int = if (x % modulus < 0) x % modulus + modulus else x % modulus
  pure def in_i16(x: int): bool = x >= (-32768) and x <= 32767
  pure def in_i32(x: int): bool = x >= (-2147483648) and x <= 2147483647
  pure def in_u8(x: int): bool = x >= 0 and x <= 255
  pure def wrap_u8(x: int): int = wrap_modulo(x, 256)
  pure def in_u16(x: int): bool = x >= 0 and x <= 65535
  pure def in_u32(x: int): bool = x >= 0 and x <= 4294967295
  pure def wrap_u64(x: int): int = wrap_modulo(x, 18446744073709551616)
  
  
  // overflow_modes.odin:6:1
  pure def u_wrap_add(a: int, b: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = (a + b)
    val f1 = { ...f0, ret: wrap_u8(t2), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // overflow_modes.odin:11:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def checked_add(a: int, b: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = (a + b)
    val e3 = not(in_u8(t2))
    val f1 = if (e3) { ...f0, done: true, fault: true } else { ...f0, ret: t2, done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // overflow_modes.odin:16:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def checked_sub(a: int, b: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = (a - b)
    val e3 = not(in_i32(t2))
    val f1 = if (e3) { ...f0, done: true, fault: true } else { ...f0, ret: t2, done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // overflow_modes.odin:21:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def checked_mul(a: int, b: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = (a * b)
    val e3 = not(in_u16(t2))
    val f1 = if (e3) { ...f0, done: true, fault: true } else { ...f0, ret: t2, done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // overflow_modes.odin:26:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def checked_neg(a: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = (0 - a)
    val e3 = not(in_i16(t2))
    val f1 = if (e3) { ...f0, done: true, fault: true } else { ...f0, ret: t2, done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // overflow_modes.odin:31:1
  pure def explicit_wrap(a: int, b: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = (a * b)
    val t3 = (wrap_u64(t2) + 1)
    val f1 = { ...f0, ret: wrap_u64(t3), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // overflow_modes.odin:36:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def accumulate(a: int, b: int, c: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0, l3_total: 0 }
    val t1 = (a + b)
    val e2 = not(in_u32(t1))
    val f3 = if (e2) { ...f0, done: true, fault: true } else { ...f0, l3_total: t1 }
    val f4 = if (f3.done) f3 else {
      val t5 = (f3.l3_total + c)
      val e6 = not(in_u32(t5))
      val f7 = if (e6) { ...f3, done: true, fault: true } else { ...f3, l3_total: t5 }
      f7
    }
    val f8 = if (f4.done) f4 else {
      val f9 = { ...f4, ret: f4.l3_total, done: true }
      f9
    }
    { ret: f8.ret, fault: f8.fault }
  }
  
}
