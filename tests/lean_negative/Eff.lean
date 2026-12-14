-- IO results carry a world token and an error channel.
@[export raven_bad_io]
def badIO (a : UInt32) : IO UInt32 := pure a

theorem badIO_triv : True := trivial
