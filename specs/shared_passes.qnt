// One part of a project in two checkouts that share a store: run r works in checkout r.
// specs/verify_reuse.qnt covers two runs in one checkout, damaged records and failures undone.
// A `bound` part has a verdict that depends on the path: the tools accept it only in checkout 0.
// Each checkout holds input version 1, which the tools accept, or 2, which they refuse.
module shared_passes {
  var op: str
  var arg: int
  var bound: bool
  var v0: int
  var v1: int
  // Who stored the pass under the key: 0 nobody, 1 run 0, 2 run 1.
  // k1, k2: version 1 and 2. k3, k4: the same for a bound part in checkout 1.
  var k1: int
  var k2: int
  var k3: int
  var k4: int
  // Per run: 0 idle, 1 running, 2 passed, 3 temporary file written, 4 settled, 5 reused, 6 failed.
  var p0: int
  var p1: int
  // Key taken before the part started.
  var b0: int
  var b1: int
  // The input was written after the key was taken, also when it was changed back.
  var c0: bool
  var c1: bool

  def content(r: int): int = if (r == 0) v0 else v1
  def accepts(v: int, r: int): bool = v == 1 and (not(bound) or r == 0)
  def now(r: int): int = if (bound and r == 1) content(r) + 2 else content(r)
  def owner(k: int): int = if (k == 1) k1 else if (k == 2) k2 else if (k == 3) k3 else if (k == 4) k4 else 0
  def stored(k: int): bool = owner(k) != 0
  def phase(r: int): int = if (r == 0) p0 else p1
  def key(r: int): int = if (r == 0) b0 else b1
  def changed(r: int): bool = if (r == 0) c0 else c1

  // Sets what belongs to run r: phase, key and the mark of a change.
  action settle(name: str, r: int, x: int, p: int, b: int, c: bool): bool = all {
    op' = name, arg' = x, bound' = bound,
    p0' = if (r == 0) p else p0, p1' = if (r == 1) p else p1,
    b0' = if (r == 0) b else b0, b1' = if (r == 1) b else b1,
    c0' = if (r == 0) c else c0, c1' = if (r == 1) c else c1
  }
  action same_content = all { v0' = v0, v1' = v1 }
  // Key k gets this owner, 0 for none. Key 0 leaves the store alone.
  action keep(k: int, there: int): bool = all {
    k1' = if (k == 1) there else k1, k2' = if (k == 2) there else k2,
    k3' = if (k == 3) there else k3, k4' = if (k == 4) there else k4
  }

  action init = {
    nondet b = Set(false, true).oneOf()
    all {
      op' = "init", arg' = 0, bound' = b, v0' = 1, v1' = 1,
      k1' = 0, k2' = 0, k3' = 0, k4' = 0,
      p0' = 0, p1' = 0, b0' = 0, b1' = 0, c0' = false, c1' = false
    }
  }

  // The file of checkout r gets the other version.
  action edit(r: int): bool = {
    val p = phase(r)
    val b = key(r)
    val c = changed(r) or phase(r) == 1 or phase(r) == 2
    val v = 3 - content(r)
    all {
      settle("edit", r, r, p, b, c), keep(0, 0),
      v0' = if (r == 0) v else v0, v1' = if (r == 1) v else v1
    }
  }
  // The bound of the store removes a pass at any time.
  action prune(k: int): bool = {
    val p = phase(0)
    val b = key(0)
    val c = changed(0)
    all { stored(k), settle("prune", 0, k, p, b, c), keep(k, 0), same_content }
  }
  // Takes the key and looks it up. arg r + 10 is a run with --fresh.
  action begin(r: int, fresh: bool): bool = {
    val b = now(r)
    val p = if (not(fresh) and stored(now(r))) 5 else 1
    val x = if (fresh) r + 10 else r
    all { or { phase(r) == 0, phase(r) >= 4 }, settle("begin", r, x, p, b, false), keep(0, 0), same_content }
  }
  // The process reads its input once. A failure removes the pass of the key.
  action finish(r: int): bool = {
    val good = accepts(content(r), r)
    val b = key(r)
    val c = changed(r)
    all { phase(r) == 1, settle("finish", r, r, if (good) 2 else 6, b, c), keep(if (good) 0 else b, 0), same_content }
  }
  // Takes the key and the witness again; only inputs that nobody wrote are recorded.
  action write(r: int): bool = {
    val p = if (now(r) == key(r) and not(changed(r))) 3 else 4
    val b = key(r)
    val c = changed(r)
    all { phase(r) == 2, settle("write", r, r, p, b, c), keep(0, 0), same_content }
  }
  // arg r + 10 replaces the pass that the other run stored.
  action publish(r: int): bool = {
    val b = key(r)
    val c = changed(r)
    val x = if (owner(key(r)) == 2 - r) r + 10 else r
    all { phase(r) == 3, settle("publish", r, x, 4, b, c), keep(b, r + 1), same_content }
  }
  // The run dies. What it was writing stays behind under its temporary name; then arg is r + 10.
  action crash(r: int): bool = {
    val x = if (phase(r) == 3) r + 10 else r
    all { phase(r) >= 1, phase(r) <= 3, settle("crash", r, x, 0, 0, false), keep(0, 0), same_content }
  }

