module model {
  var count: int
  var op: str
  action init = all { count' = 0, op' = "init" }
  action advance = all {
    count < 2,
    {
      nondet a = oneOf(1.to(12))
      nondet b = oneOf(1.to(12))
      nondet c = oneOf(1.to(12))
      nondet d = oneOf(1.to(12))
      all {
        count' = count + 1,
        op' = if (a + b + c + d > 0) "advance" else "invalid",
      }
    },
  }
  action idle = all { count' = count, op' = "idle" }
  action step = if (count == 2) idle else advance
  val safe = count >= 0 and count <= 2 and op != "invalid"
}
