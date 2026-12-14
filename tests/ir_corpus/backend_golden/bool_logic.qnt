// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: tests/ir_corpus/valid/bool_logic.odin
// source-file: bool_logic.odin sha256=23cd317d9e420b5be526a637670e7be0cbea97dd3ee0417829e66e042a4d5568
// overflow-default: wrap
// body-sha256: 474e66de1201c614e3b669fb5592177a4b35a2ebe1cddbf13ce3a99ec44ca564
module corpus {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  pure def div_trunc(a: int, b: int): int = if (b == 0) 0 else a / b
  
  
  // bool_logic.odin:5:1
  pure def u_in_range(x: int, lo: int, hi: int): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val f1 = { ...f0, ret: ((x >= lo) and (x <= hi)), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // bool_logic.odin:9:1
  pure def differs(a: bool, b: bool): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val f1 = { ...f0, ret: (a != b), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // bool_logic.odin:13:1
  pure def majority(a: bool, b: bool, c: bool): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val f1 = { ...f0, ret: (((a and b) or (b and c)) or (a and c)), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // bool_logic.odin:17:1
  pure def negate(a: bool): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val f1 = { ...f0, ret: not(a), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // bool_logic.odin:21:1
  pure def pick(c: bool, a: int, b: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val f1 = if (c) {
      val f2 = { ...f0, ret: a, done: true }
      f2
    } else {
      val f3 = { ...f0, ret: b, done: true }
      f3
    }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // bool_logic.odin:29:1
  pure def grade(score: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0 }
    val f1 = if ((score >= 90)) {
      val f2 = { ...f0, ret: 4, done: true }
      f2
    } else {
      val f3 = if ((score >= 75)) {
        val f4 = { ...f0, ret: 3, done: true }
        f4
      } else {
        val f5 = if ((score >= 50)) {
          val f6 = { ...f0, ret: 2, done: true }
          f6
        } else {
          f0
        }
        f5
      }
      f3
    }
    val f7 = if (f1.done) f1 else {
      val f8 = { ...f1, ret: 0, done: true }
      f8
    }
    { ret: f7.ret, fault: f7.fault }
  }
  
  // bool_logic.odin:40:1
  pure def guarded_div(a: int, b: int): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val e2 = (b == 0)
    val e3 = ((b != 0) and e2)
    val f1 = if (e3) { ...f0, done: true, fault: true } else { ...f0, ret: ((b != 0) and (div_trunc(a, b) >= 2)), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
}
