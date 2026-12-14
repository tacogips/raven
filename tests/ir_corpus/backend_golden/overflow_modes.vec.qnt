// raven-ir quint-vectors: expected values computed by the IR reference evaluator
// seed 7, 12 vectors per procedure
module corpus_vectors {
  import corpus.* from "./corpus"
  // wrap_add: vectors 0..7
  run vec_wrap_add_0 = { assert(
    u_wrap_add(0, 1) == { ret: 1, fault: false }
    and u_wrap_add(1, 2) == { ret: 3, fault: false }
    and u_wrap_add(2, 3) == { ret: 5, fault: false }
    and u_wrap_add(3, 127) == { ret: 130, fault: false }
    and u_wrap_add(127, 254) == { ret: 125, fault: false }
    and u_wrap_add(254, 255) == { ret: 253, fault: false }
    and u_wrap_add(255, 100) == { ret: 99, fault: false }
    and u_wrap_add(100, 0) == { ret: 100, fault: false }
  ) }
  // wrap_add: vectors 8..11
  run vec_wrap_add_1 = { assert(
    u_wrap_add(0, 1) == { ret: 1, fault: false }
    and u_wrap_add(1, 2) == { ret: 3, fault: false }
    and u_wrap_add(2, 3) == { ret: 5, fault: false }
    and u_wrap_add(3, 127) == { ret: 130, fault: false }
  ) }
  // checked_add: vectors 0..7
  run vec_checked_add_0 = { assert(
    checked_add(0, 1) == { ret: 1, fault: false }
    and checked_add(1, 2) == { ret: 3, fault: false }
    and checked_add(2, 3) == { ret: 5, fault: false }
    and checked_add(3, 127) == { ret: 130, fault: false }
    and checked_add(127, 254).fault == true
    and checked_add(254, 255).fault == true
    and checked_add(255, 100).fault == true
    and checked_add(100, 0) == { ret: 100, fault: false }
  ) }
  // checked_add: vectors 8..11
  run vec_checked_add_1 = { assert(
    checked_add(0, 1) == { ret: 1, fault: false }
    and checked_add(1, 2) == { ret: 3, fault: false }
    and checked_add(2, 3) == { ret: 5, fault: false }
    and checked_add(3, 127) == { ret: 130, fault: false }
  ) }
  // checked_sub: vectors 0..7
  run vec_checked_sub_0 = { assert(
    checked_sub((-2147483648), (-2147483647)) == { ret: (-1), fault: false }
    and checked_sub((-2147483647), (-1)) == { ret: (-2147483646), fault: false }
    and checked_sub((-1), 0) == { ret: (-1), fault: false }
    and checked_sub(0, 1) == { ret: (-1), fault: false }
    and checked_sub(1, 2) == { ret: (-1), fault: false }
    and checked_sub(2, 3) == { ret: (-1), fault: false }
    and checked_sub(3, 1073741823) == { ret: (-1073741820), fault: false }
    and checked_sub(1073741823, 2147483646) == { ret: (-1073741823), fault: false }
  ) }
  // checked_sub: vectors 8..11
  run vec_checked_sub_1 = { assert(
    checked_sub(2147483646, 2147483647) == { ret: (-1), fault: false }
    and checked_sub(2147483647, 100) == { ret: 2147483547, fault: false }
    and checked_sub(100, 255) == { ret: (-155), fault: false }
    and checked_sub(255, 256) == { ret: (-1), fault: false }
  ) }
  // checked_mul: vectors 0..7
  run vec_checked_mul_0 = { assert(
    checked_mul(0, 1) == { ret: 0, fault: false }
    and checked_mul(1, 2) == { ret: 2, fault: false }
    and checked_mul(2, 3) == { ret: 6, fault: false }
    and checked_mul(3, 32767).fault == true
    and checked_mul(32767, 65534).fault == true
    and checked_mul(65534, 65535).fault == true
    and checked_mul(65535, 100).fault == true
    and checked_mul(100, 255) == { ret: 25500, fault: false }
  ) }
  // checked_mul: vectors 8..11
  run vec_checked_mul_1 = { assert(
    checked_mul(255, 256) == { ret: 65280, fault: false }
    and checked_mul(256, 0) == { ret: 0, fault: false }
    and checked_mul(0, 1) == { ret: 0, fault: false }
    and checked_mul(1, 2) == { ret: 2, fault: false }
  ) }
  // checked_neg: vectors 0..7
  run vec_checked_neg_0 = { assert(
    checked_neg((-32768)).fault == true
    and checked_neg((-32767)) == { ret: 32767, fault: false }
    and checked_neg((-1)) == { ret: 1, fault: false }
    and checked_neg(0) == { ret: 0, fault: false }
    and checked_neg(1) == { ret: (-1), fault: false }
    and checked_neg(2) == { ret: (-2), fault: false }
    and checked_neg(3) == { ret: (-3), fault: false }
    and checked_neg(16383) == { ret: (-16383), fault: false }
  ) }
  // checked_neg: vectors 8..11
  run vec_checked_neg_1 = { assert(
    checked_neg(32766) == { ret: (-32766), fault: false }
    and checked_neg(32767) == { ret: (-32767), fault: false }
    and checked_neg(100) == { ret: (-100), fault: false }
    and checked_neg(255) == { ret: (-255), fault: false }
  ) }
  // explicit_wrap: vectors 0..7
  run vec_explicit_wrap_0 = { assert(
    explicit_wrap(0, 1) == { ret: 1, fault: false }
    and explicit_wrap(1, 2) == { ret: 3, fault: false }
    and explicit_wrap(2, 3) == { ret: 7, fault: false }
    and explicit_wrap(3, 9223372036854775807) == { ret: 9223372036854775806, fault: false }
    and explicit_wrap(9223372036854775807, 18446744073709551614) == { ret: 3, fault: false }
    and explicit_wrap(18446744073709551614, 18446744073709551615) == { ret: 3, fault: false }
    and explicit_wrap(18446744073709551615, 100) == { ret: 18446744073709551517, fault: false }
    and explicit_wrap(100, 255) == { ret: 25501, fault: false }
  ) }
  // explicit_wrap: vectors 8..11
  run vec_explicit_wrap_1 = { assert(
    explicit_wrap(255, 256) == { ret: 65281, fault: false }
    and explicit_wrap(256, 65535) == { ret: 16776961, fault: false }
    and explicit_wrap(65535, 65536) == { ret: 4294901761, fault: false }
    and explicit_wrap(65536, 0) == { ret: 1, fault: false }
  ) }
  // accumulate: vectors 0..7
  run vec_accumulate_0 = { assert(
    accumulate(0, 1, 2) == { ret: 3, fault: false }
    and accumulate(1, 2, 3) == { ret: 6, fault: false }
    and accumulate(2, 3, 2147483647) == { ret: 2147483652, fault: false }
    and accumulate(3, 2147483647, 4294967294).fault == true
    and accumulate(2147483647, 4294967294, 4294967295).fault == true
    and accumulate(4294967294, 4294967295, 100).fault == true
    and accumulate(4294967295, 100, 255).fault == true
    and accumulate(100, 255, 256) == { ret: 611, fault: false }
  ) }
  // accumulate: vectors 8..11
  run vec_accumulate_1 = { assert(
    accumulate(255, 256, 65535) == { ret: 66046, fault: false }
    and accumulate(256, 65535, 65536) == { ret: 131327, fault: false }
    and accumulate(65535, 65536, 0) == { ret: 131071, fault: false }
    and accumulate(65536, 0, 1) == { ret: 65537, fault: false }
  ) }
  // 84 vectors, 12 expected faults
}
