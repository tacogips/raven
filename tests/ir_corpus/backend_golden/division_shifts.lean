-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: tests/ir_corpus/valid/division_shifts.odin
-- source-file: division_shifts.odin sha256=090476d6872f8ac30112169f5d2c9c2bf921c8b152a2cc4cc86bcf6edc686a0b
-- overflow-default: wrap
-- body-sha256: 28fd2c67c46685cc3f283b2c8ad55055067494f1351cbd2c20fa3f00def0fadf
set_option linter.unusedVariables false
namespace Corpus

def raven_ofint_i8 (i : Int) : Int8 := Int8.ofInt i
def raven_ofint_i32 (i : Int) : Int32 := Int32.ofInt i
def raven_div_i32 (a b : Int32) : Option Int32 := if b = 0 then none else if a.toInt = (-2147483648) ∧ b.toInt = -1 then none else some (raven_ofint_i32 (Int.tdiv a.toInt b.toInt))
def raven_ofint_i64 (i : Int) : Int64 := Int64.ofInt i
def raven_shr_raw_i64 (a : Int64) (n : Int) : Int64 := raven_ofint_i64 (a.toInt / 2 ^ n.toNat)
def raven_shr_i64 (a : Int64) (n : Int) : Option Int64 := if 0 ≤ n ∧ n < 64 then some (raven_shr_raw_i64 a n) else none
def raven_ofint_u8 (i : Int) : UInt8 := UInt8.ofNat (i % 256).toNat
def raven_shl_raw_u8 (a : UInt8) (n : Int) : UInt8 := raven_ofint_u8 ((a.toNat : Int) * 2 ^ n.toNat)
def raven_shl_u8 (a : UInt8) (n : Int) : Option UInt8 := if 0 ≤ n ∧ n < 8 then some (raven_shl_raw_u8 a n) else none
def raven_ofint_u16 (i : Int) : UInt16 := UInt16.ofNat (i % 65536).toNat
def raven_rem_u16 (a b : UInt16) : Option UInt16 := if b = 0 then none else some (a % b)
def raven_ofint_u32 (i : Int) : UInt32 := UInt32.ofNat (i % 4294967296).toNat
def raven_shl_raw_u32 (a : UInt32) (n : Int) : UInt32 := raven_ofint_u32 ((a.toNat : Int) * 2 ^ n.toNat)
def raven_shr_raw_u32 (a : UInt32) (n : Int) : UInt32 := raven_ofint_u32 ((a.toNat : Int) / 2 ^ n.toNat)
def raven_shl_u32 (a : UInt32) (n : Int) : Option UInt32 := if 0 ≤ n ∧ n < 32 then some (raven_shl_raw_u32 a n) else none

-- division_shifts.odin:6:1
-- fault site division_shifts.odin:7:12: Div_Nonzero (i32)
-- fault site division_shifts.odin:7:12: Div_No_Overflow (i32)
def quotient (a : Int32) (b : Int32) : Option Int32 := do
  let t1 ← (raven_div_i32 a b)
  return t1
-- proof obligation: a call of quotient does not fault
def quotient_no_fault (a : Int32) (b : Int32) : Prop := (Corpus.quotient a b).isSome = true

-- division_shifts.odin:10:1
-- fault site division_shifts.odin:11:12: Div_Nonzero (u16)
def remainder (a : UInt16) (b : UInt16) : Option UInt16 := do
  let t1 ← (raven_rem_u16 a b)
  return t1
-- proof obligation: a call of remainder does not fault
def remainder_no_fault (a : UInt16) (b : UInt16) : Prop := (Corpus.remainder a b).isSome = true

-- division_shifts.odin:14:1
-- fault site division_shifts.odin:15:12: Div_Nonzero (i8)
-- fault site division_shifts.odin:15:12: Div_No_Overflow (i8)
def half (a : Int8) : Int8 := Id.run do
  return (raven_ofint_i8 (Int.tdiv a.toInt 2))

-- division_shifts.odin:18:1
-- fault site division_shifts.odin:19:12: Shift_In_Range (u32)
def shift_left (a : UInt32) (n : UInt8) : Option UInt32 := do
  let t1 ← (raven_shl_u32 a (n.toNat : Int))
  return t1
-- proof obligation: a call of shift_left does not fault
def shift_left_no_fault (a : UInt32) (n : UInt8) : Prop := (Corpus.shift_left a n).isSome = true

-- division_shifts.odin:22:1
-- fault site division_shifts.odin:23:12: Shift_In_Range (i64)
def shift_right (a : Int64) (n : UInt32) : Option Int64 := do
  let t1 ← (raven_shr_i64 a (n.toNat : Int))
  return t1
-- proof obligation: a call of shift_right does not fault
def shift_right_no_fault (a : Int64) (n : UInt32) : Prop := (Corpus.shift_right a n).isSome = true

-- division_shifts.odin:26:1
-- fault site division_shifts.odin:27:15: Shift_In_Range (u32)
def top_byte (a : UInt32) : UInt8 := Id.run do
  return (raven_ofint_u8 ((raven_shr_raw_u32 a 24).toNat : Int))

-- division_shifts.odin:30:1
def mask (a : UInt16) (b : UInt16) : UInt16 := Id.run do
  return ((((a &&& b) ||| (a ^^^ b)) ||| (a &&& ~~~b)) ||| (~~~a))

-- division_shifts.odin:34:1
-- fault site division_shifts.odin:35:16: Shift_In_Range (u8)
def set_bit (x : UInt8) (bit : UInt8) : Option UInt8 := do
  let t2 ← (do let x1 ← (raven_shl_u8 (1 : UInt8) (bit.toNat : Int)); pure (x ||| x1))
  return t2
-- proof obligation: a call of set_bit does not fault
def set_bit_no_fault (x : UInt8) (bit : UInt8) : Prop := (Corpus.set_bit x bit).isSome = true

end Corpus
