-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: tests/ir_corpus/valid/pure_calls.odin
-- source-file: pure_calls.odin sha256=850b0f75deb961c72144d41647368ee01dfcbcf99d62cf9d14d3004169105099
-- overflow-default: wrap
-- body-sha256: 856746578dd3a56837368b99264b422f5cd8c473713bc02e1d3a1af964179202
set_option linter.unusedVariables false
namespace Corpus

def raven_ofint_i32 (i : Int) : Int32 := Int32.ofInt i
def raven_min {α : Type} [LE α] [DecidableRel (α := α) (· ≤ ·)] (a b : α) : α := if a ≤ b then a else b
def raven_max {α : Type} [LE α] [DecidableRel (α := α) (· ≤ ·)] (a b : α) : α := if a ≤ b then b else a

def SCALE : Int := 10
def OFFSET : Int32 := (-5 : Int32)
def LIMIT : UInt16 := (1000 : UInt16)

-- pure_calls.odin:9:1
def scale (x : UInt16) : UInt16 := Id.run do
  return (raven_min (x * (10 : UInt16)) (1000 : UInt16))

-- pure_calls.odin:13:1
def offset (x : UInt16) : Int32 := Id.run do
  return ((raven_ofint_i32 ((_root_.Corpus.scale x).toNat : Int)) + (-5 : Int32))

-- pure_calls.odin:17:1
def lo_hi (a : UInt8) (b : UInt8) : UInt8 := Id.run do
  return ((raven_max a b) - (raven_min a b))

-- pure_calls.odin:21:1
def squash (x : Int32) : Int32 := Id.run do
  return (raven_min (raven_max x (-100 : Int32)) (100 : Int32))

-- pure_calls.odin:25:1
def pipeline (x : UInt16) : Int32 := Id.run do
  let mut y : Int32 := (_root_.Corpus.offset x)
  return ((_root_.Corpus.squash y) + (_root_.Corpus.squash ((0 : Int32) - y)))

end Corpus
