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


theorem may_reuse_program_eq (fresh : Bool) (now : Inputs) (r : Record) (named found : Product) :
    may_reuse_program fresh now r named found = (may_reuse fresh now r && decide (named.size ≠ 0) &&
      decide (named.size = found.size) && same_digest named.digest found.digest) := rfl

/-- A stored program stands for a compilation only without --fresh, with every input known, from an
intact record of a successful compilation of exactly this key, and when the stored file is the
program that the record names. -/
theorem program_reuse_iff (fresh : Bool) (now : Inputs) (r : Record) (named found : Product) :
    may_reuse_program fresh now r named found = true ↔
      fresh = false ∧ now.known = true ∧ r.intact = true ∧ r.format = FORMAT ∧
        r.outcome = Outcome.Passed ∧ r.key = now.key ∧ named.size ≠ 0 ∧ named = found := by
  change (may_reuse fresh now r && decide (named.size ≠ 0) &&
    decide (named.size = found.size) && same_digest named.digest found.digest) = true ↔ _
  cases named; cases found
  simp only [Bool.and_eq_true, reuse_iff, same_digest_iff, decide_eq_true_eq, Product.mk.injEq]
  constructor
  · rintro ⟨⟨⟨⟨a, b, c, d, e, f⟩, g⟩, h⟩, i⟩; exact ⟨a, b, c, d, e, f, g, i, h⟩
  · rintro ⟨a, b, c, d, e, f, g, i, h⟩; exact ⟨⟨⟨⟨a, b, c, d, e, f⟩, g⟩, h⟩, i⟩

/-- A missing program (size 0) is never reused, whatever the record says. -/
theorem missing_program_compiles (fresh : Bool) (now : Inputs) (r : Record) (named : Product) (d : Digest) :
    may_reuse_program fresh now r named { digest := d, size := 0 } = false := by
  apply Bool.eq_false_iff.mpr
  intro h
  obtain ⟨_, _, _, _, _, _, n, e⟩ := (program_reuse_iff _ _ _ _ _).mp h
  exact n (by rw [e])

/-- What was recorded after a compilation is reused exactly by a caller with the same key that finds
the same program. -/
theorem compiled_program_reused_iff (before later now : Inputs) (code : Int32) (named found : Product)
    (s : may_store (outcome_of code) before later = true) (n : named.size ≠ 0) :
    may_reuse_program false now (record_of (outcome_of code) before) named found = true ↔
      now.known = true ∧ now.key = later.key ∧ named = found := by
  rw [program_reuse_iff]
  have k := stored_pass_reused_iff before later now code s
  rw [reuse_iff] at k
  constructor
  · rintro ⟨a, b, c, d, e, f, _, g⟩
    have := k.mp ⟨a, b, c, d, e, f⟩; exact ⟨this.1, this.2, g⟩
  · rintro ⟨a, b, g⟩
    obtain ⟨a, b, c, d, e, f⟩ := k.mpr ⟨a, b⟩; exact ⟨a, b, c, d, e, f, n, g⟩

/-- A program is only added when the exact sum stays within the limit. -/
theorem fits_iff (used size limit : UInt64) :
    fits used size limit = true ↔ used.toNat + size.toNat ≤ limit.toNat := by
  have e : fits used size limit = (decide (size ≤ limit) && decide (used ≤ limit - size)) := rfl
  rw [e]
  simp only [Bool.and_eq_true, decide_eq_true_eq]
  constructor
  · rintro ⟨a, b⟩
    have s := UInt64.toNat_sub_of_le _ _ a
    have a' := UInt64.le_iff_toNat_le.mp a
    have b' := UInt64.le_iff_toNat_le.mp b
    omega
  · intro h
    have a : size ≤ limit := UInt64.le_iff_toNat_le.mpr (by omega)
    have s := UInt64.toNat_sub_of_le _ _ a
    exact ⟨a, UInt64.le_iff_toNat_le.mpr (by omega)⟩

theorem held_never_removed (printed : Bool) (now at_ : UInt64) :
    may_remove true printed now at_ = false := rfl

/-- A printed path stays for the hour, also when the clock went back. -/
theorem printed_kept (held : Bool) (now at_ : UInt64) (h : now.toNat < at_.toNat + 3600) :
    may_remove held true now at_ = false := by
  have k : handed_out now at_ = true := by
    change (decide (at_ ≥ now) || decide ((now - at_) < (3600 : UInt64))) = true
    by_cases a : now ≤ at_
    · simp [a]
    · have b : at_ ≤ now := UInt64.le_iff_toNat_le.mpr (by
        have c : ¬ now.toNat ≤ at_.toNat := fun x => a (UInt64.le_iff_toNat_le.mpr x)
        omega)
      have s := UInt64.toNat_sub_of_le _ _ b
      have c : now - at_ < 3600 := UInt64.lt_iff_toNat_lt.mpr (by
        have : (3600 : UInt64).toNat = 3600 := rfl
        omega)
      simp [c]
  have e : may_remove held true now at_ = (!held && !(true && handed_out now at_)) := rfl
  rw [e, k]; cases held <;> rfl

theorem roomy_iff (soft known : Bool) (free : UInt64) :
    roomy soft known free = true ↔ soft = true ∧ known = true ∧ 17179869184 ≤ free.toNat := by
  change (soft && known && decide ((17179869184 : UInt64) ≤ free)) = true ↔ _
  simp [UInt64.le_iff_toNat_le, and_assoc]

theorem spared_iff (room : Bool) (now at_ : UInt64) :
    spared room now at_ = true ↔ room = true ∧ now.toNat < at_.toNat + 14400 := by
  change (room && (decide (now ≤ at_) || decide (now - at_ < (14400 : UInt64)))) = true ↔ _
  simp only [Bool.and_eq_true, Bool.or_eq_true, decide_eq_true_eq]
  apply and_congr_right
  intro _
  by_cases h : now ≤ at_
  · have hn := UInt64.le_iff_toNat_le.mp h
    simp [h]
    omega
  · have hn : ¬ now.toNat ≤ at_.toNat := fun n => h (UInt64.le_iff_toNat_le.mpr n)
    have leNat : at_.toNat ≤ now.toNat := by omega
    have sub := UInt64.toNat_sub_of_le now at_ (UInt64.le_iff_toNat_le.mpr leNat)
    have bound : (14400 : UInt64).toNat = 14400 := rfl
    rw [UInt64.lt_iff_toNat_lt, sub, bound]
    simp only [h, false_or]
    omega

end ReuseRuleProofs
