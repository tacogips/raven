module memory_spec {
  import memory_model.* from "./memory_model"

  var current: State
  var previous: State
  var operation: str
  var fault: str
  var steps: int
  var returned: int

  action init = all {
    current' = { digit: 6 },
    previous' = { digit: 6 },
    operation' = "init",
    fault' = "",
    steps' = 0,
    returned' = 0,
  }

  pure def withoutResult(r: { st: State, fault: str }): { st: State, fault: str, ret: int } = { st: r.st, fault: r.fault, ret: 0 }

  action advance = {
    nondet op = oneOf(Set("cleanup", "release", "leak", "read", "repeat"))
    val input = current
    val outcome =
      if (op == "cleanup") cleanup(input, true)
      else if (op == "release") released(input)
      else if (op == "leak") withoutResult(leak_exit(input))
      else if (op == "read") dead_read(input)
      else withoutResult(double_release(input))
    all {
      current' = outcome.st,
      previous' = input,
      operation' = op,
      fault' = outcome.fault,
      returned' = outcome.ret,
      steps' = steps + 1,
    }
  }

  action step = if (steps < 2) advance else all {
    current' = current,
    previous' = previous,
    operation' = operation,
    fault' = fault,
    steps' = steps,
    returned' = returned,
  }

  val cleanupOrder = operation != "cleanup" or (fault == "" and current.digit == 321 and returned == 3)
  val releasedOk = operation != "release" or (fault == "" and current.digit == 42 and returned == 7)
  val faultsRollback = all {
    operation != "leak" or (fault == "Memory_Leak" and current == previous),
    operation != "read" or (fault == "Use_After_Free" and current == previous),
    operation != "repeat" or (fault == "Double_Free" and current == previous),
  }
  val safe = cleanupOrder and releasedOk and faultsRollback
  val unreachableSuccess = operation != "release" or fault != ""
  val unreachableFault = operation != "read" or fault != "Use_After_Free"
}
