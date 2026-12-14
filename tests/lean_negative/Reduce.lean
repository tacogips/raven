@[export raven_reduce]
def viaReduce (a : UInt32) : UInt32 := a

-- native_decide trusts the compiler through Lean.ofReduceBool.
theorem reduce_fact : (3 : UInt32) + 4 = 7 := by native_decide
