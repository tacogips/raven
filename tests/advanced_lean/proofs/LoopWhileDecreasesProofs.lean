-- Independent proof about the extracted LoopWhileDecreases module (package 04).
-- A while loop whose `decreases` measure does not decrease is a fault, not a hang: with step 0 the
-- measure 8 - i stays 8, so strided_sum faults with Measure_Not_Decreasing for every array.
-- No sorry / axiom / native_decide.
import proofs.extracted.LoopWhileDecreases
open LoopWhileDecreases

theorem strided_sum_zero_step (arr : Vector UInt32 8) :
    strided_sum arr 0 = .error .Measure_Not_Decreasing := by
  have hlt : ∀ k : Nat, k % 18446744073709551616 < 18446744073709551616 :=
    fun k => Nat.mod_lt _ (by decide)
  have h : strided_sum__loop0 8 arr 0 0 0 = Except.error RavenFault.Measure_Not_Decreasing := by
    rw [strided_sum__loop0]
    simp [strided_sum__loop0_measure, strided_sum__loop0_body, raven_vget, raven_add_u64, raven_add_u32,
      raven_ofint_u64, bind, Except.bind, pure, Except.pure, throw, throwThe, MonadExcept.throw,
      MonadExceptOf.throw, hlt]
  simp [strided_sum, h, bind, Except.bind]

#print axioms strided_sum_zero_step
