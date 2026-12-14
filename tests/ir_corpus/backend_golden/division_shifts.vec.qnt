// raven-ir quint-vectors: expected values computed by the IR reference evaluator
// seed 7, 12 vectors per procedure
module corpus_vectors {
  import corpus.* from "./corpus"
  // quotient: vectors 0..7
  run vec_quotient_0 = { assert(
    quotient((-2147483648), (-2147483647)) == { ret: 1, fault: false }
    and quotient((-2147483647), (-1)) == { ret: 2147483647, fault: false }
    and quotient((-1), 0).fault == true
    and quotient(0, 1) == { ret: 0, fault: false }
    and quotient(1, 2) == { ret: 0, fault: false }
    and quotient(2, 3) == { ret: 0, fault: false }
    and quotient(3, 1073741823) == { ret: 0, fault: false }
    and quotient(1073741823, 2147483646) == { ret: 0, fault: false }
  ) }
  // quotient: vectors 8..11
  run vec_quotient_1 = { assert(
    quotient(2147483646, 2147483647) == { ret: 0, fault: false }
    and quotient(2147483647, 100) == { ret: 21474836, fault: false }
    and quotient(100, 255) == { ret: 0, fault: false }
    and quotient(255, 256) == { ret: 0, fault: false }
  ) }
  // remainder: vectors 0..7
  run vec_remainder_0 = { assert(
    remainder(0, 1) == { ret: 0, fault: false }
    and remainder(1, 2) == { ret: 1, fault: false }
    and remainder(2, 3) == { ret: 2, fault: false }
    and remainder(3, 32767) == { ret: 3, fault: false }
    and remainder(32767, 65534) == { ret: 32767, fault: false }
    and remainder(65534, 65535) == { ret: 65534, fault: false }
    and remainder(65535, 100) == { ret: 35, fault: false }
    and remainder(100, 255) == { ret: 100, fault: false }
  ) }
  // remainder: vectors 8..11
  run vec_remainder_1 = { assert(
    remainder(255, 256) == { ret: 255, fault: false }
    and remainder(256, 0).fault == true
    and remainder(0, 1) == { ret: 0, fault: false }
    and remainder(1, 2) == { ret: 1, fault: false }
  ) }
  // half: vectors 0..7
  run vec_half_0 = { assert(
    half((-128)) == { ret: (-64), fault: false }
    and half((-127)) == { ret: (-63), fault: false }
    and half((-1)) == { ret: 0, fault: false }
    and half(0) == { ret: 0, fault: false }
    and half(1) == { ret: 0, fault: false }
    and half(2) == { ret: 1, fault: false }
    and half(3) == { ret: 1, fault: false }
    and half(63) == { ret: 31, fault: false }
  ) }
  // half: vectors 8..11
  run vec_half_1 = { assert(
    half(126) == { ret: 63, fault: false }
    and half(127) == { ret: 63, fault: false }
    and half(100) == { ret: 50, fault: false }
    and half((-128)) == { ret: (-64), fault: false }
  ) }
  // shift_left: vectors 0..7
  run vec_shift_left_0 = { assert(
    shift_left(0, 1) == { ret: 0, fault: false }
    and shift_left(1, 2) == { ret: 4, fault: false }
    and shift_left(2, 3) == { ret: 16, fault: false }
    and shift_left(3, 127).fault == true
    and shift_left(2147483647, 254).fault == true
    and shift_left(4294967294, 255).fault == true
    and shift_left(4294967295, 100).fault == true
    and shift_left(100, 0) == { ret: 100, fault: false }
  ) }
  // shift_left: vectors 8..11
  run vec_shift_left_1 = { assert(
    shift_left(255, 1) == { ret: 510, fault: false }
    and shift_left(256, 2) == { ret: 1024, fault: false }
    and shift_left(65535, 3) == { ret: 524280, fault: false }
    and shift_left(65536, 127).fault == true
  ) }
  // shift_right: vectors 0..7
  run vec_shift_right_0 = { assert(
    shift_right((-9223372036854775808), 1) == { ret: (-4611686018427387904), fault: false }
    and shift_right((-9223372036854775807), 2) == { ret: (-2305843009213693952), fault: false }
    and shift_right((-1), 3) == { ret: (-1), fault: false }
    and shift_right(0, 2147483647).fault == true
    and shift_right(1, 4294967294).fault == true
    and shift_right(2, 4294967295).fault == true
    and shift_right(3, 100).fault == true
    and shift_right(4611686018427387903, 255).fault == true
  ) }
  // shift_right: vectors 8..11
  run vec_shift_right_1 = { assert(
    shift_right(9223372036854775806, 256).fault == true
    and shift_right(9223372036854775807, 65535).fault == true
    and shift_right(100, 65536).fault == true
    and shift_right(255, 0) == { ret: 255, fault: false }
  ) }
  // top_byte: vectors 0..7
  run vec_top_byte_0 = { assert(
    top_byte(0) == { ret: 0, fault: false }
    and top_byte(1) == { ret: 0, fault: false }
    and top_byte(2) == { ret: 0, fault: false }
    and top_byte(3) == { ret: 0, fault: false }
    and top_byte(2147483647) == { ret: 127, fault: false }
    and top_byte(4294967294) == { ret: 255, fault: false }
    and top_byte(4294967295) == { ret: 255, fault: false }
    and top_byte(100) == { ret: 0, fault: false }
  ) }
  // top_byte: vectors 8..11
  run vec_top_byte_1 = { assert(
    top_byte(255) == { ret: 0, fault: false }
    and top_byte(256) == { ret: 0, fault: false }
    and top_byte(65535) == { ret: 0, fault: false }
    and top_byte(65536) == { ret: 0, fault: false }
  ) }
  // mask: vectors 0..7
  run vec_mask_0 = { assert(
    mask(0, 1) == { ret: 65535, fault: false }
    and mask(1, 2) == { ret: 65535, fault: false }
    and mask(2, 3) == { ret: 65535, fault: false }
    and mask(3, 32767) == { ret: 65535, fault: false }
    and mask(32767, 65534) == { ret: 65535, fault: false }
    and mask(65534, 65535) == { ret: 65535, fault: false }
    and mask(65535, 100) == { ret: 65535, fault: false }
    and mask(100, 255) == { ret: 65535, fault: false }
  ) }
  // mask: vectors 8..11
  run vec_mask_1 = { assert(
    mask(255, 256) == { ret: 65535, fault: false }
    and mask(256, 0) == { ret: 65535, fault: false }
    and mask(0, 1) == { ret: 65535, fault: false }
    and mask(1, 2) == { ret: 65535, fault: false }
  ) }
  // set_bit: vectors 0..7
  run vec_set_bit_0 = { assert(
    set_bit(0, 1) == { ret: 2, fault: false }
    and set_bit(1, 2) == { ret: 5, fault: false }
    and set_bit(2, 3) == { ret: 10, fault: false }
    and set_bit(3, 127).fault == true
    and set_bit(127, 254).fault == true
    and set_bit(254, 255).fault == true
    and set_bit(255, 100).fault == true
    and set_bit(100, 0) == { ret: 101, fault: false }
  ) }
  // set_bit: vectors 8..11
  run vec_set_bit_1 = { assert(
    set_bit(0, 1) == { ret: 2, fault: false }
    and set_bit(1, 2) == { ret: 5, fault: false }
    and set_bit(2, 3) == { ret: 10, fault: false }
    and set_bit(3, 127).fault == true
  ) }
  // 96 vectors, 20 expected faults
}
