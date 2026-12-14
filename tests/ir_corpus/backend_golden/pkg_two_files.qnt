// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: tests/ir_corpus/valid/pkg_two_files
// source-file: logic.odin sha256=6cf5a6c11c8f71a0a5b87de5bd04157248f7a977a60d17defb813f16b187146b
// source-file: types.odin sha256=c277c670bbcc7ca758b6627bb84c4aed4281048ad7b5acc8fd44fe939f472ce3
// overflow-default: wrap
// body-sha256: ce04036f76b7f4af32177433cce26e26aabd18e32872567cbc6045b064e0c3f6
module corpus {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  pure def wrap_modulo(x: int, modulus: int): int = if (x % modulus < 0) x % modulus + modulus else x % modulus
  pure def wrap_u8(x: int): int = wrap_modulo(x, 256)
  
  // types.odin:5:1
  type Phase = Phase_Idle | Phase_Busy | Phase_Done
  // types.odin:11:1
  type Job = { phase: Phase, left: int }
  
  // logic.odin:3:1
  pure def start(state_in: Job, work: int): { st: Job, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false }
    val f1 = if (((f0.st.phase == Phase_Idle) and (work > 0))) {
      val f2 = { ...f0, st: { ...f0.st, phase: Phase_Busy } }
      val f3 = { ...f2, st: { ...f2.st, left: work } }
      f3
    } else {
      f0
    }
    { st: if (f1.fault) state_in else f1.st, fault: f1.fault }
  }
  
  // logic.odin:10:1
  pure def tick(state_in: Job): { st: Job, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false }
    val f1 = if ((f0.st.phase != Phase_Busy)) {
      val f2 = { ...f0, ret: false, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val t4 = (f1.st.left - 1)
      val f5 = { ...f1, st: { ...f1.st, left: wrap_u8(t4) } }
      f5
    }
    val f6 = if (f3.done) f3 else {
      val f7 = if ((f3.st.left == 0)) {
        val f8 = { ...f3, st: { ...f3.st, phase: Phase_Done } }
        f8
      } else {
        f3
      }
      f7
    }
    val f9 = if (f6.done) f6 else {
      val f10 = { ...f6, ret: true, done: true }
      f10
    }
    { st: if (f9.fault) state_in else f9.st, ret: f9.ret, fault: f9.fault }
  }
  
  // logic.odin:21:1
  pure def finished(j: Job): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val f1 = { ...f0, ret: (j.phase == Phase_Done), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
}
