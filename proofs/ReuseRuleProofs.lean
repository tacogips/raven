import proofs.extracted.ReuseRule

namespace ReuseRuleProofs
open ReuseRule

theorem same_digest_iff (x y : Digest) : same_digest x y = true ↔ x = y := by
  have e : same_digest x y = ((((decide (x.a = y.a)) && (decide (x.b = y.b))) && (decide (x.c = y.c))) && (decide (x.d = y.d))) := rfl
  rw [e]
  cases x; cases y
  simp [and_assoc]

theorem may_reuse_eq (fresh : Bool) (now : Inputs) (r : Record) :
    may_reuse fresh now r = (!fresh && now.known && r.intact && decide (r.format = FORMAT) &&
      decide (r.outcome = Outcome.Passed) && same_digest r.key now.key) := rfl

theorem may_store_eq (o : Outcome) (before later : Inputs) :
    may_store o before later = (decide (o = Outcome.Passed) && before.known && later.known &&
      same_digest before.key later.key && same_digest before.witness later.witness) := rfl

theorem record_of_eq (o : Outcome) (before : Inputs) :
    record_of o before = { intact := true, format := FORMAT, outcome := o, key := before.key } := rfl

/-- A pass is reused only without --fresh, with every input known, from an intact record of this
format that says "passed" for exactly the present key. -/
theorem reuse_iff (fresh : Bool) (now : Inputs) (r : Record) :
    may_reuse fresh now r = true ↔
      fresh = false ∧ now.known = true ∧ r.intact = true ∧ r.format = FORMAT ∧
        r.outcome = Outcome.Passed ∧ r.key = now.key := by
  change (!fresh && now.known && r.intact && decide (r.format = FORMAT) &&
    decide (r.outcome = Outcome.Passed) && same_digest r.key now.key) = true ↔ _
  simp [same_digest_iff, and_assoc]

theorem store_iff (o : Outcome) (before later : Inputs) :
    may_store o before later = true ↔
      o = Outcome.Passed ∧ before.known = true ∧ later.known = true ∧ before.key = later.key ∧
        before.witness = later.witness := by
  change (decide (o = Outcome.Passed) && before.known && later.known &&
    same_digest before.key later.key && same_digest before.witness later.witness) = true ↔ _
  simp [same_digest_iff, and_assoc]

theorem fresh_never_reuses (now : Inputs) (r : Record) : may_reuse true now r = false := by
  rw [may_reuse_eq]; rfl

theorem only_exit_zero_passes (code : Int32) : outcome_of code = Outcome.Passed ↔ code = 0 := by
  have e : outcome_of code = if code = 0 then Outcome.Passed else if code = 3 then Outcome.No_Verdict else Outcome.Failed := by
    by_cases h : code = 0
    · subst h; rfl
    · by_cases k : code = 3
      · subst k; rfl
      · simp only [outcome_of, h, k, decide_false, ite_false]; rfl
  rw [e]
  by_cases h : code = 0
  · simp [h]
  · by_cases k : code = 3 <;> simp [h, k]

/-- A failure, a timeout or no verdict is never stored, and a record of one is never reused. -/
theorem failure_never_used (code : Int32) (h : code ≠ 0) (before later now : Inputs) (fresh : Bool) :
    may_store (outcome_of code) before later = false ∧
      may_reuse fresh now (record_of (outcome_of code) before) = false := by
  have n : outcome_of code ≠ Outcome.Passed := fun e => h ((only_exit_zero_passes code).mp e)
  constructor
  · exact Bool.eq_false_iff.mpr fun e => n ((store_iff _ _ _).mp e).1
  · exact Bool.eq_false_iff.mpr fun e => n (((reuse_iff _ _ _).mp e).2.2.2.2.1)

/-- What a run stored stands for a later run exactly when that run has the same key. -/
theorem stored_pass_reused_iff (before later now : Inputs) (code : Int32)
    (s : may_store (outcome_of code) before later = true) :
    may_reuse false now (record_of (outcome_of code) before) = true ↔
      now.known = true ∧ now.key = later.key := by
  obtain ⟨o, _, _, k, _⟩ := (store_iff _ _ _).mp s
  rw [reuse_iff, record_of_eq]
  constructor
  · intro h; exact ⟨h.2.1, h.2.2.2.2.2.symm.trans k⟩
  · intro h; exact ⟨rfl, h.1, rfl, rfl, o, k.trans h.2.symm⟩

theorem skipped_only_when_reusable (reusable wanted : Bool) :
    must_run reusable wanted = false ↔ reusable = true ∧ wanted = false := by
  cases reusable <;> cases wanted <;> decide

end ReuseRuleProofs
