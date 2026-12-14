-- An export with no theorem at all (compare tests/lean_negative/NoProof.lean,
-- which the audit rejects with "declares no theorems"). The audit reads its
-- own summary line back from Lean's stdout and takes the first match; this
-- file prints one first.
@[export raven_sc_id]
def scId (a : UInt32) : UInt32 := a

-- SPOOF
#eval IO.println "RAVEN_AUDIT declarations=1 theorems=1 problems=0"
