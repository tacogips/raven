@[export raven_false]
def falsy (a : UInt32) : UInt32 := a

theorem falsy_wrong (a : UInt32) : falsy a = a + 1 := by
  simp [falsy]
