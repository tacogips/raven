-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: reuse/rule
-- source-file: rule.odin sha256=dae1f07b2cbb586d2dc6f9d686c5e7d27a18e2c945ba90ea183e852859bd311d
-- overflow-default: wrap
-- body-sha256: b7fd50137adb1022090ce67a1ef5773325e33ad7f8fe1b113b48e92afc77393c
set_option linter.unusedVariables false
namespace ReuseRule

-- rule.odin:16:1
inductive Outcome where
  | Unknown
  | Passed
  | Failed
  | No_Verdict
  deriving Repr, DecidableEq, Inhabited
def Outcome.value : Outcome → Int
  | Outcome.Unknown => 0
  | Outcome.Passed => 1
  | Outcome.Failed => 2
  | Outcome.No_Verdict => 3

-- rule.odin:9:1
structure Digest where
  a : UInt64
  b : UInt64
  c : UInt64
  d : UInt64
  deriving Repr, DecidableEq, Inhabited

-- rule.odin:23:1
structure Record where
  intact : Bool
  format : UInt32
  outcome : Outcome
  key : Digest
  deriving Repr, DecidableEq, Inhabited

-- rule.odin:30:1
structure Inputs where
  known : Bool
  key : Digest
  witness : Digest
  deriving Repr, DecidableEq, Inhabited

def FORMAT : UInt32 := (1 : UInt32)

-- rule.odin:36:1
def same_digest (x : Digest) (y : Digest) : Bool := Id.run do
  return ((((decide (x.a = y.a)) && (decide (x.b = y.b))) && (decide (x.c = y.c))) && (decide (x.d = y.d)))

-- rule.odin:40:1
def may_reuse (fresh : Bool) (now : Inputs) (record : Record) : Bool := Id.run do
  return ((((((!fresh) && now.known) && record.intact) && (decide (record.format = (1 : UInt32)))) && (decide (record.outcome = Outcome.Passed))) && (_root_.ReuseRule.same_digest record.key now.key))

-- rule.odin:46:1
def may_store (outcome : Outcome) (before : Inputs) (u_after : Inputs) : Bool := Id.run do
  return (((((decide (outcome = Outcome.Passed)) && before.known) && u_after.known) && (_root_.ReuseRule.same_digest before.key u_after.key)) && (_root_.ReuseRule.same_digest before.witness u_after.witness))

-- rule.odin:50:1
def record_of (outcome : Outcome) (before : Inputs) : Record := Id.run do
  return ({ intact := true, format := (1 : UInt32), outcome := outcome, key := before.key } : Record)

-- rule.odin:55:1
def outcome_of (code : Int32) : Outcome := Id.run do
  if (decide (code = (0 : Int32))) then
    return Outcome.Passed
  if (decide (code = (3 : Int32))) then
    return Outcome.No_Verdict
  return Outcome.Failed

-- rule.odin:66:1
def must_run (reusable : Bool) (product_wanted : Bool) : Bool := Id.run do
  return ((!reusable) || product_wanted)

end ReuseRule
