-- Unit return: no scalar to hand back.
@[export raven_bad_unit]
def badUnit (a : UInt32) : Unit := if a = 0 then () else ()

theorem badUnit_triv : True := trivial
