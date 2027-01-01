-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: reuse/rule
-- source-file: program.odin sha256=c438850ba7cd1290dff5b12481731c53c94826c7188a8216029ca0f9b8bee63f
-- source-file: rule.odin sha256=dae1f07b2cbb586d2dc6f9d686c5e7d27a18e2c945ba90ea183e852859bd311d
-- overflow-default: wrap
-- body-sha256: 8c6ef27e54c7ed0fe6ece7748555354d7509fbf2d9fec0d7e349c7e987d140b9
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

-- program.odin:6:1
structure Product where
  digest : Digest
  size : UInt64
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

def HANDED_OUT : UInt64 := (3600 : UInt64)
def RECENT_USE : UInt64 := (14400 : UInt64)
def DISK_RESERVE : UInt64 := (17179869184 : UInt64)
def FORMAT : UInt32 := (1 : UInt32)

-- rule.odin:36:1
def same_digest (x : Digest) (y : Digest) : Bool := Id.run do
  return ((((decide (x.a = y.a)) && (decide (x.b = y.b))) && (decide (x.c = y.c))) && (decide (x.d = y.d)))

-- rule.odin:40:1
def may_reuse (fresh : Bool) (now : Inputs) (record : Record) : Bool := Id.run do
  return ((((((!fresh) && now.known) && record.intact) && (decide (record.format = (1 : UInt32)))) && (decide (record.outcome = Outcome.Passed))) && (_root_.ReuseRule.same_digest record.key now.key))

-- program.odin:12:1
def may_reuse_program (fresh : Bool) (now : Inputs) (record : Record) (named : Product) (found : Product) : Bool := Id.run do
  return ((((_root_.ReuseRule.may_reuse fresh now record) && (decide (named.size ≠ (0 : UInt64)))) && (decide (named.size = found.size))) && (_root_.ReuseRule.same_digest named.digest found.digest))

-- program.odin:16:1
def fits (used : UInt64) (size : UInt64) (limit : UInt64) : Bool := Id.run do
  return ((decide (size ≤ limit)) && (decide (used ≤ (limit - size))))

-- program.odin:23:1
def handed_out (now : UInt64) (u_at : UInt64) : Bool := Id.run do
  return ((decide (u_at ≥ now)) || (decide ((now - u_at) < (3600 : UInt64))))

-- program.odin:27:1
def may_remove (held : Bool) (printed : Bool) (now : UInt64) (u_at : UInt64) : Bool := Id.run do
  return ((!held) && (!(printed && (_root_.ReuseRule.handed_out now u_at))))

-- program.odin:35:1
def roomy (soft : Bool) (known : Bool) (free : UInt64) : Bool := Id.run do
  return ((soft && known) && (decide (free ≥ (17179869184 : UInt64))))

-- program.odin:39:1
def spared (roomy : Bool) (now : UInt64) (u_at : UInt64) : Bool := Id.run do
  return (roomy && ((decide (u_at ≥ now)) || (decide ((now - u_at) < (14400 : UInt64)))))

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
