-- Two declarations must not share one C symbol.
@[export raven_dup]
def dupA (a : UInt32) : UInt32 := a

@[export raven_dup]
def dupB (a : UInt32) : UInt32 := a + 1

theorem dupA_id (a : UInt32) : dupA a = a := rfl
