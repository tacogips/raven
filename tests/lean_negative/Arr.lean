@[export raven_bad_array]
def badArray (a : Array UInt8) : UInt32 := a.size.toUInt32

theorem badArray_triv : True := trivial
