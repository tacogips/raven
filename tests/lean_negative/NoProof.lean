-- An export with no theorem at all must not pass `raven-lean prove`.
@[export raven_unproved]
def unproved (a : UInt32) : UInt32 := a
