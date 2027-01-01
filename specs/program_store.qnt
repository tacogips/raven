// Two callers of `raven builds odin` for one key (reuse/program.odin).
// Programs 1 and 2 take one unit of the store, program 3 takes two; the store holds two units.
// A driver runs one procedure for `hit` and `want`, one for `share` and `list`, and one for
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
  // Per caller: 0 idle, 1 wants to compile, 2 compiling, 3 compiled, 4 running, 5 failed,
  // 6 running its own program unshared because the store had no room, 7 listed work/ under the store lock.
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
  // 1 while the builder of another key has a directory in work/. It removes it without the store lock.
  var other: int
  // 1 if the listing of phase 7 names that directory.
  var seen: int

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
  def idle(c: int): bool = phase(c) == 0 or phase(c) == 5
  val scanning: bool = p1 == 7 or p2 == 7
  action others(o: int, s: int): bool = all { other' = o, seen' = s }
  action same: bool = others(other, seen)

  action init = all {
    op' = "init", arg' = 0, entry' = 0, o1' = 0, o2' = 0, o3' = 0, owner' = 0,
    p1' = 0, p2' = 0, f1' = 0, f2' = 0, h1' = 0, h2' = 0, needless' = 0, other' = 0, seen' = 0
  }

  // The first look. arg c + 10 is a caller with --fresh.
  action hit(c: int): bool = all {
    idle(c), stored, event("hit", c, owner, needless), keep, caller(c, 4, 0, entry), same
  }
  action want(c: int, w: int): bool = all {
    idle(c), w == 1 or not(stored), event("want", c + 10 * w, owner, needless), keep, caller(c, 1, w, 0), same
  }
  // Has the lock and looks again.
  action share(c: int): bool = all {
    phase(c) == 1, owner == 0, fresh(c) == 0, stored,
    event("share", c, 0, needless), keep, caller(c, 4, 0, entry), same
  }
  // Takes the store lock and lists work/.
  action list(c: int): bool = all {
    phase(c) == 1, owner == 0, fresh(c) == 1 or not(stored),
    not(scanning), event("list", c, c, needless), keep, caller(c, 7, fresh(c), 0), others(other, other)
  }
  // Judges each listed name. One that is gone by now is no error.
  action begin(c: int): bool = all {
    phase(c) == 7, event("begin", c, c, needless), keep, caller(c, 2, fresh(c), 0), others(other, 0)
  }
  action arrive: bool = all {
    other == 0, not(scanning), event("arrive", 0, owner, needless), keep, caller(1, p1, f1, h1), others(1, seen)
  }
  action vanish: bool = all {
    other == 1, event("vanish", 0, owner, needless), keep, caller(1, p1, f1, h1), others(0, seen)
  }
  // arg c + 10 * the program that the compiler made.
  action compile(c: int, made: int): bool = all {
    phase(c) == 2, event("compile", c + 10 * made, owner, if (fresh(c) == 0 and stored) 1 else needless),
    keep, caller(c, 3, fresh(c), made), same
  }
  action broken(c: int): bool = all {
    phase(c) == 2, event("broken", c, 0, needless), keep, caller(c, 5, 0, 0), same
  }
  // The caller keeps the program it published. Without room it runs its own copy.
  action publish(c: int, o: int): bool = all {
    phase(c) == 3, not(scanning), held(c) == o, has(o) == 1 or used + units(o) <= 2,
    event("publish", c, 0, needless),
    store(o, if (o == 1) 1 else o1, if (o == 2) 1 else o2, if (o == 3) 1 else o3), caller(c, 4, 0, o), same
  }
  action full(c: int, o: int): bool = all {
    phase(c) == 3, not(scanning), held(c) == o, has(o) == 0, used + units(o) > 2,
    event("full", c, 0, needless), keep, caller(c, 6, 0, o), same
  }
  action remove(o: int): bool = all {
    has(o) == 1, not(scanning), not(p1 == 4 and h1 == o), not(p2 == 4 and h2 == o),
    event("remove", o, owner, needless),
    store(entry, if (o == 1) 0 else o1, if (o == 2) 0 else o2, if (o == 3) 0 else o3),
    p1' = p1, p2' = p2, f1' = f1, f2' = f2, h1' = h1, h2' = h2, same
  }
  // The program ended, or the caller was killed at any point.
  action leave(c: int): bool = all {
    phase(c) >= 1, phase(c) != 5,
    event("leave", c, if (owner == c) 0 else owner, needless), keep, caller(c, 0, 0, 0),
    others(other, if (phase(c) == 7) 0 else seen)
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
    list(c),
    nondet c = Set(1, 2).oneOf()
    begin(c),
    arrive,
    vanish,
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
    not((p1 == 2 or p1 == 3 or p1 == 7) and (p2 == 2 or p2 == 3 or p2 == 7)),
    needless == 0
  }
  // Reachability controls: each must be violated.
  val neverShared = not(p1 == 4 and p2 == 4 and h1 == h2)
  val neverOlder = not(p1 == 4 and p2 == 4 and h1 != h2)
  val neverFull = p1 != 6 and p2 != 6
  // The listing named a directory that is gone before it is judged.
  val neverVanished = not(scanning and seen == 1 and other == 0)
  val neverDangling = entry == 0 or stored

  run freshPublishTest = init.then(want(1, 1)).then(list(1)).then(begin(1))
    .then(compile(1, 1)).then(publish(1, 1)).expect(p1 == 4 and entry == 1)

  run vanishedWorkTest = init.then(want(1, 0)).then(arrive).then(list(1))
    .then(vanish).expect(not(neverVanished)).then(begin(1))
    .then(compile(1, 1)).then(publish(1, 1)).expect(p1 == 4 and entry == 1)
}