  action step = any {
    nondet r = Set(0, 1).oneOf()
    edit(r),
    nondet k = Set(1, 2, 3, 4).filter(x => stored(x)).oneOf()
    prune(k),
    nondet r = Set(0, 1).oneOf()
    nondet f = Set(true, false).oneOf()
    begin(r, f),
    nondet r = Set(0, 1).filter(x => phase(x) == 1).oneOf()
    finish(r),
    nondet r = Set(0, 1).filter(x => phase(x) == 2).oneOf()
    write(r),
    nondet r = Set(0, 1).filter(x => phase(x) == 3).oneOf()
    publish(r),
    nondet r = Set(0, 1).filter(x => phase(x) >= 1 and phase(x) <= 3).oneOf()
    crash(r)
  }

  val safe = and {
    // Version 2 is refused everywhere, and a bound part in checkout 1 always.
    k2 == 0, k3 == 0, k4 == 0,
    // A reused pass was accepted for the input and the checkout of the run that reuses it.
    p0 == 5 implies b0 == 1,
    p1 == 5 implies b1 == 1 and not(bound)
  }
  // Reachability controls: each must be violated. The step that is the witness is in op and arg, and the
  // store names the run that published, so no other history can violate them.
  // Checkout 1 reuses the pass that checkout 0 stored, while checkout 0 already holds other content.
  val neverAcross = not(op == "begin" and arg == 1 and p1 == 5 and k1 == 1 and v0 == 2)
  // Run 1 publishes over the pass that run 0 stored.
  val neverBoth = not(op == "publish" and arg == 11)
  // Run 0 dies with its temporary file written, and the pass of run 1 is still there.
  val neverOrphan = not(op == "crash" and arg == 10 and k1 == 2)

  // The same as fixed histories. `quint test` checks them and writes the traces for the native replay.
  action fixed(b: bool): bool = all {
    op' = "init", arg' = 0, bound' = b, v0' = 1, v1' = 1,
    k1' = 0, k2' = 0, k3' = 0, k4' = 0,
    p0' = 0, p1' = 0, b0' = 0, b1' = 0, c0' = false, c1' = false
  }
  run acrossTest = fixed(false).then(begin(0, false)).then(finish(0)).then(write(0)).then(publish(0))
    .then(edit(0)).then(begin(1, false)).expect(p1 == 5 and k1 == 1 and v0 == 2)
  run bothTest = fixed(false).then(begin(0, false)).then(begin(1, false)).then(finish(0)).then(finish(1))
    .then(write(0)).then(write(1)).then(publish(0)).then(publish(1)).expect(arg == 11 and k1 == 2)
  run orphanTest = fixed(false).then(begin(0, false)).then(begin(1, false)).then(finish(0)).then(write(0))
    .then(finish(1)).then(write(1)).then(publish(1)).then(crash(0)).expect(arg == 10 and k1 == 2)
    .then(begin(0, false)).expect(p0 == 5)
  // A bound part: checkout 1 does not see the pass of checkout 0, and fails.
  run boundTest = fixed(true).then(begin(0, false)).then(finish(0)).then(write(0)).then(publish(0))
    .then(begin(1, false)).expect(p1 == 1).then(finish(1)).expect(p1 == 6 and k1 == 1)
}
