// Two runs of `raven verify` over one part and one store (reuse/store.odin).
// Two input versions; the tools accept 1 and refuse 2. A record is named by its key.
module verify_reuse {
  var op: str
  var arg: int
  var ver: int
  // Slot of each key: 0 none, 1 intact pass, 2 damaged.
  var k1: int
  var k2: int
  // Per run: 0 idle, 1 running, 2 passed, 3 temporary file written, 4 passed and settled, 5 reused, 6 failed.
  var p0: int
  var p1: int
  // Key taken before the part started, and the version its process read.
  var b0: int
  var b1: int
  var r0: int
  var r1: int
  // 1 once the input was written after the key was taken, also when it was changed back.
  var c0: int
  var c1: int

  pure def accepts(v: int): bool = v == 1
  def slot(k: int): int = if (k == 1) k1 else k2
  def phase(r: int): int = if (r == 0) p0 else p1
  def key(r: int): int = if (r == 0) b0 else b1
  def read(r: int): int = if (r == 0) r0 else r1
  def changed(r: int): int = if (r == 0) c0 else c1

  // Old values are bound by `val` before the assignments; Veil needs that.
  action become(name: str, x: int, v: int, s: int -> int, p: int -> int, b: int -> int, d: int -> int, c: int -> int): bool = all {
    op' = name, arg' = x, ver' = v,
    k1' = s.get(1), k2' = s.get(2),
    p0' = p.get(0), p1' = p.get(1), b0' = b.get(0), b1' = b.get(1), r0' = d.get(0), r1' = d.get(1),
    c0' = c.get(0), c1' = c.get(1)
  }
  def slots(k: int, v: int): int -> int = Set(1, 2).mapBy(i => if (i == k) v else slot(i))
  def phases(r: int, v: int): int -> int = Set(0, 1).mapBy(i => if (i == r) v else phase(i))
  def taken(r: int, v: int): int -> int = Set(0, 1).mapBy(i => if (i == r) v else key(i))
  def reads(r: int, v: int): int -> int = Set(0, 1).mapBy(i => if (i == r) v else read(i))

  def same_changes: int -> int = Set(0, 1).mapBy(i => changed(i))

  action init = all {
    op' = "init", arg' = 0, ver' = 1, k1' = 0, k2' = 0,
    p0' = 0, p1' = 0, b0' = 0, b1' = 0, r0' = 0, r1' = 0, c0' = 0, c1' = 0
  }

  action edit(w: int): bool = {
    val s = slots(0, 0)
    val p = phases(2, 0)
    val b = taken(2, 0)
    val d = reads(2, 0)
    val c = Set(0, 1).mapBy(i => if (phase(i) == 1 or phase(i) == 2) 1 else changed(i))
    val x = w
    val v = w
    all { w != ver, become("edit", x, v, s, p, b, d, c) }
  }
  action damage(k: int): bool = {
    val s = slots(k, 2)
    val p = phases(2, 0)
    val b = taken(2, 0)
    val d = reads(2, 0)
    val c = same_changes
    val x = k
    val v = ver
    all { slot(k) == 1, become("damage", x, v, s, p, b, d, c) }
  }
  action evict(k: int): bool = {
    val s = slots(k, 0)
    val p = phases(2, 0)
    val b = taken(2, 0)
    val d = reads(2, 0)
    val c = same_changes
    val x = k
    val v = ver
    all { slot(k) != 0, become("evict", x, v, s, p, b, d, c) }
  }
  // Takes the key and looks it up. arg r + 10 is a run with --fresh.
  action begin(r: int, fresh: bool): bool = {
    val s = slots(0, 0)
    val p = phases(r, if (not(fresh) and slot(ver) == 1) 5 else 1)
    val b = taken(r, ver)
    val d = reads(r, 0)
    val c = Set(0, 1).mapBy(i => if (i == r) 0 else changed(i))
    val x = if (fresh) r + 10 else r
    val v = ver
    all { or { phase(r) == 0, phase(r) >= 4 }, become("begin", x, v, s, p, b, d, c) }
  }
  // The process reads its input once, at any time after the key was taken.
  action finish(r: int): bool = {
    val s = slots(if (accepts(ver)) 0 else key(r), 0)
    val p = phases(r, if (accepts(ver)) 2 else 6)
    val b = taken(2, 0)
    val d = reads(r, ver)
    val c = same_changes
    val x = r
    val v = ver
    all { phase(r) == 1, become("finish", x, v, s, p, b, d, c) }
  }
  // Takes the key and the witness again; only inputs that nobody wrote are recorded.
  action write(r: int): bool = {
    val s = slots(0, 0)
    val p = phases(r, if (ver == key(r) and changed(r) == 0) 3 else 4)
    val b = taken(2, 0)
    val d = reads(2, 0)
    val c = same_changes
    val x = r
    val v = ver
    all { phase(r) == 2, become("write", x, v, s, p, b, d, c) }
  }
  action publish(r: int): bool = {
    val s = slots(key(r), 1)
    val p = phases(r, 4)
    val b = taken(2, 0)
    val d = reads(2, 0)
    val c = same_changes
    val x = r
    val v = ver
    all { phase(r) == 3, become("publish", x, v, s, p, b, d, c) }
  }

  action step = any {
    nondet v = Set(1, 2).oneOf()
    edit(v),
    nondet k = Set(1, 2).filter(x => slot(x) == 1).oneOf()
    damage(k),
    nondet k = Set(1, 2).filter(x => slot(x) != 0).oneOf()
    evict(k),
    nondet r = Set(0, 1).oneOf()
    nondet f = Set(true, false).oneOf()
    begin(r, f),
    nondet r = Set(0, 1).filter(x => phase(x) == 1).oneOf()
    finish(r),
    nondet r = Set(0, 1).filter(x => phase(x) == 2).oneOf()
    write(r),
    nondet r = Set(0, 1).filter(x => phase(x) == 3).oneOf()
    publish(r)
  }

  val safe = and {
    // A stored pass belongs to inputs the tools accept.
    Set(1, 2).forall(k => slot(k) == 1 implies accepts(k)),
    // So does a reused one.
    Set(0, 1).forall(r => phase(r) == 5 implies accepts(key(r))),
    Set(0, 1).forall(r => phase(r) == 2 or phase(r) == 3 implies accepts(read(r)))
  }
  // Reachability controls: each must be violated.
  val neverReused = Set(0, 1).forall(r => phase(r) != 5)
  val neverBoth = not(p0 == 3 and p1 == 3 and b0 == b1)
  val neverUnstored = Set(0, 1).forall(r => not(phase(r) == 4 and key(r) != read(r)))
}
