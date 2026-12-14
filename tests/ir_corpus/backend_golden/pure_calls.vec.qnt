// raven-ir quint-vectors: expected values computed by the IR reference evaluator
// seed 7, 12 vectors per procedure
module corpus_vectors {
  import corpus.* from "./corpus"
  // scale: vectors 0..7
  run vec_scale_0 = { assert(
    scale(0) == { ret: 0, fault: false }
    and scale(1) == { ret: 10, fault: false }
    and scale(2) == { ret: 20, fault: false }
    and scale(3) == { ret: 30, fault: false }
    and scale(32767) == { ret: 1000, fault: false }
    and scale(65534) == { ret: 1000, fault: false }
    and scale(65535) == { ret: 1000, fault: false }
    and scale(100) == { ret: 1000, fault: false }
  ) }
  // scale: vectors 8..11
  run vec_scale_1 = { assert(
    scale(255) == { ret: 1000, fault: false }
    and scale(256) == { ret: 1000, fault: false }
    and scale(0) == { ret: 0, fault: false }
    and scale(1) == { ret: 10, fault: false }
  ) }
  // offset: vectors 0..7
  run vec_offset_0 = { assert(
    offset(0) == { ret: (-5), fault: false }
    and offset(1) == { ret: 5, fault: false }
    and offset(2) == { ret: 15, fault: false }
    and offset(3) == { ret: 25, fault: false }
    and offset(32767) == { ret: 995, fault: false }
    and offset(65534) == { ret: 995, fault: false }
    and offset(65535) == { ret: 995, fault: false }
    and offset(100) == { ret: 995, fault: false }
  ) }
  // offset: vectors 8..11
  run vec_offset_1 = { assert(
    offset(255) == { ret: 995, fault: false }
    and offset(256) == { ret: 995, fault: false }
    and offset(0) == { ret: (-5), fault: false }
    and offset(1) == { ret: 5, fault: false }
  ) }
  // lo_hi: vectors 0..7
  run vec_lo_hi_0 = { assert(
    lo_hi(0, 1) == { ret: 1, fault: false }
    and lo_hi(1, 2) == { ret: 1, fault: false }
    and lo_hi(2, 3) == { ret: 1, fault: false }
    and lo_hi(3, 127) == { ret: 124, fault: false }
    and lo_hi(127, 254) == { ret: 127, fault: false }
    and lo_hi(254, 255) == { ret: 1, fault: false }
    and lo_hi(255, 100) == { ret: 155, fault: false }
    and lo_hi(100, 0) == { ret: 100, fault: false }
  ) }
  // lo_hi: vectors 8..11
  run vec_lo_hi_1 = { assert(
    lo_hi(0, 1) == { ret: 1, fault: false }
    and lo_hi(1, 2) == { ret: 1, fault: false }
    and lo_hi(2, 3) == { ret: 1, fault: false }
    and lo_hi(3, 127) == { ret: 124, fault: false }
  ) }
  // squash: vectors 0..7
  run vec_squash_0 = { assert(
    squash((-2147483648)) == { ret: (-100), fault: false }
    and squash((-2147483647)) == { ret: (-100), fault: false }
    and squash((-1)) == { ret: (-1), fault: false }
    and squash(0) == { ret: 0, fault: false }
    and squash(1) == { ret: 1, fault: false }
    and squash(2) == { ret: 2, fault: false }
    and squash(3) == { ret: 3, fault: false }
    and squash(1073741823) == { ret: 100, fault: false }
  ) }
  // squash: vectors 8..11
  run vec_squash_1 = { assert(
    squash(2147483646) == { ret: 100, fault: false }
    and squash(2147483647) == { ret: 100, fault: false }
    and squash(100) == { ret: 100, fault: false }
    and squash(255) == { ret: 100, fault: false }
  ) }
  // pipeline: vectors 0..7
  run vec_pipeline_0 = { assert(
    pipeline(0) == { ret: 0, fault: false }
    and pipeline(1) == { ret: 0, fault: false }
    and pipeline(2) == { ret: 0, fault: false }
    and pipeline(3) == { ret: 0, fault: false }
    and pipeline(32767) == { ret: 0, fault: false }
    and pipeline(65534) == { ret: 0, fault: false }
    and pipeline(65535) == { ret: 0, fault: false }
    and pipeline(100) == { ret: 0, fault: false }
  ) }
  // pipeline: vectors 8..11
  run vec_pipeline_1 = { assert(
    pipeline(255) == { ret: 0, fault: false }
    and pipeline(256) == { ret: 0, fault: false }
    and pipeline(0) == { ret: 0, fault: false }
    and pipeline(1) == { ret: 0, fault: false }
  ) }
  // 60 vectors, 0 expected faults
}
