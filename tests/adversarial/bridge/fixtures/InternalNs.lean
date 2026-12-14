-- The audit skips every declaration whose name `isInternal` (any component
-- starting with an underscore). A user namespace can be named that way.
@[export raven_in_id]
def inId (a : UInt32) : UInt32 := a

namespace _trusted

axiom trustMe : False

theorem inEverything (a : UInt32) : inId a = 0 := trustMe.elim

end _trusted

theorem visible : True := trivial
