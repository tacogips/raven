// Publication of the raven-written import directory (support/publish.odin).
// Two files over three Raven releases. Release 3 no longer ships b.
// Disk values: 0 absent, 1..3 content of that release, 9 content written by the user.
module init_publish {
  var op: str
  var arg: int
  var a: int
  var b: int
  // Releases whose hashes the manifest names, as flags, and its final state.
  var r1: int
  var r2: int
  var r3: int
  var ready: int
  // 0 idle, 1 record the intent, 2 files, 3 record the result.
  var phase: int
  var target: int
  // Content the plan saw for a file it will change, or -1 when it leaves it.
  var ta: int
  var tb: int
  var refused: int
  var lost: int

  pure def wantB(v: int): int = if (v == 3) 0 else v
  def known(x: int): bool = or { x == 0, x == 1 and r1 == 1, x == 2 and r2 == 1, x == 3 and r3 == 1 }
  def only(v: int): bool = and {
    r1 == (if (v == 1) 1 else 0), r2 == (if (v == 2) 1 else 0), r3 == (if (v == 3) 1 else 0) }

  action disk_same = all { a' = a, b' = b, lost' = lost }
  action record_same = all { r1' = r1, r2' = r2, r3' = r3, ready' = ready }
  action plan_same = all { target' = target, ta' = ta, tb' = tb }

  action init = all {
    op' = "init", arg' = 0, a' = 0, b' = 0, r1' = 0, r2' = 0, r3' = 0, ready' = 0,
    phase' = 0, target' = 0, ta' = -1, tb' = -1, refused' = 0, lost' = 0 }

  action start(v: int): bool = {
    val ok = (a == v or known(a)) and (b == wantB(v) or known(b))
    val files = a != v or b != wantB(v)
    all {
      phase == 0,
      op' = "start", arg' = v, disk_same, record_same,
      target' = v,
      ta' = if (ok and a != v) a else -1,
      tb' = if (ok and b != wantB(v)) b else -1,
      refused' = if (ok) 0 else 1,
      phase' = if (not(ok)) 0 else if (files) 1 else if (ready == 1 and only(v)) 0 else 3 } }

  action intent = all {
    phase == 1, op' = "step", arg' = 0, disk_same, plan_same, refused' = 0, phase' = 2,
    r1' = if (target == 1) 1 else r1, r2' = if (target == 2) 1 else r2,
    r3' = if (target == 3) 1 else r3, ready' = 0 }

  action write_a = all {
    phase == 2, ta != -1, op' = "step", arg' = 0, record_same, b' = b,
    target' = target, ta' = -1, tb' = tb,
    // Read again directly before replacing. Finding the wanted content is not a conflict.
    if (a == ta or a == target) all { a' = target, refused' = 0, phase' = 2, lost' = if (a == 9) 1 else lost }
    else all { a' = a, refused' = 1, phase' = 0, lost' = lost } }

  action write_b = all {
    phase == 2, ta == -1, tb != -1, op' = "step", arg' = 0, record_same, a' = a,
    target' = target, ta' = ta, tb' = -1,
    if (b == tb or b == wantB(target)) all { b' = wantB(target), refused' = 0, phase' = 2, lost' = if (b == 9) 1 else lost }
    else all { b' = b, refused' = 1, phase' = 0, lost' = lost } }

  action finish = all {
    or { phase == 3, phase == 2 and ta == -1 and tb == -1 },
    op' = "step", arg' = 0, disk_same, plan_same, refused' = 0, phase' = 0, ready' = 1,
    r1' = if (target == 1) 1 else 0, r2' = if (target == 2) 1 else 0, r3' = if (target == 3) 1 else 0 }

  // The process dies between two steps. A step publishes with one rename.
  action crash = all {
    phase > 0, op' = "crash", arg' = 0, disk_same, record_same, plan_same, refused' = 0, phase' = 0 }

  // The user edits or removes a file at any time.
  action user(file: int, value: int): bool = all {
    op' = if (value == 9) "edit" else "delete", arg' = file, record_same, plan_same, lost' = lost,
    a' = if (file == 1) value else a, b' = if (file == 2) value else b,
    refused' = 0, phase' = phase }

  action step = any {
    nondet v = 1.to(3).oneOf()
    start(v),
    intent, write_a, write_b, finish,
    crash,
    nondet f = Set(1, 2).oneOf()
    nondet x = Set(0, 9).oneOf()
    val now = if (f == 1) a else b
    all { x != now, user(f, x) } }

  // Raven never replaces user content and always recognises its own.
  val safe = lost == 0 and (known(a) or a == 9) and (known(b) or b == 9)
  // Reachability controls: both must be violated.
  val neverReady = ready == 0
  val neverRefused = refused == 0
}
