// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: tests/ir_corpus/valid/enums_switch.odin
// source-file: enums_switch.odin sha256=f697ce4cd96f439208075d13a73192d1f1d6a7dd66b4dd5b140c6a6b4f82135c
// overflow-default: wrap
// body-sha256: feea361d7ad359602d4932ea7e29d4e3e605388fc2cfe31308c6d2e2a530306a
module corpus {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  pure def wrap_modulo(x: int, modulus: int): int = if (x % modulus < 0) x % modulus + modulus else x % modulus
  pure def wrap_u32(x: int): int = wrap_modulo(x, 4294967296)
  pure def enum_value_Color(x: Color): int = match x { | Color_Red => 0 | Color_Green => 4 | Color_Blue => 5 }
  pure def enum_value_Signed(x: Signed): int = match x { | Signed_Neg => (-2) | Signed_Zero => 0 | Signed_Pos => 2 }
  
  // enums_switch.odin:5:1
  type Color = Color_Red | Color_Green | Color_Blue
  // enums_switch.odin:11:1
  type Signed = Signed_Neg | Signed_Zero | Signed_Pos
  
  // enums_switch.odin:17:1
  pure def to_code(c: Color): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t1 = enum_value_Color(c)
    val f2 = if (t1 == 0) {
      val f3 = { ...f0, ret: 1, done: true }
      f3
    } else if (t1 == 4) {
      val f4 = { ...f0, ret: 2, done: true }
      f4
    } else if (t1 == 5) {
      val f5 = { ...f0, ret: 3, done: true }
      f5
    } else {
      f0
    }
    val f6 = if (f2.done) f2 else {
      val f7 = { ...f2, ret: 0, done: true }
      f7
    }
    { ret: f6.ret, fault: f6.fault }
  }
  
  // enums_switch.odin:29:1
  pure def u_next(c: Color): { ret: Color, fault: bool } = {
    val f0 = { done: false, fault: false, ret: Color_Red }
    val t1 = enum_value_Color(c)
    val f2 = if (t1 == 0) {
      val f3 = { ...f0, ret: Color_Green, done: true }
      f3
    } else if (t1 == 4) {
      val f4 = { ...f0, ret: Color_Blue, done: true }
      f4
    } else if (t1 == 5) {
      val f5 = { ...f0, ret: Color_Red, done: true }
      f5
    } else {
      f0
    }
    val f6 = if (f2.done) f2 else {
      val f7 = { ...f2, ret: Color_Red, done: true }
      f7
    }
    { ret: f6.ret, fault: f6.fault }
  }
  
  // enums_switch.odin:43:1
  pure def sign_of(s: Signed): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t1 = enum_value_Signed(s)
    val f2 = if (t1 == (-2)) {
      val f3 = { ...f0, ret: (-1), done: true }
      f3
    } else if (t1 == 0) {
      val f4 = { ...f0, ret: 0, done: true }
      f4
    } else {
      val f5 = { ...f0, ret: 1, done: true }
      f5
    }
    { ret: f2.ret, fault: f2.fault }
  }
  
  // enums_switch.odin:54:1
  pure def bucket(n: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val f1 = if (n == 0) {
      val f2 = { ...f0, ret: 0, done: true }
      f2
    } else if (n == 1 or n == 2 or n == 3) {
      val f3 = { ...f0, ret: 1, done: true }
      f3
    } else {
      val f4 = { ...f0, ret: 2, done: true }
      f4
    }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // enums_switch.odin:65:1
  pure def is_primary(c: Color): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val f1 = { ...f0, ret: ((c == Color_Red) or (c == Color_Blue)), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // enums_switch.odin:69:1
  pure def as_number(c: Color): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val f1 = { ...f0, ret: wrap_u32(enum_value_Color(c)), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
}
