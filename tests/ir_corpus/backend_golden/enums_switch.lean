-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: tests/ir_corpus/valid/enums_switch.odin
-- source-file: enums_switch.odin sha256=f697ce4cd96f439208075d13a73192d1f1d6a7dd66b4dd5b140c6a6b4f82135c
-- overflow-default: wrap
-- body-sha256: cf9274132b2f947a46614db8ab67c99e3255af1c0f5b051db26acf1c2f2919e4
set_option linter.unusedVariables false
namespace Corpus

def raven_ofint_u32 (i : Int) : UInt32 := UInt32.ofNat (i % 4294967296).toNat

-- enums_switch.odin:5:1
inductive Color where
  | Red
  | Green
  | Blue
  deriving Repr, DecidableEq, Inhabited
def Color.value : Color → Int
  | Color.Red => 0
  | Color.Green => 4
  | Color.Blue => 5

-- enums_switch.odin:11:1
inductive Signed where
  | Neg
  | Zero
  | Pos
  deriving Repr, DecidableEq, Inhabited
def Signed.value : Signed → Int
  | Signed.Neg => -2
  | Signed.Zero => 0
  | Signed.Pos => 2

-- enums_switch.odin:17:1
def to_code (c : Color) : UInt8 := Id.run do
  match c with
  | Color.Red =>
    return (1 : UInt8)
  | Color.Green =>
    return (2 : UInt8)
  | Color.Blue =>
    return (3 : UInt8)

-- enums_switch.odin:29:1
def next (c : Color) : Color := Id.run do
  match c with
  | Color.Red =>
    return Color.Green
  | Color.Green =>
    return Color.Blue
  | Color.Blue =>
    return Color.Red

-- enums_switch.odin:43:1
def sign_of (s : Signed) : Int16 := Id.run do
  match s with
  | Signed.Neg =>
    return (-1 : Int16)
  | Signed.Zero =>
    return (0 : Int16)
  | _ =>
    return (1 : Int16)

-- enums_switch.odin:54:1
def bucket (n : UInt16) : UInt8 := Id.run do
  if decide (n = (0 : UInt16)) then
    return (0 : UInt8)
  else if decide (n = (1 : UInt16)) || decide (n = (2 : UInt16)) || decide (n = (3 : UInt16)) then
    return (1 : UInt8)
  else
    return (2 : UInt8)

-- enums_switch.odin:65:1
def is_primary (c : Color) : Bool := Id.run do
  return ((decide (c = Color.Red)) || (decide (c = Color.Blue)))

-- enums_switch.odin:69:1
def as_number (c : Color) : UInt32 := Id.run do
  return (raven_ofint_u32 (Color.value c))

end Corpus
