-- raven-ir lean-vectors: expected values computed by the IR reference evaluator
-- seed 7, 12 vectors per procedure
import proofs.extracted.Corpus

-- wrap_add
#guard decide ((Corpus.wrap_add (0 : UInt8) (1 : UInt8)) = (1 : UInt8))
#guard decide ((Corpus.wrap_add (1 : UInt8) (2 : UInt8)) = (3 : UInt8))
#guard decide ((Corpus.wrap_add (2 : UInt8) (3 : UInt8)) = (5 : UInt8))
#guard decide ((Corpus.wrap_add (3 : UInt8) (127 : UInt8)) = (130 : UInt8))
#guard decide ((Corpus.wrap_add (127 : UInt8) (254 : UInt8)) = (125 : UInt8))
#guard decide ((Corpus.wrap_add (254 : UInt8) (255 : UInt8)) = (253 : UInt8))
#guard decide ((Corpus.wrap_add (255 : UInt8) (100 : UInt8)) = (99 : UInt8))
#guard decide ((Corpus.wrap_add (100 : UInt8) (0 : UInt8)) = (100 : UInt8))
#guard decide ((Corpus.wrap_add (0 : UInt8) (1 : UInt8)) = (1 : UInt8))
#guard decide ((Corpus.wrap_add (1 : UInt8) (2 : UInt8)) = (3 : UInt8))
#guard decide ((Corpus.wrap_add (2 : UInt8) (3 : UInt8)) = (5 : UInt8))
#guard decide ((Corpus.wrap_add (3 : UInt8) (127 : UInt8)) = (130 : UInt8))
-- checked_add
#guard decide ((Corpus.checked_add (0 : UInt8) (1 : UInt8)) = some (1 : UInt8))
#guard decide ((Corpus.checked_add (1 : UInt8) (2 : UInt8)) = some (3 : UInt8))
#guard decide ((Corpus.checked_add (2 : UInt8) (3 : UInt8)) = some (5 : UInt8))
#guard decide ((Corpus.checked_add (3 : UInt8) (127 : UInt8)) = some (130 : UInt8))
#guard (Corpus.checked_add (127 : UInt8) (254 : UInt8)).isNone
#guard (Corpus.checked_add (254 : UInt8) (255 : UInt8)).isNone
#guard (Corpus.checked_add (255 : UInt8) (100 : UInt8)).isNone
#guard decide ((Corpus.checked_add (100 : UInt8) (0 : UInt8)) = some (100 : UInt8))
#guard decide ((Corpus.checked_add (0 : UInt8) (1 : UInt8)) = some (1 : UInt8))
#guard decide ((Corpus.checked_add (1 : UInt8) (2 : UInt8)) = some (3 : UInt8))
#guard decide ((Corpus.checked_add (2 : UInt8) (3 : UInt8)) = some (5 : UInt8))
#guard decide ((Corpus.checked_add (3 : UInt8) (127 : UInt8)) = some (130 : UInt8))
-- checked_sub
#guard decide ((Corpus.checked_sub (-2147483648 : Int32) (-2147483647 : Int32)) = some (-1 : Int32))
#guard decide ((Corpus.checked_sub (-2147483647 : Int32) (-1 : Int32)) = some (-2147483646 : Int32))
#guard decide ((Corpus.checked_sub (-1 : Int32) (0 : Int32)) = some (-1 : Int32))
#guard decide ((Corpus.checked_sub (0 : Int32) (1 : Int32)) = some (-1 : Int32))
#guard decide ((Corpus.checked_sub (1 : Int32) (2 : Int32)) = some (-1 : Int32))
#guard decide ((Corpus.checked_sub (2 : Int32) (3 : Int32)) = some (-1 : Int32))
#guard decide ((Corpus.checked_sub (3 : Int32) (1073741823 : Int32)) = some (-1073741820 : Int32))
#guard decide ((Corpus.checked_sub (1073741823 : Int32) (2147483646 : Int32)) = some (-1073741823 : Int32))
#guard decide ((Corpus.checked_sub (2147483646 : Int32) (2147483647 : Int32)) = some (-1 : Int32))
#guard decide ((Corpus.checked_sub (2147483647 : Int32) (100 : Int32)) = some (2147483547 : Int32))
#guard decide ((Corpus.checked_sub (100 : Int32) (255 : Int32)) = some (-155 : Int32))
#guard decide ((Corpus.checked_sub (255 : Int32) (256 : Int32)) = some (-1 : Int32))
-- checked_mul
#guard decide ((Corpus.checked_mul (0 : UInt16) (1 : UInt16)) = some (0 : UInt16))
#guard decide ((Corpus.checked_mul (1 : UInt16) (2 : UInt16)) = some (2 : UInt16))
#guard decide ((Corpus.checked_mul (2 : UInt16) (3 : UInt16)) = some (6 : UInt16))
#guard (Corpus.checked_mul (3 : UInt16) (32767 : UInt16)).isNone
#guard (Corpus.checked_mul (32767 : UInt16) (65534 : UInt16)).isNone
#guard (Corpus.checked_mul (65534 : UInt16) (65535 : UInt16)).isNone
#guard (Corpus.checked_mul (65535 : UInt16) (100 : UInt16)).isNone
#guard decide ((Corpus.checked_mul (100 : UInt16) (255 : UInt16)) = some (25500 : UInt16))
#guard decide ((Corpus.checked_mul (255 : UInt16) (256 : UInt16)) = some (65280 : UInt16))
#guard decide ((Corpus.checked_mul (256 : UInt16) (0 : UInt16)) = some (0 : UInt16))
#guard decide ((Corpus.checked_mul (0 : UInt16) (1 : UInt16)) = some (0 : UInt16))
#guard decide ((Corpus.checked_mul (1 : UInt16) (2 : UInt16)) = some (2 : UInt16))
-- checked_neg
#guard (Corpus.checked_neg (-32768 : Int16)).isNone
#guard decide ((Corpus.checked_neg (-32767 : Int16)) = some (32767 : Int16))
#guard decide ((Corpus.checked_neg (-1 : Int16)) = some (1 : Int16))
#guard decide ((Corpus.checked_neg (0 : Int16)) = some (0 : Int16))
#guard decide ((Corpus.checked_neg (1 : Int16)) = some (-1 : Int16))
#guard decide ((Corpus.checked_neg (2 : Int16)) = some (-2 : Int16))
#guard decide ((Corpus.checked_neg (3 : Int16)) = some (-3 : Int16))
#guard decide ((Corpus.checked_neg (16383 : Int16)) = some (-16383 : Int16))
#guard decide ((Corpus.checked_neg (32766 : Int16)) = some (-32766 : Int16))
#guard decide ((Corpus.checked_neg (32767 : Int16)) = some (-32767 : Int16))
#guard decide ((Corpus.checked_neg (100 : Int16)) = some (-100 : Int16))
#guard decide ((Corpus.checked_neg (255 : Int16)) = some (-255 : Int16))
-- explicit_wrap
#guard decide ((Corpus.explicit_wrap (0 : UInt64) (1 : UInt64)) = (1 : UInt64))
#guard decide ((Corpus.explicit_wrap (1 : UInt64) (2 : UInt64)) = (3 : UInt64))
#guard decide ((Corpus.explicit_wrap (2 : UInt64) (3 : UInt64)) = (7 : UInt64))
#guard decide ((Corpus.explicit_wrap (3 : UInt64) (9223372036854775807 : UInt64)) = (9223372036854775806 : UInt64))
#guard decide ((Corpus.explicit_wrap (9223372036854775807 : UInt64) (18446744073709551614 : UInt64)) = (3 : UInt64))
#guard decide ((Corpus.explicit_wrap (18446744073709551614 : UInt64) (18446744073709551615 : UInt64)) = (3 : UInt64))
#guard decide ((Corpus.explicit_wrap (18446744073709551615 : UInt64) (100 : UInt64)) = (18446744073709551517 : UInt64))
#guard decide ((Corpus.explicit_wrap (100 : UInt64) (255 : UInt64)) = (25501 : UInt64))
#guard decide ((Corpus.explicit_wrap (255 : UInt64) (256 : UInt64)) = (65281 : UInt64))
#guard decide ((Corpus.explicit_wrap (256 : UInt64) (65535 : UInt64)) = (16776961 : UInt64))
#guard decide ((Corpus.explicit_wrap (65535 : UInt64) (65536 : UInt64)) = (4294901761 : UInt64))
#guard decide ((Corpus.explicit_wrap (65536 : UInt64) (0 : UInt64)) = (1 : UInt64))
-- accumulate
#guard decide ((Corpus.accumulate (0 : UInt32) (1 : UInt32) (2 : UInt32)) = some (3 : UInt32))
#guard decide ((Corpus.accumulate (1 : UInt32) (2 : UInt32) (3 : UInt32)) = some (6 : UInt32))
#guard decide ((Corpus.accumulate (2 : UInt32) (3 : UInt32) (2147483647 : UInt32)) = some (2147483652 : UInt32))
#guard (Corpus.accumulate (3 : UInt32) (2147483647 : UInt32) (4294967294 : UInt32)).isNone
#guard (Corpus.accumulate (2147483647 : UInt32) (4294967294 : UInt32) (4294967295 : UInt32)).isNone
#guard (Corpus.accumulate (4294967294 : UInt32) (4294967295 : UInt32) (100 : UInt32)).isNone
#guard (Corpus.accumulate (4294967295 : UInt32) (100 : UInt32) (255 : UInt32)).isNone
#guard decide ((Corpus.accumulate (100 : UInt32) (255 : UInt32) (256 : UInt32)) = some (611 : UInt32))
#guard decide ((Corpus.accumulate (255 : UInt32) (256 : UInt32) (65535 : UInt32)) = some (66046 : UInt32))
#guard decide ((Corpus.accumulate (256 : UInt32) (65535 : UInt32) (65536 : UInt32)) = some (131327 : UInt32))
#guard decide ((Corpus.accumulate (65535 : UInt32) (65536 : UInt32) (0 : UInt32)) = some (131071 : UInt32))
#guard decide ((Corpus.accumulate (65536 : UInt32) (0 : UInt32) (1 : UInt32)) = some (65537 : UInt32))
-- 84 vectors, 12 expected faults
