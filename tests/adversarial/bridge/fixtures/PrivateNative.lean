-- `private` declarations get a `_private.…` name, which `isInternal` is true
-- for, so the audit never looks at them. This one trusts the compiler through
-- native_decide (the same proof as tests/lean_negative/Reduce.lean, which the
-- audit rejects when the theorem is public).
@[export raven_pn_id]
def pnId (a : UInt32) : UInt32 := a

private theorem hidden_fact : (3 : UInt32) + 4 = 7 := by native_decide

theorem visible : True := trivial
