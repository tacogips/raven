// raven-ir quint-vectors: expected values computed by the IR reference evaluator
// seed 7, 12 vectors per procedure
module corpus_vectors {
  import corpus.* from "./corpus"
  // start: vectors 0..7
  run vec_start_0 = { assert(
    start({ phase: Phase_Busy, left: 3 }, 0) == { st: { phase: Phase_Busy, left: 3 }, fault: false }
    and start({ phase: Phase_Idle, left: 127 }, 1) == { st: { phase: Phase_Busy, left: 1 }, fault: false }
    and start({ phase: Phase_Busy, left: 254 }, 2) == { st: { phase: Phase_Busy, left: 254 }, fault: false }
    and start({ phase: Phase_Done, left: 255 }, 3) == { st: { phase: Phase_Done, left: 255 }, fault: false }
    and start({ phase: Phase_Done, left: 100 }, 127) == { st: { phase: Phase_Done, left: 100 }, fault: false }
    and start({ phase: Phase_Done, left: 0 }, 254) == { st: { phase: Phase_Done, left: 0 }, fault: false }
    and start({ phase: Phase_Idle, left: 1 }, 255) == { st: { phase: Phase_Busy, left: 255 }, fault: false }
    and start({ phase: Phase_Busy, left: 2 }, 100) == { st: { phase: Phase_Busy, left: 2 }, fault: false }
  ) }
  // start: vectors 8..11
  run vec_start_1 = { assert(
    start({ phase: Phase_Busy, left: 3 }, 0) == { st: { phase: Phase_Busy, left: 3 }, fault: false }
    and start({ phase: Phase_Busy, left: 127 }, 1) == { st: { phase: Phase_Busy, left: 127 }, fault: false }
    and start({ phase: Phase_Idle, left: 254 }, 2) == { st: { phase: Phase_Busy, left: 2 }, fault: false }
    and start({ phase: Phase_Done, left: 255 }, 3) == { st: { phase: Phase_Done, left: 255 }, fault: false }
  ) }
  // tick: vectors 0..7
  run vec_tick_0 = { assert(
    tick({ phase: Phase_Idle, left: 3 }) == { st: { phase: Phase_Idle, left: 3 }, ret: false, fault: false }
    and tick({ phase: Phase_Done, left: 127 }) == { st: { phase: Phase_Done, left: 127 }, ret: false, fault: false }
    and tick({ phase: Phase_Done, left: 254 }) == { st: { phase: Phase_Done, left: 254 }, ret: false, fault: false }
    and tick({ phase: Phase_Idle, left: 255 }) == { st: { phase: Phase_Idle, left: 255 }, ret: false, fault: false }
    and tick({ phase: Phase_Idle, left: 100 }) == { st: { phase: Phase_Idle, left: 100 }, ret: false, fault: false }
    and tick({ phase: Phase_Busy, left: 0 }) == { st: { phase: Phase_Busy, left: 255 }, ret: true, fault: false }
    and tick({ phase: Phase_Idle, left: 1 }) == { st: { phase: Phase_Idle, left: 1 }, ret: false, fault: false }
    and tick({ phase: Phase_Idle, left: 2 }) == { st: { phase: Phase_Idle, left: 2 }, ret: false, fault: false }
  ) }
  // tick: vectors 8..11
  run vec_tick_1 = { assert(
    tick({ phase: Phase_Done, left: 3 }) == { st: { phase: Phase_Done, left: 3 }, ret: false, fault: false }
    and tick({ phase: Phase_Done, left: 127 }) == { st: { phase: Phase_Done, left: 127 }, ret: false, fault: false }
    and tick({ phase: Phase_Idle, left: 254 }) == { st: { phase: Phase_Idle, left: 254 }, ret: false, fault: false }
    and tick({ phase: Phase_Done, left: 255 }) == { st: { phase: Phase_Done, left: 255 }, ret: false, fault: false }
  ) }
  // finished: vectors 0..7
  run vec_finished_0 = { assert(
    finished({ phase: Phase_Idle, left: 0 }) == { ret: false, fault: false }
    and finished({ phase: Phase_Busy, left: 1 }) == { ret: false, fault: false }
    and finished({ phase: Phase_Idle, left: 2 }) == { ret: false, fault: false }
    and finished({ phase: Phase_Done, left: 3 }) == { ret: true, fault: false }
    and finished({ phase: Phase_Busy, left: 127 }) == { ret: false, fault: false }
    and finished({ phase: Phase_Busy, left: 254 }) == { ret: false, fault: false }
    and finished({ phase: Phase_Busy, left: 255 }) == { ret: false, fault: false }
    and finished({ phase: Phase_Idle, left: 100 }) == { ret: false, fault: false }
  ) }
  // finished: vectors 8..11
  run vec_finished_1 = { assert(
    finished({ phase: Phase_Busy, left: 0 }) == { ret: false, fault: false }
    and finished({ phase: Phase_Busy, left: 1 }) == { ret: false, fault: false }
    and finished({ phase: Phase_Done, left: 2 }) == { ret: true, fault: false }
    and finished({ phase: Phase_Done, left: 3 }) == { ret: true, fault: false }
  ) }
  // 36 vectors, 0 expected faults
}
