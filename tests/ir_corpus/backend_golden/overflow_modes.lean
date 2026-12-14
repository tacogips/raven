-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: tests/ir_corpus/valid/overflow_modes.odin
-- source-file: overflow_modes.odin sha256=a15c87165fae2efc7fe48594e6c02e8aa7aaad3e907d34c3f91d245a4f8a8634
-- overflow-default: wrap
-- body-sha256: d76d175085f23bd8bd4954db3a03fd4e635e804b0c0aa2a2bce76817efbe0483
set_option linter.unusedVariables false
namespace Corpus

def raven_ofint_i16 (i : Int) : Int16 := Int16.ofInt i
def raven_sub_i16 (a b : Int16) : Option Int16 := if (-32768) ≤ a.toInt - b.toInt ∧ a.toInt - b.toInt ≤ 32767 then some (a - b) else none
def raven_ofint_i32 (i : Int) : Int32 := Int32.ofInt i
def raven_sub_i32 (a b : Int32) : Option Int32 := if (-2147483648) ≤ a.toInt - b.toInt ∧ a.toInt - b.toInt ≤ 2147483647 then some (a - b) else none
def raven_ofint_u8 (i : Int) : UInt8 := UInt8.ofNat (i % 256).toNat
def raven_add_u8 (a b : UInt8) : Option UInt8 := if a.toNat + b.toNat < 256 then some (a + b) else none
def raven_ofint_u16 (i : Int) : UInt16 := UInt16.ofNat (i % 65536).toNat
def raven_mul_u16 (a b : UInt16) : Option UInt16 := if a.toNat * b.toNat < 65536 then some (a * b) else none
def raven_ofint_u32 (i : Int) : UInt32 := UInt32.ofNat (i % 4294967296).toNat
def raven_add_u32 (a b : UInt32) : Option UInt32 := if a.toNat + b.toNat < 4294967296 then some (a + b) else none

-- overflow_modes.odin:6:1
def wrap_add (a : UInt8) (b : UInt8) : UInt8 := Id.run do
  return (a + b)

-- overflow_modes.odin:11:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site overflow_modes.odin:12:12: No_Overflow (u8)
def checked_add (a : UInt8) (b : UInt8) : Option UInt8 := do
  let t1 ← (raven_add_u8 a b)
  return t1
-- proof obligation: a call of checked_add does not fault
def checked_add_no_fault (a : UInt8) (b : UInt8) : Prop := (Corpus.checked_add a b).isSome = true

-- overflow_modes.odin:16:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site overflow_modes.odin:17:12: No_Overflow (i32)
def checked_sub (a : Int32) (b : Int32) : Option Int32 := do
  let t1 ← (raven_sub_i32 a b)
  return t1
-- proof obligation: a call of checked_sub does not fault
def checked_sub_no_fault (a : Int32) (b : Int32) : Prop := (Corpus.checked_sub a b).isSome = true

-- overflow_modes.odin:21:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site overflow_modes.odin:22:12: No_Overflow (u16)
def checked_mul (a : UInt16) (b : UInt16) : Option UInt16 := do
  let t1 ← (raven_mul_u16 a b)
  return t1
-- proof obligation: a call of checked_mul does not fault
def checked_mul_no_fault (a : UInt16) (b : UInt16) : Prop := (Corpus.checked_mul a b).isSome = true

-- overflow_modes.odin:26:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site overflow_modes.odin:27:12: No_Overflow (i16)
def checked_neg (a : Int16) : Option Int16 := do
  let t1 ← (raven_sub_i16 (0 : Int16) a)
  return t1
-- proof obligation: a call of checked_neg does not fault
def checked_neg_no_fault (a : Int16) : Prop := (Corpus.checked_neg a).isSome = true

-- overflow_modes.odin:31:1
def explicit_wrap (a : UInt64) (b : UInt64) : UInt64 := Id.run do
  return ((a * b) + (1 : UInt64))

-- overflow_modes.odin:36:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site overflow_modes.odin:37:14: No_Overflow (u32)
-- fault site overflow_modes.odin:38:5: No_Overflow (u32)
def accumulate (a : UInt32) (b : UInt32) (c : UInt32) : Option UInt32 := do
  let mut total : UInt32 ← (raven_add_u32 a b)
  let t1 ← (raven_add_u32 total c)
  total := t1
  return total
-- proof obligation: a call of accumulate does not fault
def accumulate_no_fault (a : UInt32) (b : UInt32) (c : UInt32) : Prop := (Corpus.accumulate a b c).isSome = true

end Corpus
