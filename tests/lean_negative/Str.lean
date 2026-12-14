@[export raven_bad_string]
def badString (s : String) : UInt32 := s.length.toUInt32

theorem badString_triv : True := trivial
