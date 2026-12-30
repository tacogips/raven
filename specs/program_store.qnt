// Two callers of `raven builds odin` for one key (reuse/program.odin).
// Programs 1 and 2 take one unit of the store, program 3 takes two; the store holds two units.
// A driver runs one procedure for `hit` and `want`, one for `share` and `begin`, and one for
// `publish` and `full`: the code decides which of the two it was, the comparison judges it.
module program_store {
  var op: str
  var arg: int
  // The program the record of the key names, 0 none. It may name one that was removed.
  var entry: int
  var o1: int
  var o2: int
  var o3: int
  // The caller that holds the lock of the key, 0 none.
  var owner: int
  // Per caller: 0 idle, 1 wants to compile, 2 compiling, 3 compiled, 4 running, 5 failed, 6 store full.
  var p1: int
  var p2: int
  // 1 for a caller with --fresh.
  var f1: int
  var f2: int
  // The program a caller compiled or runs.
  var h1: int
  var h2: int
  // 1 once a caller without --fresh compiled although a stored program was there.
  var needless: int

  def has(o: int): int = if (o == 1) o1 else if (o == 2) o2 else if (o == 3) o3 else 0
  pure def units(o: int): int = if (o == 3) 2 else 1
  val used: int = o1 + o2 + 2 * o3
  val stored: bool = has(entry) == 1
  def phase(c: int): int = if (c == 1) p1 else p2
  def fresh(c: int): int = if (c == 1) f1 else f2
  def held(c: int): int = if (c == 1) h1 else h2

  action store(e: int, a: int, b: int, d: int): bool = all { entry' = e, o1' = a, o2' = b, o3' = d }
  action keep: bool = all { entry' = entry, o1' = o1, o2' = o2, o3' = o3 }
  action event(name: str, x: int, l: int, n: int): bool = all { op' = name, arg' = x, owner' = l, needless' = n }
  action caller(c: int, p: int, f: int, h: int): bool = all {
    p1' = if (c == 1) p else p1, f1' = if (c == 1) f else f1, h1' = if (c == 1) h else h1,
    p2' = if (c == 2) p else p2, f2' = if (c == 2) f else f2, h2' = if (c == 2) h else h2
  }
  def idle(c: int): bool = phase(c) == 0 or phase(c) >= 5

  action init = all {
    op' = "init", arg' = 0, entry' = 0, o1' = 0, o2' = 0, o3' = 0, owner' = 0,
    p1' = 0, p2' = 0, f1' = 0, f2' = 0, h1' = 0, h2' = 0, needless' = 0
  }

  // The first look. arg c + 10 is a caller with --fresh.
  action hit(c: int): bool = all {
    idle(c), stored, event("hit", c, owner, needless), keep, caller(c, 4, 0, entry)
  }
  action want(c: int, w: int): bool = all {
    idle(c), w == 1 or not(stored), event("want", c + 10 * w, owner, needless), keep, caller(c, 1, w, 0)
  }
  // Has the lock and looks again.
  action share(c: int): bool = all {
    phase(c) == 1, owner == 0, fresh(c) == 0, stored,
    event("share", c, 0, needless), keep, caller(c, 4, 0, entry)
  }
  action begin(c: int): bool = all {
    phase(c) == 1, owner == 0, fresh(c) == 1 or not(stored),
    event("begin", c, c, needless), keep, caller(c, 2, fresh(c), 0)
  }
  // arg c + 10 * the program that the compiler made.
  action compile(c: int, made: int): bool = all {
    phase(c) == 2, event("compile", c + 10 * made, owner, if (fresh(c) == 0 and stored) 1 else needless),
    keep, caller(c, 3, fresh(c), made)
  }
  action broken(c: int): bool = all {
    phase(c) == 2, event("broken", c, 0, needless), keep, caller(c, 5, 0, 0)
  }
  // The caller keeps the program it published. Without room it gives up.
  action publish(c: int, o: int): bool = all {
    phase(c) == 3, held(c) == o, has(o) == 1 or used + units(o) <= 2,
    event("publish", c, 0, needless),
    store(o, if (o == 1) 1 else o1, if (o == 2) 1 else o2, if (o == 3) 1 else o3), caller(c, 4, 0, o)
  }
  action full(c: int, o: int): bool = all {
    phase(c) == 3, held(c) == o, has(o) == 0, used + units(o) > 2,
    event("full", c, 0, needless), keep, caller(c, 6, 0, 0)
  }
  action remove(o: int): bool = all {
    has(o) == 1, not(p1 == 4 and h1 == o), not(p2 == 4 and h2 == o),
    event("remove", o, owner, needless),
    store(entry, if (o == 1) 0 else o1, if (o == 2) 0 else o2, if (o == 3) 0 else o3),
    p1' = p1, p2' = p2, f1' = f1, f2' = f2, h1' = h1, h2' = h2
  }
  // The program ended, or the caller was killed at any point.
  action leave(c: int): bool = all {
    phase(c) >= 1, phase(c) <= 4,
    event("leave", c, if (owner == c) 0 else owner, needless), keep, caller(c, 0, 0, 0)
  }

  action step = any {
    nondet c = Set(1, 2).oneOf()
    hit(c),
    nondet c = Set(1, 2).oneOf()
    nondet w = Set(0, 1).oneOf()
    want(c, w),
    nondet c = Set(1, 2).oneOf()
    share(c),
    nondet c = Set(1, 2).oneOf()
    begin(c),
    nondet c = Set(1, 2).oneOf()
    nondet o = Set(1, 2, 3).oneOf()
    compile(c, o),
    nondet c = Set(1, 2).oneOf()
    broken(c),
    nondet c = Set(1, 2).oneOf()
    nondet o = Set(1, 2, 3).oneOf()
    publish(c, o),
    nondet c = Set(1, 2).oneOf()
    nondet o = Set(1, 2, 3).oneOf()
    full(c, o),
    nondet o = Set(1, 2, 3).oneOf()
    remove(o),
    nondet c = Set(1, 2).oneOf()
    leave(c)
  }

  val safe = and {
    // A running program is in the store, whatever was published or removed meanwhile.
    p1 == 4 implies has(h1) == 1,
    p2 == 4 implies has(h2) == 1,
    used <= 2,
    // One compilation of a key at a time, and only when it is needed.
    not((p1 == 2 or p1 == 3) and (p2 == 2 or p2 == 3)),
    needless == 0
  }
  // Reachability controls: each must be violated.
  val neverShared = not(p1 == 4 and p2 == 4 and h1 == h2)
  val neverOlder = not(p1 == 4 and p2 == 4 and h1 != h2)
  val neverFull = p1 != 6 and p2 != 6
  val neverDangling = entry == 0 or stored
}
