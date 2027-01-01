// One record of the shared store that was unused for long, a run that prunes and a run that uses it.
// Both work under the store lock (reuse/store.odin). `locked` is false in the mutant only.
module shared_prune {
  var op: str
  // 0 free, 1 held by the pruner, 2 held by the user.
  var lock: int
  // The record is there; it was stored or used in the last 7 days.
  var there: bool
  var live: bool
  // Pruner: 0 idle, 1 has the lock, 2 has chosen the record. User: 0 idle, 1 has the lock, 2 reuses, 3 runs, 4 has the lock to publish.
  var pruner: int
  var user: int
  // The pruner removed a record that was live at that moment.
  var lost: bool

  val locked = true

  action become(name: str, l: int, t: bool, v: bool, p: int, u: int, x: bool): bool = all {
    op' = name, lock' = l, there' = t, live' = v, pruner' = p, user' = u, lost' = x
  }
  val free: bool = lock == 0 or not(locked)

  action init = become("init", 0, true, false, 0, 0, false)
  action prune_lock = all { pruner == 0, free, become("prune_lock", 1, there, live, 1, user, lost) }
  // Reads the directory and the times.
  action prune_choose = all { pruner == 1, become("prune_choose", if (there and not(live)) lock else 0, there, live, if (there and not(live)) 2 else 0, user, lost) }
  action prune_remove = all { pruner == 2, become("prune_remove", 0, false, false, 0, user, lost or (there and live)) }
  action use_lock = all { user == 0, free, become("use_lock", 2, there, live, pruner, 1, lost) }
  // Looks the record up and touches it in one hold of the lock.
  action use_lookup = all { user == 1, become("use_lookup", 0, there, there, pruner, if (there) 2 else 3, lost) }
  action publish_lock = all { user == 3, free, become("publish_lock", 2, there, live, pruner, 4, lost) }
  action publish = all { user == 4, become("publish", 0, true, true, pruner, 0, lost) }
  action done = all { user == 2, become("done", lock, there, live, pruner, 0, lost) }
  // Time passes: 7 days without a use.
  action age = all { there, live, user == 0, become("age", lock, there, false, pruner, user, lost) }

  action step = any { prune_lock, prune_choose, prune_remove, use_lock, use_lookup, publish_lock, publish, done, age }

  // No live record is removed, and the record a run reuses stays while the run lasts.
  val safe = and { not(lost), user == 2 implies there }
  val neverPruned = not(op == "prune_remove")
  val neverRepublished = not(op == "publish")
}
