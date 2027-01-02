module contracts_spec {
  import contract_model.* from "./contract_model"

  var current: State
  var previous: State
  var operation: str
  var first: bool
  var second: bool
  var fault: str
  var returned: int

  action init = all {
    current' = { digit: 4 },
    previous' = { digit: 4 },
    operation' = "init",
    first' = false,
    second' = false,
    fault' = "",
    returned' = 0,
  }

  action advance = {
    nondet op = oneOf(Set("apply", "requires", "operand", "independent"))
    nondet a = oneOf(Set(false, true))
    nondet b = oneOf(Set(false, true))
    val input = current
    val outcome =
      if (op == "apply") apply(input, a)
      else if (op == "requires") requires_probe(input, a)
      else if (op == "operand") operand_probe(input, 0, a)
      else {
        val r = independent(a, b)
        { st: input, ret: r.ret, fault: r.fault }
      }
    all {
      current' = outcome.st,
      previous' = input,
      operation' = op,
      first' = a,
      second' = b,
      fault' = outcome.fault,
      returned' = outcome.ret,
    }
  }

  action step = if (operation == "init") advance else all {
    current' = current,
    previous' = previous,
    operation' = operation,
    first' = first,
    second' = second,
    fault' = fault,
    returned' = returned,
  }

  val applyOk = operation != "apply" or (
    fault == "" and current.digit == 9 and returned == (if (first) 7 else 3)
  )
  val safe = all {
    applyOk,
    operation != "requires" or (fault == "Contract_Precondition" and current == previous),
    operation != "operand" or (fault == "Div_By_Zero" and current == previous),
    operation != "independent" or (
      fault == "" and current == previous and returned == (if (first) 2 else 0) + (if (second) 1 else 0)
    ),
  }
  val unreachableSuccess = operation != "apply" or not(first) or fault != ""
  val unreachableFailure = operation != "apply" or first or fault != ""
}
