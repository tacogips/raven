-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: tests/ir_corpus/valid/pkg_two_files
-- source-file: logic.odin sha256=6cf5a6c11c8f71a0a5b87de5bd04157248f7a977a60d17defb813f16b187146b
-- source-file: types.odin sha256=c277c670bbcc7ca758b6627bb84c4aed4281048ad7b5acc8fd44fe939f472ce3
-- overflow-default: wrap
-- body-sha256: 0588a65ee990ef870e661ffc8f16ea882a085addca61fc64811bba6b68b2fb52
set_option linter.unusedVariables false
namespace Corpus

-- types.odin:5:1
inductive Phase where
  | Idle
  | Busy
  | Done
  deriving Repr, DecidableEq, Inhabited
def Phase.value : Phase → Int
  | Phase.Idle => 0
  | Phase.Busy => 1
  | Phase.Done => 2

-- types.odin:11:1
structure Job where
  phase : Phase
  left : UInt8
  deriving Repr, DecidableEq, Inhabited

-- logic.odin:3:1
def start (j : Job) (work : UInt8) : Job := Id.run do
  let mut j := j
  if ((decide (j.phase = Phase.Idle)) && (decide (work > (0 : UInt8)))) then
    j := { j with phase := Phase.Busy }
    j := { j with left := work }
  return j

-- logic.odin:10:1
def tick (j : Job) : (Job × Bool) := Id.run do
  let mut j := j
  if (decide (j.phase ≠ Phase.Busy)) then
    return (j, false)
  j := { j with left := (j.left - (1 : UInt8)) }
  if (decide (j.left = (0 : UInt8))) then
    j := { j with phase := Phase.Done }
  return (j, true)

-- logic.odin:21:1
def finished (j : Job) : Bool := Id.run do
  return (decide (j.phase = Phase.Done))

end Corpus
