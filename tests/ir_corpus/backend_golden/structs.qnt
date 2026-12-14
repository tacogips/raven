// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: tests/ir_corpus/valid/structs.odin
// source-file: structs.odin sha256=533b0e51d1eb51536e0969f423ff19cebae86762be1e14608e99ec448f228b3e
// overflow-default: wrap
// body-sha256: 7424d68fc2e77aff260bb0412b1aa296f81b6994b95fc06773355360f2933d57
module corpus {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  pure def wrap_modulo(x: int, modulus: int): int = if (x % modulus < 0) x % modulus + modulus else x % modulus
  pure def wrap_i32(x: int): int = if (wrap_modulo(x, 4294967296) >= 2147483648) wrap_modulo(x, 4294967296) - 4294967296 else wrap_modulo(x, 4294967296)
  pure def wrap_i64(x: int): int = if (wrap_modulo(x, 18446744073709551616) >= 9223372036854775808) wrap_modulo(x, 18446744073709551616) - 18446744073709551616 else wrap_modulo(x, 18446744073709551616)
  
  // structs.odin:5:1
  type Vec = { x: int, y: int }
  // structs.odin:10:1
  type Rect = { min: Vec, max: Vec, filled: bool }
  
  // structs.odin:16:1
  pure def width(r: Rect): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = (r.max.x - r.min.x)
    val f1 = { ...f0, ret: wrap_i32(t2), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // structs.odin:20:1
  pure def grow(r: Rect, by: int): { ret: Rect, fault: bool } = {
    val f0 = { done: false, fault: false, ret: { min: { x: 0, y: 0 }, max: { x: 0, y: 0 }, filled: false }, l2_out: { min: { x: 0, y: 0 }, max: { x: 0, y: 0 }, filled: false } }
    val f1 = { ...f0, l2_out: r }
    val t2 = (f1.l2_out.min.x - by)
    val f3 = { ...f1, l2_out: { ...f1.l2_out, min: { ...f1.l2_out.min, x: wrap_i32(t2) } } }
    val t4 = (f3.l2_out.max.x + by)
    val f5 = { ...f3, l2_out: { ...f3.l2_out, max: { ...f3.l2_out.max, x: wrap_i32(t4) } } }
    val f6 = { ...f5, ret: f5.l2_out, done: true }
    { ret: f6.ret, fault: f6.fault }
  }
  
  // structs.odin:27:1
  pure val unit: { ret: Rect, fault: bool } = {
    val f0 = { done: false, fault: false, ret: { min: { x: 0, y: 0 }, max: { x: 0, y: 0 }, filled: false } }
    val f1 = { ...f0, ret: { min: { x: 0, y: 0 }, max: { x: 1, y: 1 }, filled: true }, done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // structs.odin:31:1
  pure val origin_rect: { ret: Rect, fault: bool } = {
    val f0 = { done: false, fault: false, ret: { min: { x: 0, y: 0 }, max: { x: 0, y: 0 }, filled: false } }
    val f1 = { ...f0, ret: { min: { x: 0, y: 0 }, max: { x: 0, y: 0 }, filled: false }, done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // structs.odin:35:1
  pure def area(r: Rect): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val t2 = width(r)
    val t3 = (r.max.y - r.min.y)
    val t4 = (t2.ret * wrap_i32(t3))
    val f1 = if (t2.fault) { ...f0, done: true, fault: true } else { ...f0, ret: wrap_i64(t4), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // structs.odin:39:1
  pure def swap_axes(v: Vec): { ret: Vec, fault: bool } = {
    val f0 = { done: false, fault: false, ret: { x: 0, y: 0 }, l1_t: { x: 0, y: 0 } }
    val f1 = { ...f0, l1_t: v }
    val f2 = { ...f1, l1_t: { ...f1.l1_t, x: v.y } }
    val f3 = { ...f2, l1_t: { ...f2.l1_t, y: v.x } }
    val f4 = { ...f3, ret: f3.l1_t, done: true }
    { ret: f4.ret, fault: f4.fault }
  }
  
}
