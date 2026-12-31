// Order of `raven verify` with durations (formal/schedule.odin, formal/schedule_order.odin) over one fixed graph.
// needs (all must pass):   0 extraction, 3 definitions after 0, 5 replay after 2
// waits (any result will do, also of a later part): 1 proof imports 3
// milliseconds of the last pass: 0:1  1:9  2:4  3:2  4:10  5:6
// remaining chain, by hand:      0:12 1:9  2:10 3:11 4:10  5:6
module verify_order {
  var op: str
  var arg: int
  // 0 waiting, 1 running, 2 passed, 3 failed, 4 blocked.
  var s0: int
  var s1: int
  var s2: int
  var s3: int
  var s4: int
  var s5: int

  pure val JOBS = 2
  pure val PARTS = 0.to(5)
  pure val CHAIN = Map(0 -> 12, 1 -> 9, 2 -> 10, 3 -> 11, 4 -> 10, 5 -> 6)
  pure def needs(p: int): Set[int] = if (p == 3) Set(0) else if (p == 5) Set(2) else Set()
  pure def waits(p: int): Set[int] = if (p == 1) Set(3) else Set()

  def state_of(p: int): int = if (p == 0) s0 else if (p == 1) s1 else if (p == 2) s2 else if (p == 3) s3 else if (p == 4) s4 else s5
  def running = PARTS.filter(p => state_of(p) == 1).size()
  def ready(p: int): bool = and {
    state_of(p) == 0,
    needs(p).forall(d => state_of(d) == 2),
    waits(p).forall(d => state_of(d) >= 2) }
  // The longest remaining chain first, then the smaller index.
  def startable(p: int): bool = ready(p) and PARTS.forall(q => ready(q) implies
    (CHAIN.get(q) < CHAIN.get(p) or (CHAIN.get(q) == CHAIN.get(p) and q >= p)))

  action set_all(f: int -> int): bool = all {
    s0' = f.get(0), s1' = f.get(1), s2' = f.get(2), s3' = f.get(3), s4' = f.get(4), s5' = f.get(5) }

  action init = all { op' = "init", arg' = 0, s0' = 0, s1' = 0, s2' = 0, s3' = 0, s4' = 0, s5' = 0 }

  action part_starts(p: int): bool = {
    val f = PARTS.mapBy(q => if (q == p) 1 else state_of(q))
    all { running < JOBS, startable(p), op' = "start", arg' = p, set_all(f) }
  }

  action part_passes(p: int): bool = {
    val f = PARTS.mapBy(q => if (q == p) 2 else state_of(q))
    all { state_of(p) == 1, op' = "pass", arg' = p, set_all(f) }
  }

  action part_fails(p: int): bool = {
    val f = PARTS.mapBy(q => if (q == p) 3 else if (state_of(q) == 0 and needs(q).contains(p)) 4 else state_of(q))
    all { state_of(p) == 1, op' = "fail", arg' = p, set_all(f) }
  }

  action step = any {
    nondet p = PARTS.filter(x => running < JOBS and startable(x)).oneOf()
    part_starts(p),
    nondet p = PARTS.filter(x => state_of(x) == 1).oneOf()
    part_passes(p),
    nondet p = PARTS.filter(x => state_of(x) == 1).oneOf()
    part_fails(p) }

  def settled = PARTS.forall(p => state_of(p) >= 2)
  val safe = and {
    running <= JOBS,
    // A need has passed before its part starts.
    PARTS.forall(p => (state_of(p) >= 1 and state_of(p) <= 3) implies needs(p).forall(d => state_of(d) == 2)),
    // An import has a result before the importing part starts.
    PARTS.forall(p => (state_of(p) >= 1 and state_of(p) <= 3) implies waits(p).forall(d => state_of(d) >= 2)),
    // Only a failed or blocked need blocks. An import never does.
    PARTS.forall(p => state_of(p) == 4 implies needs(p).exists(d => state_of(d) >= 3)),
    // The order never leaves the run without work before every part has a result.
    (running == 0 and PARTS.forall(p => not(ready(p)))) implies settled }
  // Reachability controls: each must be violated.
  val neverSettled = not(settled)
  val neverAfterFailedImport = not(state_of(3) >= 3 and state_of(1) == 2)
  // Part 1 has the smaller index; only the order starts 2 and 4 before it.
  val neverOutOfOrder = not(state_of(1) == 0 and state_of(2) == 1 and state_of(4) == 1)
}
