-- Nat is an arbitrary-precision lean_object*; it must not cross the scalar ABI.
@[export raven_bad_nat]
def badNat (a b : Nat) : Nat := a + b

theorem badNat_comm (a b : Nat) : badNat a b = badNat b a := Nat.add_comm a b
