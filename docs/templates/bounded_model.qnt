module bounded_model {
  var count: int
  var value: int
  var op: str

  action init = all { count' = 0, value' = 0, op' = "init" }

  action advance = all {
    count < 2,
    {
      nondet picked = oneOf(1.to(12))
      all { count' = count + 1, value' = picked, op' = "advance" }
    },
  }

  action idle = all { count' = count, value' = value, op' = "idle" }

  // Two useful transitions and one to exercise the terminal idle operation.
  action step = if (count == 2) idle else advance
  val safe = count >= 0 and count <= 2 and value >= 0 and value <= 12
  run terminal = init.then(advance).then(advance).then(idle)
    .expect(count == 2 and op == "idle" and safe)
}
