// raven-ir quint-vectors: expected values computed by the IR reference evaluator
// seed 7, 12 vectors per procedure
module corpus_vectors {
  import corpus.* from "./corpus"
  // in_range: vectors 0..7
  run vec_in_range_0 = { assert(
    u_in_range((-32768), (-32767), (-1)) == { ret: false, fault: false }
    and u_in_range((-32767), (-1), 0) == { ret: false, fault: false }
    and u_in_range((-1), 0, 1) == { ret: false, fault: false }
    and u_in_range(0, 1, 2) == { ret: false, fault: false }
    and u_in_range(1, 2, 3) == { ret: false, fault: false }
    and u_in_range(2, 3, 16383) == { ret: false, fault: false }
    and u_in_range(3, 16383, 32766) == { ret: false, fault: false }
    and u_in_range(16383, 32766, 32767) == { ret: false, fault: false }
  ) }
  // in_range: vectors 8..11
  run vec_in_range_1 = { assert(
    u_in_range(32766, 32767, 100) == { ret: false, fault: false }
    and u_in_range(32767, 100, 255) == { ret: false, fault: false }
    and u_in_range(100, 255, 256) == { ret: false, fault: false }
    and u_in_range(255, 256, (-32768)) == { ret: false, fault: false }
  ) }
  // differs: vectors 0..7
  run vec_differs_0 = { assert(
    differs(true, false) == { ret: true, fault: false }
    and differs(true, false) == { ret: true, fault: false }
    and differs(true, false) == { ret: true, fault: false }
    and differs(true, false) == { ret: true, fault: false }
    and differs(false, true) == { ret: true, fault: false }
    and differs(false, true) == { ret: true, fault: false }
    and differs(false, true) == { ret: true, fault: false }
    and differs(false, true) == { ret: true, fault: false }
  ) }
  // differs: vectors 8..11
  run vec_differs_1 = { assert(
    differs(true, false) == { ret: true, fault: false }
    and differs(true, true) == { ret: false, fault: false }
    and differs(true, true) == { ret: false, fault: false }
    and differs(false, true) == { ret: true, fault: false }
  ) }
  // majority: vectors 0..7
  run vec_majority_0 = { assert(
    majority(false, false, false) == { ret: false, fault: false }
    and majority(false, false, false) == { ret: false, fault: false }
    and majority(false, false, false) == { ret: false, fault: false }
    and majority(true, false, false) == { ret: false, fault: false }
    and majority(false, true, true) == { ret: true, fault: false }
    and majority(true, false, false) == { ret: false, fault: false }
    and majority(true, false, true) == { ret: true, fault: false }
    and majority(true, true, true) == { ret: true, fault: false }
  ) }
  // majority: vectors 8..11
  run vec_majority_1 = { assert(
    majority(false, false, false) == { ret: false, fault: false }
    and majority(true, true, false) == { ret: true, fault: false }
    and majority(false, false, true) == { ret: false, fault: false }
    and majority(false, true, false) == { ret: false, fault: false }
  ) }
  // negate: vectors 0..7
  run vec_negate_0 = { assert(
    negate(true) == { ret: false, fault: false }
    and negate(true) == { ret: false, fault: false }
    and negate(true) == { ret: false, fault: false }
    and negate(false) == { ret: true, fault: false }
    and negate(true) == { ret: false, fault: false }
    and negate(false) == { ret: true, fault: false }
    and negate(false) == { ret: true, fault: false }
    and negate(true) == { ret: false, fault: false }
  ) }
  // negate: vectors 8..11
  run vec_negate_1 = { assert(
    negate(false) == { ret: true, fault: false }
    and negate(false) == { ret: true, fault: false }
    and negate(true) == { ret: false, fault: false }
    and negate(false) == { ret: true, fault: false }
  ) }
  // pick: vectors 0..7
  run vec_pick_0 = { assert(
    pick(false, 1, 2) == { ret: 2, fault: false }
    and pick(false, 2, 3) == { ret: 3, fault: false }
    and pick(true, 3, 127) == { ret: 3, fault: false }
    and pick(true, 127, 254) == { ret: 127, fault: false }
    and pick(true, 254, 255) == { ret: 254, fault: false }
    and pick(true, 255, 100) == { ret: 255, fault: false }
    and pick(true, 100, 0) == { ret: 100, fault: false }
    and pick(false, 0, 1) == { ret: 1, fault: false }
  ) }
  // pick: vectors 8..11
  run vec_pick_1 = { assert(
    pick(false, 1, 2) == { ret: 2, fault: false }
    and pick(true, 2, 3) == { ret: 2, fault: false }
    and pick(true, 3, 127) == { ret: 3, fault: false }
    and pick(false, 127, 254) == { ret: 254, fault: false }
  ) }
  // grade: vectors 0..7
  run vec_grade_0 = { assert(
    grade(0) == { ret: 0, fault: false }
    and grade(1) == { ret: 0, fault: false }
    and grade(2) == { ret: 0, fault: false }
    and grade(3) == { ret: 0, fault: false }
    and grade(127) == { ret: 4, fault: false }
    and grade(254) == { ret: 4, fault: false }
    and grade(255) == { ret: 4, fault: false }
    and grade(100) == { ret: 4, fault: false }
  ) }
  // grade: vectors 8..11
  run vec_grade_1 = { assert(
    grade(0) == { ret: 0, fault: false }
    and grade(1) == { ret: 0, fault: false }
    and grade(2) == { ret: 0, fault: false }
    and grade(3) == { ret: 0, fault: false }
  ) }
  // guarded_div: vectors 0..7
  run vec_guarded_div_0 = { assert(
    guarded_div(0, 1) == { ret: false, fault: false }
    and guarded_div(1, 2) == { ret: false, fault: false }
    and guarded_div(2, 3) == { ret: false, fault: false }
    and guarded_div(3, 32767) == { ret: false, fault: false }
    and guarded_div(32767, 65534) == { ret: false, fault: false }
    and guarded_div(65534, 65535) == { ret: false, fault: false }
    and guarded_div(65535, 100) == { ret: true, fault: false }
    and guarded_div(100, 255) == { ret: false, fault: false }
  ) }
  // guarded_div: vectors 8..11
  run vec_guarded_div_1 = { assert(
    guarded_div(255, 256) == { ret: false, fault: false }
    and guarded_div(256, 0) == { ret: false, fault: false }
    and guarded_div(0, 1) == { ret: false, fault: false }
    and guarded_div(1, 2) == { ret: false, fault: false }
  ) }
  // 84 vectors, 0 expected faults
}
