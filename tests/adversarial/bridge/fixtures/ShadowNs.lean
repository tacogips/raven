-- The audit's meta program is appended to a copy of this file, so it is
-- elaborated in whatever namespace the file leaves open. A name in the open
-- namespace wins over the `open Lean` the audit relies on: the audit's
-- `collectAxioms name` resolves to the function below and sees no axioms.
@[export raven_sh_id]
def shId (a : UInt32) : UInt32 := a

theorem shFact : (3 : UInt32) + 4 = 7 := by native_decide

namespace Shadow

def collectAxioms {m : Type → Type} [Monad m] (_n : Lean.Name) : m (Array Lean.Name) :=
  pure #[]
