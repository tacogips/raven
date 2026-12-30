// Shared slots of `raven verify` (reuse/slots.odin): three runs, two slots, one queue.
// A driver calls one procedure for `got` and `wait`; the code decides which it was.
module verify_slots {
  var op: str
  var arg: int
  // The run that holds each slot, 0 none.
  var s1: int
  var s2: int
  // The runs that wait, oldest first, 0 none.
  var q1: int
  var q2: int
  var q3: int
  // 1 once a run got a slot while an older one waited.
  var jumped: int

  pure val RUNS = 1.to(3)
  val free: bool = s1 == 0 or s2 == 0
  def queued(r: int): bool = q1 == r or q2 == r or q3 == r
  def turn(r: int): bool = (q1 == 0 or q1 == r) and free

  action slots(a: int, b: int): bool = all { s1' = a, s2' = b }
  action queue(a: int, b: int, c: int): bool = all { q1' = a, q2' = b, q3' = c }
  // The queue x y z without r.
  action without(r: int, x: int, y: int, z: int): bool = queue(
    if (x == r) y else x,
    if (x == r or y == r) z else y,
    if (x == r or y == r or z == r) 0 else z)
  action event(name: str, x: int, j: int): bool = all { op' = name, arg' = x, jumped' = j }

  action init = all {
    op' = "init", arg' = 0, s1' = 0, s2' = 0, q1' = 0, q2' = 0, q3' = 0, jumped' = 0
  }
  // Only the oldest waiting run, or any run when nobody waits, takes a free slot.
  action got(r: int): bool = {
    val x = q1  val y = q2  val z = q3  val a = s1  val b = s2  val j = jumped
    all {
      turn(r), event("got", r, if (x != 0 and x != r) 1 else j),
      slots(if (a == 0) r else a, if (a == 0) b else r), without(r, x, y, z)
    }
  }
  action wait(r: int): bool = {
    val x = q1  val y = q2  val z = q3  val a = s1  val b = s2  val j = jumped
    val old = queued(r)
    all {
      not(turn(r)), event("wait", r, j), slots(a, b),
      queue(if (not(old) and x == 0) r else x,
            if (not(old) and x != 0 and y == 0) r else y,
            if (not(old) and x != 0 and y != 0) r else z)
    }
  }
  action finish(s: int): bool = {
    val x = q1  val y = q2  val z = q3  val a = s1  val b = s2  val j = jumped
    all {
      if (s == 1) a != 0 else b != 0, event("finish", s, j),
      slots(if (s == 1) 0 else a, if (s == 2) 0 else b), queue(x, y, z)
    }
  }
  // A run gives up its place, because nothing of it may start any more.
  action leave(r: int): bool = {
    val x = q1  val y = q2  val z = q3  val a = s1  val b = s2  val j = jumped
    all { x == r or y == r or z == r, event("leave", r, j), slots(a, b), without(r, x, y, z) }
  }
  // The system closes every descriptor of a killed run.
  action crash(r: int): bool = {
    val x = q1  val y = q2  val z = q3  val a = s1  val b = s2  val j = jumped
    all {
      x == r or y == r or z == r or a == r or b == r, event("crash", r, j),
      slots(if (a == r) 0 else a, if (b == r) 0 else b), without(r, x, y, z)
    }
  }
  action step = any {
    nondet r = RUNS.oneOf()
    got(r),
    nondet r = RUNS.oneOf()
    wait(r),
    nondet s = 1.to(2).oneOf()
    finish(s),
    nondet r = RUNS.oneOf()
    leave(r),
    nondet r = RUNS.oneOf()
    crash(r)
  }

  val safe = and {
    // Nobody overtakes, and nobody waits twice.
    jumped == 0,
    q1 == 0 implies q2 == 0, q2 == 0 implies q3 == 0,
    q1 == 0 or (q1 != q2 and q1 != q3), q2 == 0 or q2 != q3,
    // A free slot and a queue mean that the oldest waiting run can go on.
    (q1 != 0 and free) implies turn(q1)
  }
  // Reachability controls: each must be violated.
  val neverFullQueue = q3 == 0
  val neverBoth = not(s1 != 0 and s1 == s2)
  val neverFreeWithQueue = not(free and q1 != 0)
}
