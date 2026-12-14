structure Pair where
  a : UInt32
  b : UInt32

-- A structure result is a heap object, not a scalar.
@[export raven_bad_struct]
def badStruct (a : UInt32) : Pair := { a := a, b := a }

theorem badStruct_a (a : UInt32) : (badStruct a).a = a := rfl
