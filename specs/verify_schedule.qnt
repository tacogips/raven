// Scheduling of `raven verify` (formal/schedule.odin) over one fixed graph:
// 0 worker, 1 model, 2 build, 3 extraction after 0, 4 replay after 1 and 2, 5 vectors after 3.
module verify_schedule {
  var op: str
  var arg: int
  // 0 waiting, 1 running, 2 passed, 3 failed, 4 blocked.
  var s0: int
  var s1: int
  var s2: int
  var s3: int
  var s4: int
  var s5: int
  // Parts whose child reported a failure. Only the children write it.
  var failures: int

  pure val JOBS = 2
  def state_of(p: int): int = if (p == 0) s0 else if (p == 1) s1 else if (p == 2) s2 else if (p == 3) s3 else if (p == 4) s4 else s5
  pure def after(p: int): Set[int] = if (p == 3) Set(0) else if (p == 4) Set(1, 2) else if (p == 5) Set(3) else Set()
  pure val PARTS = 0.to(5)
  def running = PARTS.filter(p => state_of(p) == 1).size()
  def ready(p: int): bool = state_of(p) == 0 and after(p).forall(d => state_of(d) == 2)
  def startable(p: int): bool = ready(p) and PARTS.forall(q => q < p implies not(ready(q)))

  action set_all(f: int -> int): bool = all {
    s0' = f.get(0), s1' = f.get(1), s2' = f.get(2), s3' = f.get(3), s4' = f.get(4), s5' = f.get(5) }

  action init = all {
    op' = "init", arg' = 0, s0' = 0, s1' = 0, s2' = 0, s3' = 0, s4' = 0, s5' = 0, failures' = 0 }

  action part_starts(p: int): bool = {
    val f = PARTS.mapBy(q => if (q == p) 1 else state_of(q))
    all {
      running < JOBS, startable(p),
      op' = "start", arg' = p, failures' = failures,
      set_all(f) }
  }

  action part_passes(p: int): bool = {
    val f = PARTS.mapBy(q => if (q == p) 2 else state_of(q))
    all {
      state_of(p) == 1, op' = "pass", arg' = p, failures' = failures,
      set_all(f) }
  }

  // A failure blocks everything that waits for it, also through another part.
  action part_fails(p: int): bool = {
    val f = PARTS.mapBy(q => if (q == p) 3
      else if (state_of(q) == 0 and (after(q).contains(p) or after(q).exists(d => after(d).contains(p)))) 4
      else state_of(q))
    all {
      state_of(p) == 1, op' = "fail", arg' = p, failures' = failures + 1,
      set_all(f) }
  }

  // Choose among the parts that can act, so that a random trace runs until everything is settled.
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
    PARTS.forall(p => (state_of(p) >= 1 and state_of(p) <= 3) implies after(p).forall(d => state_of(d) == 2)),
    PARTS.forall(p => state_of(p) == 4 implies after(p).exists(d => state_of(d) >= 3)),
    // Nothing running and nothing startable means that every part has a result.
    (running == 0 and PARTS.forall(p => not(ready(p)))) implies settled,
    // No failure is lost.
    PARTS.filter(p => state_of(p) == 3).size() == failures }
  // Reachability controls: each must be violated.
  val neverSettled = not(settled)
  val neverBlocked = PARTS.forall(p => state_of(p) != 4)
  val neverFull = running < JOBS
}
