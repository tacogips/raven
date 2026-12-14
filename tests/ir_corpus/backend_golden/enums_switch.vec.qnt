// raven-ir quint-vectors: expected values computed by the IR reference evaluator
// seed 7, 12 vectors per procedure
module corpus_vectors {
  import corpus.* from "./corpus"
  // to_code: vectors 0..7
  run vec_to_code_0 = { assert(
    to_code(Color_Blue) == { ret: 3, fault: false }
    and to_code(Color_Blue) == { ret: 3, fault: false }
    and to_code(Color_Red) == { ret: 1, fault: false }
    and to_code(Color_Green) == { ret: 2, fault: false }
    and to_code(Color_Blue) == { ret: 3, fault: false }
    and to_code(Color_Blue) == { ret: 3, fault: false }
    and to_code(Color_Red) == { ret: 1, fault: false }
    and to_code(Color_Green) == { ret: 2, fault: false }
  ) }
  // to_code: vectors 8..11
  run vec_to_code_1 = { assert(
    to_code(Color_Blue) == { ret: 3, fault: false }
    and to_code(Color_Blue) == { ret: 3, fault: false }
    and to_code(Color_Blue) == { ret: 3, fault: false }
    and to_code(Color_Red) == { ret: 1, fault: false }
  ) }
  // next: vectors 0..7
  run vec_next_0 = { assert(
    u_next(Color_Blue) == { ret: Color_Red, fault: false }
    and u_next(Color_Green) == { ret: Color_Blue, fault: false }
    and u_next(Color_Green) == { ret: Color_Blue, fault: false }
    and u_next(Color_Blue) == { ret: Color_Red, fault: false }
    and u_next(Color_Blue) == { ret: Color_Red, fault: false }
    and u_next(Color_Red) == { ret: Color_Green, fault: false }
    and u_next(Color_Blue) == { ret: Color_Red, fault: false }
    and u_next(Color_Blue) == { ret: Color_Red, fault: false }
  ) }
  // next: vectors 8..11
  run vec_next_1 = { assert(
    u_next(Color_Green) == { ret: Color_Blue, fault: false }
    and u_next(Color_Green) == { ret: Color_Blue, fault: false }
    and u_next(Color_Blue) == { ret: Color_Red, fault: false }
    and u_next(Color_Green) == { ret: Color_Blue, fault: false }
  ) }
  // sign_of: vectors 0..7
  run vec_sign_of_0 = { assert(
    sign_of(Signed_Pos) == { ret: 1, fault: false }
    and sign_of(Signed_Pos) == { ret: 1, fault: false }
    and sign_of(Signed_Neg) == { ret: (-1), fault: false }
    and sign_of(Signed_Zero) == { ret: 0, fault: false }
    and sign_of(Signed_Pos) == { ret: 1, fault: false }
    and sign_of(Signed_Pos) == { ret: 1, fault: false }
    and sign_of(Signed_Neg) == { ret: (-1), fault: false }
    and sign_of(Signed_Zero) == { ret: 0, fault: false }
  ) }
  // sign_of: vectors 8..11
  run vec_sign_of_1 = { assert(
    sign_of(Signed_Pos) == { ret: 1, fault: false }
    and sign_of(Signed_Pos) == { ret: 1, fault: false }
    and sign_of(Signed_Pos) == { ret: 1, fault: false }
    and sign_of(Signed_Neg) == { ret: (-1), fault: false }
  ) }
  // bucket: vectors 0..7
  run vec_bucket_0 = { assert(
    bucket(0) == { ret: 0, fault: false }
    and bucket(1) == { ret: 1, fault: false }
    and bucket(2) == { ret: 1, fault: false }
    and bucket(3) == { ret: 1, fault: false }
    and bucket(32767) == { ret: 2, fault: false }
    and bucket(65534) == { ret: 2, fault: false }
    and bucket(65535) == { ret: 2, fault: false }
    and bucket(100) == { ret: 2, fault: false }
  ) }
  // bucket: vectors 8..11
  run vec_bucket_1 = { assert(
    bucket(255) == { ret: 2, fault: false }
    and bucket(256) == { ret: 2, fault: false }
    and bucket(0) == { ret: 0, fault: false }
    and bucket(1) == { ret: 1, fault: false }
  ) }
  // is_primary: vectors 0..7
  run vec_is_primary_0 = { assert(
    is_primary(Color_Green) == { ret: false, fault: false }
    and is_primary(Color_Green) == { ret: false, fault: false }
    and is_primary(Color_Green) == { ret: false, fault: false }
    and is_primary(Color_Red) == { ret: true, fault: false }
    and is_primary(Color_Red) == { ret: true, fault: false }
    and is_primary(Color_Red) == { ret: true, fault: false }
    and is_primary(Color_Blue) == { ret: true, fault: false }
    and is_primary(Color_Blue) == { ret: true, fault: false }
  ) }
  // is_primary: vectors 8..11
  run vec_is_primary_1 = { assert(
    is_primary(Color_Red) == { ret: true, fault: false }
    and is_primary(Color_Blue) == { ret: true, fault: false }
    and is_primary(Color_Red) == { ret: true, fault: false }
    and is_primary(Color_Red) == { ret: true, fault: false }
  ) }
  // as_number: vectors 0..7
  run vec_as_number_0 = { assert(
    as_number(Color_Blue) == { ret: 5, fault: false }
    and as_number(Color_Red) == { ret: 0, fault: false }
    and as_number(Color_Red) == { ret: 0, fault: false }
    and as_number(Color_Red) == { ret: 0, fault: false }
    and as_number(Color_Green) == { ret: 4, fault: false }
    and as_number(Color_Blue) == { ret: 5, fault: false }
    and as_number(Color_Green) == { ret: 4, fault: false }
    and as_number(Color_Green) == { ret: 4, fault: false }
  ) }
  // as_number: vectors 8..11
  run vec_as_number_1 = { assert(
    as_number(Color_Blue) == { ret: 5, fault: false }
    and as_number(Color_Green) == { ret: 4, fault: false }
    and as_number(Color_Blue) == { ret: 5, fault: false }
    and as_number(Color_Blue) == { ret: 5, fault: false }
  ) }
  // 72 vectors, 0 expected faults
}
