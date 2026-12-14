-- Independent proof about the extracted RecursionUnbounded module (package 06).
-- gcd_unbounded has no explicit bound: its termination rests on the `decreases b` measure, which the
-- extraction turns into a Lean well-founded recursion. This file proves it total and correct for every
-- input (no Bound_Exceeded, no Measure_* fault), equal to Nat.gcd. No sorry / axiom / native_decide.
import proofs.extracted.RecursionUnbounded
open RecursionUnbounded

theorem hn (k : Nat) : ¬ ((k : Int) < 0) := by omega

theorem hmeas (a b : UInt32) : gcd_unbounded__measure a b = .ok (b.toNat : Int) := rfl

theorem hm (a b : UInt32) : gcd_unbounded__m a b = b.toNat := by
  simp [gcd_unbounded__m, hmeas]

theorem gcd_w_eq (a b : UInt32) :
    gcd_unbounded__w a b = .ok (UInt32.ofNat (Nat.gcd a.toNat b.toNat)) := by
  induction h : b.toNat using Nat.strongRecOn generalizing a b with
  | _ n ih =>
    rw [gcd_unbounded__w]
    by_cases hb : b = 0
    · subst hb
      have : n = 0 := by simpa using h.symm
      subst this
      simp
      rfl
    · have hb' : b.toNat ≠ 0 := by
        intro h0; apply hb; exact UInt32.toNat_inj.mp (by simpa using h0)
      have hrem : raven_rem_u32 a b = .ok (a % b) := by simp [raven_rem_u32, hb]
      have hlt : (a % b).toNat < b.toNat := by
        rw [UInt32.toNat_mod]; exact Nat.mod_lt _ (Nat.pos_of_ne_zero hb')
      have hlt' : gcd_unbounded__m b (a % b) < gcd_unbounded__m a b := by
        rw [hm, hm]; exact hlt
      have := ih (a % b).toNat (by omega) b (a % b) rfl
      simp only [hb, hrem, hmeas, bind, Except.bind, decide_false, Bool.false_eq_true, ↓reduceIte]
      simp only [hn, ↓reduceIte, hlt', ↓reduceDIte, this]
      congr 2
      rw [UInt32.toNat_mod, ← h, Nat.gcd_comm a.toNat, Nat.gcd_rec b.toNat a.toNat, Nat.gcd_comm]

theorem gcd_unbounded_total (a b : UInt32) :
    gcd_unbounded a b = .ok (UInt32.ofNat (Nat.gcd a.toNat b.toNat)) := by
  unfold gcd_unbounded
  simp [hmeas, hn, gcd_w_eq, bind, Except.bind]

#print axioms gcd_unbounded_total
