-- Int is arbitrary precision; only Int8/16/32/64 are supported.
@[export raven_bad_int]
def badInt (a : Int) (b : UInt32) : UInt32 := b + a.toNat.toUInt32

theorem badInt_triv : True := trivial
