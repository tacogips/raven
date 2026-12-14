// A legal Quint model whose user type is called Rec_0, the same name codegen
// invents for the first anonymous record.
module collide {
  type Rec_0 = { p: int, q: int }

  var a: { x: int }
  var b: Rec_0
  var op: str

  action init = all { a' = { x: 0 }, b' = { p: 0, q: 0 }, op' = "init" }
  action step = all { a' = a, b' = b, op' = "step" }
}
