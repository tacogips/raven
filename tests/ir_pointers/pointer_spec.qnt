module pointer_spec {
  import pointer_model.* from "./pointer_model"

  var current: State
  var previous: State
  var operation: str
  var fault: str
  var returned: int
  var steps: int

  action init = all {
    current' = { digit: 6, left: 0, right: 0, linked: false },
    previous' = { digit: 6, left: 0, right: 0, linked: false },
    operation' = "init",
    fault' = "",
    returned' = 0,
    steps' = 0,
  }

  action advance = {
    nondet op = oneOf(Set("same", "distinct", "linked", "dead", "null"))
    val input = current
    val outcome =
      if (op == "same" or op == "distinct") alias_effect(input, op == "same")
      else if (op == "linked") linked_write(input)
      else if (op == "dead") dead_alias(input)
      else null_link(input)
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
    returned' = returned,
    steps' = steps,
  }

  val aliasEffect = (operation != "same" and operation != "distinct") or all {
    fault == "",
    current == { digit: 42, left: 7, right: 8, linked: true },
    returned == (if (operation == "same") 7 else 8),
  }

  val linkedWrite = operation != "linked" or all {
    fault == "",
    current == { digit: 42, left: 4, right: 12, linked: true },
    returned == 12,
  }

  val rollback = all {
    operation != "dead" or (fault == "Use_After_Free" and current == previous),
    operation != "null" or (fault == "Null_Deref" and current == previous),
  }

  val safe = aliasEffect and linkedWrite and rollback
  val neverSame = operation != "same" or fault != ""
  val neverDead = operation != "dead" or fault != "Use_After_Free"
  val neverNull = operation != "null" or fault != "Null_Deref"
}
