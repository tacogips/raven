module order_spec {
  import workers.* from "./workers"

  val noDeadlock = not(deadlock(current))
  val noInversion = not(inversion(current))
  val safe = all {
    not(faulted), not(race(current)), noDeadlock, noInversion, not(current.seen10),
    (current.st.m0 == 1) == (current.pc0 >= 1 and current.pc0 <= 3),
    (current.st.m0 == 2) == (current.pc1 >= 1 and current.pc1 <= 3),
    (current.st.m1 == 1) == (current.pc0 == 2),
    (current.st.m1 == 2) == (current.pc1 == 2),
  }
}
