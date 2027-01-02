module division_spec {
  import stdlib_model.* from "./stdlib_model"

  run quotientThreeTest = assert(Set(0, 1, 2, 3, 7, 254, 255).forall(n =>
    quotient(n) == { ret: n / 3, fault: "" }))
  run remainderThreeTest = assert(Set(0, 1, 2, 3, 7, 254, 255).forall(n =>
    remainder(n) == { ret: n % 3, fault: "" }))

  var input: int
  var q: int
  var r: int
  var stepped: bool

  action init = all { input' = 0, q' = 0, r' = 0, stepped' = false }
  action step = all {
    not(stepped),
    {
      nondet n = oneOf(Set(7, 8))
      all {
        input' = n,
        q' = quotient(n).ret,
        r' = remainder(n).ret,
        stepped' = true,
      }
    },
  }
  val divisionLaw = not(stepped) or (3 * q + r == input and 0 <= r and r < 3)
  val neverStepped = not(stepped)
}
