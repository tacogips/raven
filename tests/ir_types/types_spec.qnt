module types_spec {
  import Types.* from "./Types"

  val maximum = 18446744073709551615
  var before: int
  var written: int
  var result: int
  var after: int
  var fault: str
  var didStep: bool

  action initAt(initial: int): bool = all {
    before' = initial,
    written' = 0,
    result' = 0,
    after' = initial,
    fault' = "",
    didStep' = false,
  }

  action update(input: int): bool = {
    val outcome = checked_update({ n: before }, input)
    all {
      not(didStep),
      before' = before,
      written' = input,
      result' = outcome.ret,
      after' = if (outcome.fault == "") outcome.st.n else before,
      fault' = outcome.fault,
      didStep' = true,
    }
  }

  action init = {
    nondet initial = Set(0, maximum).oneOf()
    initAt(initial)
  }

  action step = {
    nondet input = Set(0, 1, maximum).oneOf()
    update(input)
  }

  val safe = not(didStep) or
    (if (before + written > maximum)
       fault == "Overflow" and after == before
     else
       fault == "" and after == written and result == before + written)

  run vec_reaches_success = initAt(0).then(update(1))
    .expect(safe and didStep and after == 1 and fault == "" and result == 1)
  run vec_reaches_rollback = initAt(maximum).then(update(1))
    .expect(safe and didStep and after == maximum and fault == "Overflow")

  run vec_checked_boundaries = assert(
    Set(0, maximum).forall(old => Set(0, 1, maximum).forall(input => {
      val outcome = checked_update({ n: old }, input)
      val committed = if (outcome.fault == "") outcome.st.n else old
      if (old + input > maximum)
        outcome.fault == "Overflow" and committed == old
      else
        outcome.fault == "" and committed == input and outcome.ret == old + input
    })))

  run vec_collection_bound = assert(
    sum([1,1,1,1,1,1,1,1]).ret == 8 and
    sum([1,1,1,1,1,1,1,1]).fault == "" and
    sum([1,1,1,1,1,1,1,1,1]).fault == "Bound_Exceeded")

  run vec_aggregate_constants = assert(
    BASE == { inner: { value: 5 } } and VALUES == [3, 7, 2])
}
