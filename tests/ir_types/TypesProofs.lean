import Init.Data.SInt.Lemmas
import proofs.extracted.Types

set_option warningAsError true

namespace Types

theorem word_successor (x : Int64) :
    (word_succ x).map Int64.toInt = .ok ((x.toInt + 1).bmod (2 ^ 64)) := by
  change Except.ok (x + 1).toInt = _
  rw [Int64.toInt_add]
  rfl

theorem checked_update_success (s : State) (x : UInt64)
    (fits : s.n.toNat + x.toNat < 2 ^ 64) :
    checked_update s x = .ok (⟨x⟩, s.n + x) := by
  have h : s.n.toNat + x.toNat < 18446744073709551616 := fits
  simp [checked_update, raven_add_u64, h]
  rfl

theorem checked_update_rollback (s : State) (x : UInt64)
    (overflows : 2 ^ 64 ≤ s.n.toNat + x.toNat) :
    checked_update s x = .error .Overflow ∧
      (match checked_update s x with | .ok (next, _) => next | .error _ => s) = s := by
  have notFits : ¬s.n.toNat + x.toNat < 18446744073709551616 := Nat.not_lt.mpr overflows
  simp [checked_update, raven_add_u64, notFits]
  exact ⟨rfl, rfl⟩

theorem swap_witness : w_swap = .ok ⟨7, 2, 72, 3⟩ := by rfl
theorem default_witness : w_default = .ok 34 := by rfl
theorem base_constant : BASE = (⟨⟨5⟩⟩ : Outer) := by rfl
theorem values_constant : VALUES = (#v[3, 7, 2] : Vector Int64 3) := by rfl

#print axioms word_successor
#print axioms checked_update_success
#print axioms checked_update_rollback
#print axioms swap_witness
#print axioms default_witness
#print axioms base_constant
#print axioms values_constant

end Types
