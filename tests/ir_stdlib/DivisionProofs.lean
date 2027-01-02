import StdlibModel
open StdlibModel

theorem quotient_three (x : UInt8) :
    (quotient x).map UInt8.toNat = .ok (x.toNat / 3) := by
  change (Except.ok ((x / 3).toNat) : Except RavenFault Nat) = _
  rw [UInt8.toNat_div] <;> rfl

theorem remainder_three (x : UInt8) :
    (remainder x).map UInt8.toNat = .ok (x.toNat % 3) := by
  change (Except.ok ((x % 3).toNat) : Except RavenFault Nat) = _
  rw [UInt8.toNat_mod] <;> rfl
