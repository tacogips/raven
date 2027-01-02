module model {
  var count: int
  var op: str
  action init = all { count' = 0, op' = "init" }
  action idle = all { count' = count, op' = "idle" }
  action advance = {
    nondet mode = oneOf(1.to(2))
    val eligible = mode == 1
    all {
      eligible and count < 2,
      {
        nondet a = oneOf(1.to(11))
        nondet b = oneOf(1.to(11))
        nondet c = oneOf(1.to(11))
        all {
          count' = count + 1,
          op' = if (a + b + c > 0) "advance" else "invalid",
        }
      },
    }
  }
  action step = any { advance, idle }
  val safe = count >= 0 and count <= 2 and op != "invalid"
}
