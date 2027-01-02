module slow {
  var count: int
  var op: str
  action init = all { count' = 0, op' = "init" }
  action step = {
    nondet a = oneOf(1.to(12))
    nondet b = oneOf(1.to(12))
    nondet c = oneOf(1.to(12))
    nondet d = oneOf(1.to(12))
    all {
      count < 2,
      count' = count + 1,
      op' = if (a + b + c + d > 0) "advance" else "invalid",
    }
  }
  val safe = count >= 0 and count <= 2 and op != "invalid"
}
