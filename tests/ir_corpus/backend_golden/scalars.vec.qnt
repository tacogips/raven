// raven-ir quint-vectors: expected values computed by the IR reference evaluator
// seed 7, 12 vectors per procedure
module corpus_vectors {
  import corpus.* from "./corpus"
  // widen: vectors 0..7
  run vec_widen_0 = { assert(
    widen(0, (-127), 2, 0) == { ret: (-125), fault: false }
    and widen(1, (-1), 3, 1) == { ret: 4, fault: false }
    and widen(2, 0, 32767, 2) == { ret: 32771, fault: false }
    and widen(3, 1, 65534, 3) == { ret: 65541, fault: false }
    and widen(127, 2, 65535, 16383) == { ret: 82047, fault: false }
    and widen(254, 3, 100, 32766) == { ret: 33123, fault: false }
    and widen(255, 63, 255, 32767) == { ret: 33340, fault: false }
    and widen(100, 126, 256, 100) == { ret: 582, fault: false }
  ) }
  // widen: vectors 8..11
  run vec_widen_1 = { assert(
    widen(0, 127, 0, 255) == { ret: 382, fault: false }
    and widen(1, 100, 1, 256) == { ret: 358, fault: false }
    and widen(2, (-128), 2, (-32768)) == { ret: (-32892), fault: false }
    and widen(3, (-127), 3, (-32767)) == { ret: (-32888), fault: false }
  ) }
  // narrow: vectors 0..7
  run vec_narrow_0 = { assert(
    narrow(0) == { ret: 0, fault: false }
    and narrow(1) == { ret: 1, fault: false }
    and narrow(2) == { ret: 2, fault: false }
    and narrow(3) == { ret: 3, fault: false }
    and narrow(9223372036854775807) == { ret: 255, fault: false }
    and narrow(18446744073709551614) == { ret: 254, fault: false }
    and narrow(18446744073709551615) == { ret: 255, fault: false }
    and narrow(100) == { ret: 100, fault: false }
  ) }
  // narrow: vectors 8..11
  run vec_narrow_1 = { assert(
    narrow(255) == { ret: 255, fault: false }
    and narrow(256) == { ret: 0, fault: false }
    and narrow(65535) == { ret: 255, fault: false }
    and narrow(65536) == { ret: 0, fault: false }
  ) }
  // reinterpret: vectors 0..7
  run vec_reinterpret_0 = { assert(
    reinterpret((-2147483648)) == { ret: 2147483648, fault: false }
    and reinterpret((-2147483647)) == { ret: 2147483649, fault: false }
    and reinterpret((-1)) == { ret: 4294967295, fault: false }
    and reinterpret(0) == { ret: 0, fault: false }
    and reinterpret(1) == { ret: 1, fault: false }
    and reinterpret(2) == { ret: 2, fault: false }
    and reinterpret(3) == { ret: 3, fault: false }
    and reinterpret(1073741823) == { ret: 1073741823, fault: false }
  ) }
  // reinterpret: vectors 8..11
  run vec_reinterpret_1 = { assert(
    reinterpret(2147483646) == { ret: 2147483646, fault: false }
    and reinterpret(2147483647) == { ret: 2147483647, fault: false }
    and reinterpret(100) == { ret: 100, fault: false }
    and reinterpret(255) == { ret: 255, fault: false }
  ) }
  // mix: vectors 0..7
  run vec_mix_0 = { assert(
    mix(0, (-2147483647)) == { ret: 2147483647, fault: false }
    and mix(1, (-1)) == { ret: 2, fault: false }
    and mix(2, 0) == { ret: 2, fault: false }
    and mix(3, 1) == { ret: 2, fault: false }
    and mix(2147483647, 2) == { ret: 2147483645, fault: false }
    and mix(4294967294, 3) == { ret: 4294967291, fault: false }
    and mix(4294967295, 1073741823) == { ret: 3221225472, fault: false }
    and mix(100, 2147483646) == { ret: (-2147483546), fault: false }
  ) }
  // mix: vectors 8..11
  run vec_mix_1 = { assert(
    mix(255, 2147483647) == { ret: (-2147483392), fault: false }
    and mix(256, 100) == { ret: 156, fault: false }
    and mix(65535, 255) == { ret: 65280, fault: false }
    and mix(65536, 256) == { ret: 65280, fault: false }
  ) }
  // limits: vectors 0..7
  run vec_limits_0 = { assert(
    limits(0, (-127), 2, 0) == { ret: false, fault: false }
    and limits(1, (-1), 3, 1) == { ret: false, fault: false }
    and limits(2, 0, 9223372036854775807, 2) == { ret: false, fault: false }
    and limits(3, 1, 18446744073709551614, 3) == { ret: false, fault: false }
    and limits(127, 2, 18446744073709551615, 4611686018427387903) == { ret: true, fault: false }
    and limits(254, 3, 100, 9223372036854775806) == { ret: false, fault: false }
    and limits(255, 63, 255, 9223372036854775807) == { ret: true, fault: false }
    and limits(100, 126, 256, 100) == { ret: false, fault: false }
  ) }
  // limits: vectors 8..11
  run vec_limits_1 = { assert(
    limits(0, 127, 65535, 255) == { ret: false, fault: false }
    and limits(1, 100, 65536, 256) == { ret: false, fault: false }
    and limits(2, (-128), 0, 65535) == { ret: true, fault: false }
    and limits(3, (-127), 1, 65536) == { ret: false, fault: false }
  ) }
  // hex_literals: vectors 0..7
  run vec_hex_literals_0 = { assert(
    hex_literals(0) == { ret: 15, fault: false }
    and hex_literals(1) == { ret: 15, fault: false }
    and hex_literals(2) == { ret: 15, fault: false }
    and hex_literals(3) == { ret: 15, fault: false }
    and hex_literals(2147483647) == { ret: 2130771727, fault: false }
    and hex_literals(4294967294) == { ret: 4278255375, fault: false }
    and hex_literals(4294967295) == { ret: 4278255375, fault: false }
    and hex_literals(100) == { ret: 15, fault: false }
  ) }
  // hex_literals: vectors 8..11
  run vec_hex_literals_1 = { assert(
    hex_literals(255) == { ret: 15, fault: false }
    and hex_literals(256) == { ret: 271, fault: false }
    and hex_literals(65535) == { ret: 65295, fault: false }
    and hex_literals(65536) == { ret: 15, fault: false }
  ) }
  // 72 vectors, 0 expected faults
}
