// Hand-written driver for `quint run` over the module extracted from
// c03_state/case.odin. The invariant is independent of the extractor: every
// field stays inside the range of its Odin type and no call faults.
module driver {
  import fx.* from "./fx"

  var s: Acc
  var faults: int

  action init = all {
    s' = { hist: { a: 0, b: 0 }, last: Op_Add, n: 0, v: 0 },
    faults' = 0,
  }

  action step = {
    nondet op = Set(Op_Add, Op_Sub, Op_Neg, Op_Halt).oneOf()
    nondet x = Set(-2147483648, -70000, -1, 0, 1, 65536, 2147483647).oneOf()
    val r = twice(s, op, x)
    all {
      s' = r.st,
      faults' = if (r.fault) faults + 1 else faults,
    }
  }

  val in_range = and {
    s.v >= -2147483648, s.v <= 2147483647,
    s.n >= 0, s.n <= 255,
    s.hist.a >= -32768, s.hist.a <= 32767,
    s.hist.b >= -32768, s.hist.b <= 32767,
    faults == 0,
  }
}
