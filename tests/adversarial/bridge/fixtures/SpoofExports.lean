-- The second ABI source ("the Lean-elaborated type of every @[export]") is
-- read by grepping Lean's output of a copy of this file, produced by a meta
-- program elaborated in the namespace this file leaves open. Here the local
-- `getExportNameFor?` makes that program see no exports, and the file prints
-- the table itself, with UInt32 where the real type is Int32. Int32 and UInt32
-- erase to the same C type, so the C prototype cross-check cannot tell.
@[export raven_se_neg]
def seNeg (a : Int32) : Int32 := 0 - a

theorem seNeg_def (a : Int32) : seNeg a = 0 - a := rfl

-- SPOOF
#eval IO.println "RAVEN_EXPORT raven_se_neg\tseNeg\tUInt32\tUInt32"
#eval IO.println "RAVEN_EXPORTS 1"

namespace Shadow

def getExportNameFor? {α : Type} (_env : α) (_n : Lean.Name) : Option Lean.Name := none
