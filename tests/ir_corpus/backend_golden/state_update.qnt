// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: tests/ir_corpus/valid/state_update.odin
// source-file: state_update.odin sha256=a5ea6190852495c37e6d15d0845361c89923f3ac559095716d8862797a372dce
// overflow-default: wrap
// body-sha256: cba3e80fc5c23456b9c6673e5cd75d0e7ef4d1e674a986af4961b853988d86fc
module corpus {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  pure def wrap_modulo(x: int, modulus: int): int = if (x % modulus < 0) x % modulus + modulus else x % modulus
  pure def wrap_u16(x: int): int = wrap_modulo(x, 65536)
  pure def enum_value_Dir(x: Dir): int = match x { | Dir_Up => 0 | Dir_Down => 1 }
  
  // state_update.odin:7:1
  type Dir = Dir_Up | Dir_Down
  // state_update.odin:12:1
  type Counter = { n: int, hits: int, dir: Dir }
  
  // state_update.odin:18:1
  pure def reset(state_in: Counter): { st: Counter, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false }
    val f1 = { ...f0, st: { n: 0, hits: 0, dir: Dir_Up } }
    { st: if (f1.fault) state_in else f1.st, fault: f1.fault }
  }
  
  // state_update.odin:22:1
  pure def flip(state_in: Counter): { st: Counter, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false }
    val t1 = enum_value_Dir(f0.st.dir)
    val f2 = if (t1 == 0) {
      val f3 = { ...f0, st: { ...f0.st, dir: Dir_Down } }
      f3
    } else if (t1 == 1) {
      val f4 = { ...f0, st: { ...f0.st, dir: Dir_Up } }
      f4
    } else {
      f0
    }
    { st: if (f2.fault) state_in else f2.st, fault: f2.fault }
  }
  
  // state_update.odin:31:1
  pure def bump(state_in: Counter, by: int): { st: Counter, ret: int, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: 0 }
    val f1 = if ((f0.st.dir == Dir_Up)) {
      val t2 = (f0.st.n + by)
      val f3 = { ...f0, st: { ...f0.st, n: wrap_u16(t2) } }
      f3
    } else {
      val t4 = (f0.st.n - by)
      val f5 = { ...f0, st: { ...f0.st, n: wrap_u16(t4) } }
      f5
    }
    val t6 = (f1.st.hits + 1)
    val f7 = { ...f1, st: { ...f1.st, hits: wrap_u16(t6) } }
    val f8 = { ...f7, ret: f7.st.n, done: true }
    { st: if (f8.fault) state_in else f8.st, ret: f8.ret, fault: f8.fault }
  }
  
  // state_update.odin:41:1
  pure def double_bump(state_in: Counter, by: int): { st: Counter, ret: int, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: 0, l1_first: 0, l2_second: 0 }
    val t1 = bump(f0.st, by)
    val f2 = if (t1.fault) { ...f0, done: true, fault: true } else { ...f0, st: t1.st, l1_first: t1.ret }
    val f3 = if (f2.done) f2 else {
      val f4 = { ...f2, l2_second: 0 }
      f4
    }
    val f5 = if (f3.done) f3 else {
      val t6 = bump(f3.st, f3.l1_first)
      val f7 = if (t6.fault) { ...f3, done: true, fault: true } else { ...f3, st: t6.st, l2_second: t6.ret }
      f7
    }
    val f8 = if (f5.done) f5 else {
      val t9 = flip(f5.st)
      val f10 = if (t9.fault) { ...f5, done: true, fault: true } else { ...f5, st: t9.st }
      f10
    }
    val f11 = if (f8.done) f8 else {
      val f12 = { ...f8, ret: f8.l2_second, done: true }
      f12
    }
    { st: if (f11.fault) state_in else f11.st, ret: f11.ret, fault: f11.fault }
  }
  
  // state_update.odin:49:1
  pure def bump_and_report(state_in: Counter): { st: Counter, ret: int, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: 0, l0__ret: 0 }
    val t1 = bump(f0.st, 1)
    val f2 = if (t1.fault) { ...f0, done: true, fault: true } else { ...f0, st: t1.st, l0__ret: t1.ret }
    val f3 = if (f2.done) f2 else {
      val f4 = { ...f2, ret: f2.l0__ret, done: true }
      f4
    }
    { st: if (f3.fault) state_in else f3.st, ret: f3.ret, fault: f3.fault }
  }
  
  // state_update.odin:53:1
  pure def snapshot_hits(state_in: Counter): { st: Counter, ret: int, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: 0, l0_before: { n: 0, hits: 0, dir: Dir_Up } }
    val f1 = { ...f0, l0_before: f0.st }
    val f2 = { ...f1, st: { ...f1.st, hits: 0 } }
    val f3 = { ...f2, ret: f2.l0_before.hits, done: true }
    { st: if (f3.fault) state_in else f3.st, ret: f3.ret, fault: f3.fault }
  }
  
  // state_update.odin:59:1
  pure def peek(state_in: Counter): { st: Counter, ret: int, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: 0 }
    val f1 = { ...f0, ret: f0.st.n, done: true }
    { st: if (f1.fault) state_in else f1.st, ret: f1.ret, fault: f1.fault }
  }
  
}
