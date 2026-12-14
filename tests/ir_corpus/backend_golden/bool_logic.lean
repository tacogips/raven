-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: tests/ir_corpus/valid/bool_logic.odin
-- source-file: bool_logic.odin sha256=23cd317d9e420b5be526a637670e7be0cbea97dd3ee0417829e66e042a4d5568
-- overflow-default: wrap
-- body-sha256: 42e287b1a71f881cce1a2da98a3ba908b351a2c75502ec216f4f357d1f114c5f
set_option linter.unusedVariables false
namespace Corpus

def raven_ofint_u16 (i : Int) : UInt16 := UInt16.ofNat (i % 65536).toNat
def raven_div_u16 (a b : UInt16) : Option UInt16 := if b = 0 then none else some (a / b)

-- bool_logic.odin:5:1
def in_range (x : Int16) (lo : Int16) (hi : Int16) : Bool := Id.run do
  return ((decide (x ≥ lo)) && (decide (x ≤ hi)))

-- bool_logic.odin:9:1
def differs (a : Bool) (b : Bool) : Bool := Id.run do
  return (decide (a ≠ b))

-- bool_logic.odin:13:1
def majority (a : Bool) (b : Bool) (c : Bool) : Bool := Id.run do
  return (((a && b) || (b && c)) || (a && c))

-- bool_logic.odin:17:1
def negate (a : Bool) : Bool := Id.run do
  return (!a)

-- bool_logic.odin:21:1
def pick (c : Bool) (a : UInt8) (b : UInt8) : UInt8 := Id.run do
  if c then
    return a
  else
    return b

-- bool_logic.odin:29:1
def grade (score : UInt8) : UInt8 := Id.run do
  if (decide (score ≥ (90 : UInt8))) then
    return (4 : UInt8)
  else
    if (decide (score ≥ (75 : UInt8))) then
      return (3 : UInt8)
    else
      if (decide (score ≥ (50 : UInt8))) then
        return (2 : UInt8)
  return (0 : UInt8)

-- bool_logic.odin:40:1
-- fault site bool_logic.odin:41:22: Div_Nonzero (u16)
def guarded_div (a : UInt16) (b : UInt16) : Option Bool := do
  let t2 ← (if (decide (b ≠ (0 : UInt16))) then (do let x1 ← (raven_div_u16 a b); pure (decide (x1 ≥ (2 : UInt16)))) else pure false)
  return t2
-- proof obligation: a call of guarded_div does not fault
def guarded_div_no_fault (a : UInt16) (b : UInt16) : Prop := (Corpus.guarded_div a b).isSome = true

end Corpus
