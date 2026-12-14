-- Independent proofs about the extracted BorrowedWriteback module (package 09).
-- Not generated: written by hand against the generated definitions. No sorry / axiom / native_decide.
import proofs.extracted.BorrowedWriteback
open BorrowedWriteback

/-- A zero divisor never yields a result: the faulting call returns no state at all (atomic rollback
    holds by construction, because a fault is `Except.error`). -/
theorem fault_mid_borrow_zero_never_ok (s : Table) (i : UInt32) (t : Table) :
    fault_mid_borrow s i 0 ≠ .ok t := by
  unfold fault_mid_borrow
  simp only [raven_div_u32, bind, Except.bind, pure, Except.pure]
  intro hc
  split at hc <;> try contradiction
  split at hc <;> try contradiction

/-- With an in-range index and a counter that does not overflow, the fault is exactly Div_By_Zero. -/
theorem fault_mid_borrow_zero_fault (s : Table) (i : UInt32) (hi : i.toNat < 4)
    (hov : (s.slots[i.toNat]'hi).hits.toNat + 1 < 4294967296) :
    fault_mid_borrow s i 0 = .error .Div_By_Zero := by
  have hi' : (i.toNat : Int) < 4 := by omega
  unfold fault_mid_borrow
  simp [raven_div_u32, raven_vget, raven_add_u32, hi', hov, bind, Except.bind]

/-- An out-of-range slot index faults with Index_OOB before anything is written. -/
theorem bump_or_abort_oob (s : Table) (i lim : UInt32) (h : 4 ≤ i.toNat) :
    bump_or_abort s i lim = .error .Index_OOB := by
  have hi' : ¬ ((i.toNat : Int) < 4) := by omega
  unfold bump_or_abort
  simp [raven_vget, hi', bind, Except.bind]

#print axioms fault_mid_borrow_zero_never_ok
#print axioms fault_mid_borrow_zero_fault
#print axioms bump_or_abort_oob

/-- The exact domain of a successful update, including the intermediate increment
    whose result is overwritten by the quotient. -/
theorem fault_mid_borrow_safe_iff (s : Table) (i d : UInt32) :
    fault_mid_borrow_no_fault s i d ↔
      ∃ hi : i.toNat < 4, (s.slots[i.toNat]'hi).hits.toNat + 1 < 4294967296 ∧ d ≠ 0 := by
  unfold fault_mid_borrow_no_fault fault_mid_borrow
  by_cases hi : i.toNat < 4
  · have hi' : (i.toNat : Int) < 4 := by omega
    by_cases hov : (s.slots[i.toNat]'hi).hits.toNat + 1 < 4294967296
    · by_cases hd : d = 0 <;>
        simp [raven_vget, raven_vset, raven_add_u32, raven_div_u32, hi, hi', hov, hd,
              bind, Except.bind, pure, Except.pure, Except.toBool]
    · simp [raven_vget, raven_add_u32, hi', hov, bind, Except.bind, Except.toBool]
  · have hi' : ¬ ((i.toNat : Int) < 4) := by omega
    simp [raven_vget, hi, hi', bind, Except.bind, Except.toBool]

#print axioms fault_mid_borrow_safe_iff
