module counter_spec {
  import workers.* from "./workers"

  val noRace = not(race(current))
  val correctTotal = not(complete(current)) or current.st.x == 2
  val safe = all {
    not(faulted), noRace, not(deadlock(current)), not(inversion(current)),
    (current.st.m0 == 1) == (current.pc0 >= 1 and current.pc0 <= 3),
    (current.st.m0 == 2) == (current.pc1 >= 1 and current.pc1 <= 3),
    current.st.m1 == 0,
    current.st.x == ((if (current.pc0 >= 3) 1 else 0) + (if (current.pc1 >= 3) 1 else 0)),
  }
  val neverFirst0 = current.pc0 != 1 or current.pc1 != 0
  val neverFirst1 = current.pc0 != 0 or current.pc1 != 1
  val neverIdle = op != "idle"
}
