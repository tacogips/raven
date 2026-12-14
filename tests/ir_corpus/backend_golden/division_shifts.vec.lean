-- raven-ir lean-vectors: expected values computed by the IR reference evaluator
-- seed 7, 12 vectors per procedure
import proofs.extracted.Corpus

-- quotient
#guard decide ((Corpus.quotient (-2147483648 : Int32) (-2147483647 : Int32)) = some (1 : Int32))
#guard decide ((Corpus.quotient (-2147483647 : Int32) (-1 : Int32)) = some (2147483647 : Int32))
#guard (Corpus.quotient (-1 : Int32) (0 : Int32)).isNone
#guard decide ((Corpus.quotient (0 : Int32) (1 : Int32)) = some (0 : Int32))
#guard decide ((Corpus.quotient (1 : Int32) (2 : Int32)) = some (0 : Int32))
#guard decide ((Corpus.quotient (2 : Int32) (3 : Int32)) = some (0 : Int32))
#guard decide ((Corpus.quotient (3 : Int32) (1073741823 : Int32)) = some (0 : Int32))
#guard decide ((Corpus.quotient (1073741823 : Int32) (2147483646 : Int32)) = some (0 : Int32))
#guard decide ((Corpus.quotient (2147483646 : Int32) (2147483647 : Int32)) = some (0 : Int32))
#guard decide ((Corpus.quotient (2147483647 : Int32) (100 : Int32)) = some (21474836 : Int32))
#guard decide ((Corpus.quotient (100 : Int32) (255 : Int32)) = some (0 : Int32))
#guard decide ((Corpus.quotient (255 : Int32) (256 : Int32)) = some (0 : Int32))
-- remainder
#guard decide ((Corpus.remainder (0 : UInt16) (1 : UInt16)) = some (0 : UInt16))
#guard decide ((Corpus.remainder (1 : UInt16) (2 : UInt16)) = some (1 : UInt16))
#guard decide ((Corpus.remainder (2 : UInt16) (3 : UInt16)) = some (2 : UInt16))
#guard decide ((Corpus.remainder (3 : UInt16) (32767 : UInt16)) = some (3 : UInt16))
#guard decide ((Corpus.remainder (32767 : UInt16) (65534 : UInt16)) = some (32767 : UInt16))
#guard decide ((Corpus.remainder (65534 : UInt16) (65535 : UInt16)) = some (65534 : UInt16))
#guard decide ((Corpus.remainder (65535 : UInt16) (100 : UInt16)) = some (35 : UInt16))
#guard decide ((Corpus.remainder (100 : UInt16) (255 : UInt16)) = some (100 : UInt16))
#guard decide ((Corpus.remainder (255 : UInt16) (256 : UInt16)) = some (255 : UInt16))
#guard (Corpus.remainder (256 : UInt16) (0 : UInt16)).isNone
#guard decide ((Corpus.remainder (0 : UInt16) (1 : UInt16)) = some (0 : UInt16))
#guard decide ((Corpus.remainder (1 : UInt16) (2 : UInt16)) = some (1 : UInt16))
-- half
#guard decide ((Corpus.half (-128 : Int8)) = (-64 : Int8))
#guard decide ((Corpus.half (-127 : Int8)) = (-63 : Int8))
#guard decide ((Corpus.half (-1 : Int8)) = (0 : Int8))
#guard decide ((Corpus.half (0 : Int8)) = (0 : Int8))
#guard decide ((Corpus.half (1 : Int8)) = (0 : Int8))
#guard decide ((Corpus.half (2 : Int8)) = (1 : Int8))
#guard decide ((Corpus.half (3 : Int8)) = (1 : Int8))
#guard decide ((Corpus.half (63 : Int8)) = (31 : Int8))
#guard decide ((Corpus.half (126 : Int8)) = (63 : Int8))
#guard decide ((Corpus.half (127 : Int8)) = (63 : Int8))
#guard decide ((Corpus.half (100 : Int8)) = (50 : Int8))
#guard decide ((Corpus.half (-128 : Int8)) = (-64 : Int8))
-- shift_left
#guard decide ((Corpus.shift_left (0 : UInt32) (1 : UInt8)) = some (0 : UInt32))
#guard decide ((Corpus.shift_left (1 : UInt32) (2 : UInt8)) = some (4 : UInt32))
#guard decide ((Corpus.shift_left (2 : UInt32) (3 : UInt8)) = some (16 : UInt32))
#guard (Corpus.shift_left (3 : UInt32) (127 : UInt8)).isNone
#guard (Corpus.shift_left (2147483647 : UInt32) (254 : UInt8)).isNone
#guard (Corpus.shift_left (4294967294 : UInt32) (255 : UInt8)).isNone
#guard (Corpus.shift_left (4294967295 : UInt32) (100 : UInt8)).isNone
#guard decide ((Corpus.shift_left (100 : UInt32) (0 : UInt8)) = some (100 : UInt32))
#guard decide ((Corpus.shift_left (255 : UInt32) (1 : UInt8)) = some (510 : UInt32))
#guard decide ((Corpus.shift_left (256 : UInt32) (2 : UInt8)) = some (1024 : UInt32))
#guard decide ((Corpus.shift_left (65535 : UInt32) (3 : UInt8)) = some (524280 : UInt32))
#guard (Corpus.shift_left (65536 : UInt32) (127 : UInt8)).isNone
-- shift_right
#guard decide ((Corpus.shift_right (-9223372036854775808 : Int64) (1 : UInt32)) = some (-4611686018427387904 : Int64))
#guard decide ((Corpus.shift_right (-9223372036854775807 : Int64) (2 : UInt32)) = some (-2305843009213693952 : Int64))
#guard decide ((Corpus.shift_right (-1 : Int64) (3 : UInt32)) = some (-1 : Int64))
#guard (Corpus.shift_right (0 : Int64) (2147483647 : UInt32)).isNone
#guard (Corpus.shift_right (1 : Int64) (4294967294 : UInt32)).isNone
#guard (Corpus.shift_right (2 : Int64) (4294967295 : UInt32)).isNone
#guard (Corpus.shift_right (3 : Int64) (100 : UInt32)).isNone
#guard (Corpus.shift_right (4611686018427387903 : Int64) (255 : UInt32)).isNone
#guard (Corpus.shift_right (9223372036854775806 : Int64) (256 : UInt32)).isNone
#guard (Corpus.shift_right (9223372036854775807 : Int64) (65535 : UInt32)).isNone
#guard (Corpus.shift_right (100 : Int64) (65536 : UInt32)).isNone
#guard decide ((Corpus.shift_right (255 : Int64) (0 : UInt32)) = some (255 : Int64))
-- top_byte
#guard decide ((Corpus.top_byte (0 : UInt32)) = (0 : UInt8))
#guard decide ((Corpus.top_byte (1 : UInt32)) = (0 : UInt8))
#guard decide ((Corpus.top_byte (2 : UInt32)) = (0 : UInt8))
#guard decide ((Corpus.top_byte (3 : UInt32)) = (0 : UInt8))
#guard decide ((Corpus.top_byte (2147483647 : UInt32)) = (127 : UInt8))
#guard decide ((Corpus.top_byte (4294967294 : UInt32)) = (255 : UInt8))
#guard decide ((Corpus.top_byte (4294967295 : UInt32)) = (255 : UInt8))
#guard decide ((Corpus.top_byte (100 : UInt32)) = (0 : UInt8))
#guard decide ((Corpus.top_byte (255 : UInt32)) = (0 : UInt8))
#guard decide ((Corpus.top_byte (256 : UInt32)) = (0 : UInt8))
#guard decide ((Corpus.top_byte (65535 : UInt32)) = (0 : UInt8))
#guard decide ((Corpus.top_byte (65536 : UInt32)) = (0 : UInt8))
-- mask
#guard decide ((Corpus.mask (0 : UInt16) (1 : UInt16)) = (65535 : UInt16))
#guard decide ((Corpus.mask (1 : UInt16) (2 : UInt16)) = (65535 : UInt16))
#guard decide ((Corpus.mask (2 : UInt16) (3 : UInt16)) = (65535 : UInt16))
#guard decide ((Corpus.mask (3 : UInt16) (32767 : UInt16)) = (65535 : UInt16))
#guard decide ((Corpus.mask (32767 : UInt16) (65534 : UInt16)) = (65535 : UInt16))
#guard decide ((Corpus.mask (65534 : UInt16) (65535 : UInt16)) = (65535 : UInt16))
#guard decide ((Corpus.mask (65535 : UInt16) (100 : UInt16)) = (65535 : UInt16))
#guard decide ((Corpus.mask (100 : UInt16) (255 : UInt16)) = (65535 : UInt16))
#guard decide ((Corpus.mask (255 : UInt16) (256 : UInt16)) = (65535 : UInt16))
#guard decide ((Corpus.mask (256 : UInt16) (0 : UInt16)) = (65535 : UInt16))
#guard decide ((Corpus.mask (0 : UInt16) (1 : UInt16)) = (65535 : UInt16))
#guard decide ((Corpus.mask (1 : UInt16) (2 : UInt16)) = (65535 : UInt16))
-- set_bit
#guard decide ((Corpus.set_bit (0 : UInt8) (1 : UInt8)) = some (2 : UInt8))
#guard decide ((Corpus.set_bit (1 : UInt8) (2 : UInt8)) = some (5 : UInt8))
#guard decide ((Corpus.set_bit (2 : UInt8) (3 : UInt8)) = some (10 : UInt8))
#guard (Corpus.set_bit (3 : UInt8) (127 : UInt8)).isNone
#guard (Corpus.set_bit (127 : UInt8) (254 : UInt8)).isNone
#guard (Corpus.set_bit (254 : UInt8) (255 : UInt8)).isNone
#guard (Corpus.set_bit (255 : UInt8) (100 : UInt8)).isNone
#guard decide ((Corpus.set_bit (100 : UInt8) (0 : UInt8)) = some (101 : UInt8))
#guard decide ((Corpus.set_bit (0 : UInt8) (1 : UInt8)) = some (2 : UInt8))
#guard decide ((Corpus.set_bit (1 : UInt8) (2 : UInt8)) = some (5 : UInt8))
#guard decide ((Corpus.set_bit (2 : UInt8) (3 : UInt8)) = some (10 : UInt8))
#guard (Corpus.set_bit (3 : UInt8) (127 : UInt8)).isNone
-- 96 vectors, 20 expected faults
