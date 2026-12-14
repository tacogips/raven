// raven-ir quint-vectors: expected values computed by the IR reference evaluator
// seed 7, 12 vectors per procedure
module corpus_vectors {
  import corpus.* from "./corpus"
  // reset: vectors 0..7
  run vec_reset_0 = { assert(
    reset({ n: 32767, hits: 1, dir: Dir_Up }) == { st: { n: 0, hits: 0, dir: Dir_Up }, fault: false }
    and reset({ n: 65534, hits: 2, dir: Dir_Up }) == { st: { n: 0, hits: 0, dir: Dir_Up }, fault: false }
    and reset({ n: 65535, hits: 3, dir: Dir_Down }) == { st: { n: 0, hits: 0, dir: Dir_Up }, fault: false }
    and reset({ n: 100, hits: 32767, dir: Dir_Up }) == { st: { n: 0, hits: 0, dir: Dir_Up }, fault: false }
    and reset({ n: 255, hits: 65534, dir: Dir_Up }) == { st: { n: 0, hits: 0, dir: Dir_Up }, fault: false }
    and reset({ n: 256, hits: 65535, dir: Dir_Down }) == { st: { n: 0, hits: 0, dir: Dir_Up }, fault: false }
    and reset({ n: 0, hits: 100, dir: Dir_Up }) == { st: { n: 0, hits: 0, dir: Dir_Up }, fault: false }
    and reset({ n: 1, hits: 255, dir: Dir_Down }) == { st: { n: 0, hits: 0, dir: Dir_Up }, fault: false }
  ) }
  // reset: vectors 8..11
  run vec_reset_1 = { assert(
    reset({ n: 2, hits: 256, dir: Dir_Down }) == { st: { n: 0, hits: 0, dir: Dir_Up }, fault: false }
    and reset({ n: 3, hits: 0, dir: Dir_Down }) == { st: { n: 0, hits: 0, dir: Dir_Up }, fault: false }
    and reset({ n: 32767, hits: 1, dir: Dir_Down }) == { st: { n: 0, hits: 0, dir: Dir_Up }, fault: false }
    and reset({ n: 65534, hits: 2, dir: Dir_Down }) == { st: { n: 0, hits: 0, dir: Dir_Up }, fault: false }
  ) }
  // flip: vectors 0..7
  run vec_flip_0 = { assert(
    flip({ n: 32767, hits: 1, dir: Dir_Up }) == { st: { n: 32767, hits: 1, dir: Dir_Down }, fault: false }
    and flip({ n: 65534, hits: 2, dir: Dir_Down }) == { st: { n: 65534, hits: 2, dir: Dir_Up }, fault: false }
    and flip({ n: 65535, hits: 3, dir: Dir_Up }) == { st: { n: 65535, hits: 3, dir: Dir_Down }, fault: false }
    and flip({ n: 100, hits: 32767, dir: Dir_Down }) == { st: { n: 100, hits: 32767, dir: Dir_Up }, fault: false }
    and flip({ n: 255, hits: 65534, dir: Dir_Down }) == { st: { n: 255, hits: 65534, dir: Dir_Up }, fault: false }
    and flip({ n: 256, hits: 65535, dir: Dir_Up }) == { st: { n: 256, hits: 65535, dir: Dir_Down }, fault: false }
    and flip({ n: 0, hits: 100, dir: Dir_Up }) == { st: { n: 0, hits: 100, dir: Dir_Down }, fault: false }
    and flip({ n: 1, hits: 255, dir: Dir_Up }) == { st: { n: 1, hits: 255, dir: Dir_Down }, fault: false }
  ) }
  // flip: vectors 8..11
  run vec_flip_1 = { assert(
    flip({ n: 2, hits: 256, dir: Dir_Up }) == { st: { n: 2, hits: 256, dir: Dir_Down }, fault: false }
    and flip({ n: 3, hits: 0, dir: Dir_Up }) == { st: { n: 3, hits: 0, dir: Dir_Down }, fault: false }
    and flip({ n: 32767, hits: 1, dir: Dir_Down }) == { st: { n: 32767, hits: 1, dir: Dir_Up }, fault: false }
    and flip({ n: 65534, hits: 2, dir: Dir_Down }) == { st: { n: 65534, hits: 2, dir: Dir_Up }, fault: false }
  ) }
  // bump: vectors 0..7
  run vec_bump_0 = { assert(
    bump({ n: 32767, hits: 1, dir: Dir_Up }, 0) == { st: { n: 32767, hits: 2, dir: Dir_Up }, ret: 32767, fault: false }
    and bump({ n: 65534, hits: 2, dir: Dir_Down }, 1) == { st: { n: 65533, hits: 3, dir: Dir_Down }, ret: 65533, fault: false }
    and bump({ n: 65535, hits: 3, dir: Dir_Up }, 2) == { st: { n: 1, hits: 4, dir: Dir_Up }, ret: 1, fault: false }
    and bump({ n: 100, hits: 32767, dir: Dir_Down }, 3) == { st: { n: 97, hits: 32768, dir: Dir_Down }, ret: 97, fault: false }
    and bump({ n: 255, hits: 65534, dir: Dir_Down }, 32767) == { st: { n: 33024, hits: 65535, dir: Dir_Down }, ret: 33024, fault: false }
    and bump({ n: 256, hits: 65535, dir: Dir_Up }, 65534) == { st: { n: 254, hits: 0, dir: Dir_Up }, ret: 254, fault: false }
    and bump({ n: 0, hits: 100, dir: Dir_Up }, 65535) == { st: { n: 65535, hits: 101, dir: Dir_Up }, ret: 65535, fault: false }
    and bump({ n: 1, hits: 255, dir: Dir_Up }, 100) == { st: { n: 101, hits: 256, dir: Dir_Up }, ret: 101, fault: false }
  ) }
  // bump: vectors 8..11
  run vec_bump_1 = { assert(
    bump({ n: 2, hits: 256, dir: Dir_Up }, 255) == { st: { n: 257, hits: 257, dir: Dir_Up }, ret: 257, fault: false }
    and bump({ n: 3, hits: 0, dir: Dir_Up }, 256) == { st: { n: 259, hits: 1, dir: Dir_Up }, ret: 259, fault: false }
    and bump({ n: 32767, hits: 1, dir: Dir_Down }, 0) == { st: { n: 32767, hits: 2, dir: Dir_Down }, ret: 32767, fault: false }
    and bump({ n: 65534, hits: 2, dir: Dir_Down }, 1) == { st: { n: 65533, hits: 3, dir: Dir_Down }, ret: 65533, fault: false }
  ) }
  // double_bump: vectors 0..7
  run vec_double_bump_0 = { assert(
    double_bump({ n: 32767, hits: 1, dir: Dir_Up }, 0) == { st: { n: 65534, hits: 3, dir: Dir_Down }, ret: 65534, fault: false }
    and double_bump({ n: 65534, hits: 2, dir: Dir_Up }, 1) == { st: { n: 65534, hits: 4, dir: Dir_Down }, ret: 65534, fault: false }
    and double_bump({ n: 65535, hits: 3, dir: Dir_Up }, 2) == { st: { n: 2, hits: 5, dir: Dir_Down }, ret: 2, fault: false }
    and double_bump({ n: 100, hits: 32767, dir: Dir_Up }, 3) == { st: { n: 206, hits: 32769, dir: Dir_Down }, ret: 206, fault: false }
    and double_bump({ n: 255, hits: 65534, dir: Dir_Up }, 32767) == { st: { n: 508, hits: 0, dir: Dir_Down }, ret: 508, fault: false }
    and double_bump({ n: 256, hits: 65535, dir: Dir_Down }, 65534) == { st: { n: 0, hits: 1, dir: Dir_Up }, ret: 0, fault: false }
    and double_bump({ n: 0, hits: 100, dir: Dir_Down }, 65535) == { st: { n: 0, hits: 102, dir: Dir_Up }, ret: 0, fault: false }
    and double_bump({ n: 1, hits: 255, dir: Dir_Up }, 100) == { st: { n: 202, hits: 257, dir: Dir_Down }, ret: 202, fault: false }
  ) }
  // double_bump: vectors 8..11
  run vec_double_bump_1 = { assert(
    double_bump({ n: 2, hits: 256, dir: Dir_Down }, 255) == { st: { n: 0, hits: 258, dir: Dir_Up }, ret: 0, fault: false }
    and double_bump({ n: 3, hits: 0, dir: Dir_Up }, 256) == { st: { n: 518, hits: 2, dir: Dir_Down }, ret: 518, fault: false }
    and double_bump({ n: 32767, hits: 1, dir: Dir_Down }, 0) == { st: { n: 0, hits: 3, dir: Dir_Up }, ret: 0, fault: false }
    and double_bump({ n: 65534, hits: 2, dir: Dir_Down }, 1) == { st: { n: 0, hits: 4, dir: Dir_Up }, ret: 0, fault: false }
  ) }
  // bump_and_report: vectors 0..7
  run vec_bump_and_report_0 = { assert(
    bump_and_report({ n: 32767, hits: 1, dir: Dir_Up }) == { st: { n: 32768, hits: 2, dir: Dir_Up }, ret: 32768, fault: false }
    and bump_and_report({ n: 65534, hits: 2, dir: Dir_Down }) == { st: { n: 65533, hits: 3, dir: Dir_Down }, ret: 65533, fault: false }
    and bump_and_report({ n: 65535, hits: 3, dir: Dir_Up }) == { st: { n: 0, hits: 4, dir: Dir_Up }, ret: 0, fault: false }
    and bump_and_report({ n: 100, hits: 32767, dir: Dir_Up }) == { st: { n: 101, hits: 32768, dir: Dir_Up }, ret: 101, fault: false }
    and bump_and_report({ n: 255, hits: 65534, dir: Dir_Down }) == { st: { n: 254, hits: 65535, dir: Dir_Down }, ret: 254, fault: false }
    and bump_and_report({ n: 256, hits: 65535, dir: Dir_Down }) == { st: { n: 255, hits: 0, dir: Dir_Down }, ret: 255, fault: false }
    and bump_and_report({ n: 0, hits: 100, dir: Dir_Down }) == { st: { n: 65535, hits: 101, dir: Dir_Down }, ret: 65535, fault: false }
    and bump_and_report({ n: 1, hits: 255, dir: Dir_Down }) == { st: { n: 0, hits: 256, dir: Dir_Down }, ret: 0, fault: false }
  ) }
  // bump_and_report: vectors 8..11
  run vec_bump_and_report_1 = { assert(
    bump_and_report({ n: 2, hits: 256, dir: Dir_Up }) == { st: { n: 3, hits: 257, dir: Dir_Up }, ret: 3, fault: false }
    and bump_and_report({ n: 3, hits: 0, dir: Dir_Down }) == { st: { n: 2, hits: 1, dir: Dir_Down }, ret: 2, fault: false }
    and bump_and_report({ n: 32767, hits: 1, dir: Dir_Down }) == { st: { n: 32766, hits: 2, dir: Dir_Down }, ret: 32766, fault: false }
    and bump_and_report({ n: 65534, hits: 2, dir: Dir_Down }) == { st: { n: 65533, hits: 3, dir: Dir_Down }, ret: 65533, fault: false }
  ) }
  // snapshot_hits: vectors 0..7
  run vec_snapshot_hits_0 = { assert(
    snapshot_hits({ n: 32767, hits: 1, dir: Dir_Up }) == { st: { n: 32767, hits: 0, dir: Dir_Up }, ret: 1, fault: false }
    and snapshot_hits({ n: 65534, hits: 2, dir: Dir_Down }) == { st: { n: 65534, hits: 0, dir: Dir_Down }, ret: 2, fault: false }
    and snapshot_hits({ n: 65535, hits: 3, dir: Dir_Up }) == { st: { n: 65535, hits: 0, dir: Dir_Up }, ret: 3, fault: false }
    and snapshot_hits({ n: 100, hits: 32767, dir: Dir_Up }) == { st: { n: 100, hits: 0, dir: Dir_Up }, ret: 32767, fault: false }
    and snapshot_hits({ n: 255, hits: 65534, dir: Dir_Up }) == { st: { n: 255, hits: 0, dir: Dir_Up }, ret: 65534, fault: false }
    and snapshot_hits({ n: 256, hits: 65535, dir: Dir_Down }) == { st: { n: 256, hits: 0, dir: Dir_Down }, ret: 65535, fault: false }
    and snapshot_hits({ n: 0, hits: 100, dir: Dir_Up }) == { st: { n: 0, hits: 0, dir: Dir_Up }, ret: 100, fault: false }
    and snapshot_hits({ n: 1, hits: 255, dir: Dir_Down }) == { st: { n: 1, hits: 0, dir: Dir_Down }, ret: 255, fault: false }
  ) }
  // snapshot_hits: vectors 8..11
  run vec_snapshot_hits_1 = { assert(
    snapshot_hits({ n: 2, hits: 256, dir: Dir_Down }) == { st: { n: 2, hits: 0, dir: Dir_Down }, ret: 256, fault: false }
    and snapshot_hits({ n: 3, hits: 0, dir: Dir_Up }) == { st: { n: 3, hits: 0, dir: Dir_Up }, ret: 0, fault: false }
    and snapshot_hits({ n: 32767, hits: 1, dir: Dir_Down }) == { st: { n: 32767, hits: 0, dir: Dir_Down }, ret: 1, fault: false }
    and snapshot_hits({ n: 65534, hits: 2, dir: Dir_Down }) == { st: { n: 65534, hits: 0, dir: Dir_Down }, ret: 2, fault: false }
  ) }
  // peek: vectors 0..7
  run vec_peek_0 = { assert(
    peek({ n: 32767, hits: 1, dir: Dir_Up }) == { st: { n: 32767, hits: 1, dir: Dir_Up }, ret: 32767, fault: false }
    and peek({ n: 65534, hits: 2, dir: Dir_Down }) == { st: { n: 65534, hits: 2, dir: Dir_Down }, ret: 65534, fault: false }
    and peek({ n: 65535, hits: 3, dir: Dir_Up }) == { st: { n: 65535, hits: 3, dir: Dir_Up }, ret: 65535, fault: false }
    and peek({ n: 100, hits: 32767, dir: Dir_Down }) == { st: { n: 100, hits: 32767, dir: Dir_Down }, ret: 100, fault: false }
    and peek({ n: 255, hits: 65534, dir: Dir_Down }) == { st: { n: 255, hits: 65534, dir: Dir_Down }, ret: 255, fault: false }
    and peek({ n: 256, hits: 65535, dir: Dir_Up }) == { st: { n: 256, hits: 65535, dir: Dir_Up }, ret: 256, fault: false }
    and peek({ n: 0, hits: 100, dir: Dir_Up }) == { st: { n: 0, hits: 100, dir: Dir_Up }, ret: 0, fault: false }
    and peek({ n: 1, hits: 255, dir: Dir_Up }) == { st: { n: 1, hits: 255, dir: Dir_Up }, ret: 1, fault: false }
  ) }
  // peek: vectors 8..11
  run vec_peek_1 = { assert(
    peek({ n: 2, hits: 256, dir: Dir_Up }) == { st: { n: 2, hits: 256, dir: Dir_Up }, ret: 2, fault: false }
    and peek({ n: 3, hits: 0, dir: Dir_Up }) == { st: { n: 3, hits: 0, dir: Dir_Up }, ret: 3, fault: false }
    and peek({ n: 32767, hits: 1, dir: Dir_Down }) == { st: { n: 32767, hits: 1, dir: Dir_Down }, ret: 32767, fault: false }
    and peek({ n: 65534, hits: 2, dir: Dir_Down }) == { st: { n: 65534, hits: 2, dir: Dir_Down }, ret: 65534, fault: false }
  ) }
  // 84 vectors, 0 expected faults
}
