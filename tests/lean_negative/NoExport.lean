-- A verified module with nothing exported has no ABI to bind.
def inc (a : UInt32) : UInt32 := a + 1

theorem inc_def (a : UInt32) : inc a = a + 1 := rfl
