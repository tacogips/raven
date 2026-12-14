import proofs.self.IrKernelProofs
import proofs.self.IrSemantics

/-!
Production linkage.  `IrSemantics` is an independent model of the IR; `IrKernelExtracted` is the
Lean extraction of the production kernel `ir/kernel/kernel.odin` that `ir/eval.odin` actually
calls.  This module proves that, on in-range operands, the model's operator semantics
(`IrSemantics.arith`) and the kernel's (`eval_add_s`, `eval_div_u`, ...) are the same function,
fault for fault and value for value, and that the model's commit rule is the kernel's
`tx_result_state`.  Both sides were written independently; the kernel side is the code that runs.
-/

open IrKernel IrKernelProofs

namespace KernelLink

open IrSemantics

def toK : Kind → Int_Kind
  | .i8 => .I8 | .i16 => .I16 | .i32 => .I32 | .i64 => .I64
  | .u8 => .U8 | .u16 => .U16 | .u32 => .U32 | .u64 => .U64

def toFK : Fault → Fault_Kind
  | .divZero => .Div_By_Zero
  | .divOverflow => .Div_Overflow
  | .shiftRange => .Shift_Range
  | .overflow => .Overflow

theorem toFK_ne_none (f : Fault) : toFK f ≠ .None := by cases f <;> simp [toFK]

theorem bits_agree (k : Kind) : k.bits = bitsSpec (toK k) := by cases k <;> rfl
theorem signed_agree (k : Kind) : k.signed = signedSpec (toK k) := by cases k <;> rfl
theorem lo_agree (k : Kind) : k.lo = loSpec (toK k) := by
  simp only [Kind.lo, loSpec, signed_agree, bits_agree]
theorem hi_agree (k : Kind) : k.hi = hiSpec (toK k) := by
  simp only [Kind.hi, hiSpec, signed_agree, bits_agree]

theorem wrap_signed (k : Kind) (hs : signedSpec (toK k) = true) (v : Int) :
    k.wrap v = v.bmod (2 ^ bitsSpec (toK k)) := by
  simp only [Kind.wrap, signed_agree, hs, ite_true, bits_agree]

theorem wrap_unsigned (k : Kind) (hs : signedSpec (toK k) = false) (v : Int) :
    k.wrap v = v % (2 ^ bitsSpec (toK k)) := by
  simp only [Kind.wrap, signed_agree, hs, Bool.false_eq_true, ite_false, bits_agree]

/-- Model result `r` against a kernel `Signed_Result`. -/
def MatchS (r : Res Int) (res : Signed_Result) : Prop :=
  match r with
  | .ok v => res.fault = .None ∧ res.u_value.toInt = v
  | .fault f => res.fault = toFK f

def MatchU (r : Res Int) (res : Unsigned_Result) : Prop :=
  match r with
  | .ok v => res.fault = .None ∧ (res.u_value.toNat : Int) = v
  | .fault f => res.fault = toFK f

-- ------------------------------------------------------------------ + - * (signed)

theorem matchS_checked (k : Kind) (r : Int) (res : Signed_Result) (h : CheckedS (toK k) r res) :
    MatchS (ovf k true r) res := by
  simp only [ovf, ite_true, lo_agree, hi_agree]
  rcases h with ⟨h1, h2, h3, h4⟩ | ⟨h1, h2⟩
  · simp only [h1, h2, and_self, ite_true]; exact ⟨h3, h4⟩
  · have hn : ¬(loSpec (toK k) ≤ r ∧ r ≤ hiSpec (toK k)) := by omega
    simp only [hn, ite_false]; exact h2

theorem matchS_wrap (k : Kind) (hs : signedSpec (toK k) = true) (r : Int) (res : Signed_Result)
    (h : WrapS (toK k) r res) : MatchS (ovf k false r) res := by
  simp only [ovf, Bool.false_eq_true, ite_false]
  exact ⟨h.1, by rw [h.2, wrap_signed k hs]⟩

theorem link_add_s (k : Kind) (c g : Bool) (a b : Int64) (ha : RangeS (toK k) a) (hb : RangeS (toK k) b) :
    MatchS (arith .add k c g a.toInt b.toInt)
      (eval_add_s (toK k) (if c then .Checked else .Wrap) a b) := by
  cases c
  · exact matchS_wrap k ha.1 _ _ (eval_add_s_wrap _ _ _)
  · exact matchS_checked k _ _ (eval_add_s_checked _ _ _ ha hb)

theorem link_sub_s (k : Kind) (c g : Bool) (a b : Int64) (ha : RangeS (toK k) a) (hb : RangeS (toK k) b) :
    MatchS (arith .sub k c g a.toInt b.toInt)
      (eval_sub_s (toK k) (if c then .Checked else .Wrap) a b) := by
  cases c
  · exact matchS_wrap k ha.1 _ _ (eval_sub_s_wrap _ _ _)
  · exact matchS_checked k _ _ (eval_sub_s_checked _ _ _ ha hb)

theorem link_mul_s (k : Kind) (c g : Bool) (a b : Int64) (ha : RangeS (toK k) a) (hb : RangeS (toK k) b) :
    ∃ r, eval_mul_s (toK k) (if c then .Checked else .Wrap) a b = some r ∧
      MatchS (arith .mul k c g a.toInt b.toInt) r := by
  cases c
  · obtain ⟨r, hr, hw⟩ := eval_mul_s_wrap (toK k) a b
    exact ⟨r, hr, matchS_wrap k ha.1 _ _ hw⟩
  · obtain ⟨r, hr, hc⟩ := eval_mul_s_checked (toK k) a b ha hb
    exact ⟨r, hr, matchS_checked k _ _ hc⟩

-- ------------------------------------------------------------------ + - * (unsigned)

theorem matchU_checked (k : Kind) (hs : signedSpec (toK k) = false) (n : Nat) (res : Unsigned_Result)
    (h : CheckedU (toK k) n res) : MatchU (ovf k true (n : Int)) res := by
  simp only [ovf, ite_true, lo_agree, hi_agree]
  simp only [loSpec, hiSpec, hs, Bool.false_eq_true, ite_false]
  have hp : (((2 : Nat) : Int) ^ bitsSpec (toK k)) = (2 : Int) ^ bitsSpec (toK k) := by simp
  have hpos : 0 < 2 ^ bitsSpec (toK k) := Nat.two_pow_pos _
  rcases h with ⟨h1, h2, h3⟩ | ⟨h1, h2⟩
  · have hc : 0 ≤ (n : Int) ∧ (n : Int) ≤ (2 : Int) ^ bitsSpec (toK k) - 1 := by omega
    simp only [hc, and_self, ite_true]; exact ⟨h2, by omega⟩
  · have hn : ¬(0 ≤ (n : Int) ∧ (n : Int) ≤ (2 : Int) ^ bitsSpec (toK k) - 1) := by omega
    simp only [hn, ite_false]; exact h2

theorem matchU_wrap (k : Kind) (hs : signedSpec (toK k) = false) (n : Nat) (r : Int)
    (res : Unsigned_Result) (h : WrapU (toK k) n res)
    (hmod : (n : Int) % (2 : Int) ^ bitsSpec (toK k) = r % (2 : Int) ^ bitsSpec (toK k)) :
    MatchU (ovf k false r) res := by
  simp only [ovf, Bool.false_eq_true, ite_false]
  refine ⟨h.1, ?_⟩
  rw [wrap_unsigned k hs, ← hmod]
  have h2 := congrArg (fun x : Nat => (x : Int)) h.2
  push_cast at h2
  exact h2

theorem unsigned_of_range (k : Kind) (a : UInt64) (ha : RangeU (toK k) a) : signedSpec (toK k) = false := ha.1

theorem link_add_u (k : Kind) (c g : Bool) (a b : UInt64) (ha : RangeU (toK k) a) (hb : RangeU (toK k) b) :
    MatchU (arith .add k c g a.toNat b.toNat)
      (eval_add_u (toK k) (if c then .Checked else .Wrap) a b) := by
  have e : ((a.toNat : Int) + (b.toNat : Int)) = ((a.toNat + b.toNat : Nat) : Int) := by push_cast; rfl
  cases c
  · simp only [arith]
    rw [e]
    exact matchU_wrap k ha.1 _ _ _ (eval_add_u_wrap _ _ _) rfl
  · simp only [arith]
    rw [e]
    exact matchU_checked k ha.1 _ _ (eval_add_u_checked _ _ _ ha hb)

theorem link_mul_u (k : Kind) (c g : Bool) (a b : UInt64) (ha : RangeU (toK k) a) :
    ∃ r, eval_mul_u (toK k) (if c then .Checked else .Wrap) a b = some r ∧
      MatchU (arith .mul k c g a.toNat b.toNat) r := by
  have e : ((a.toNat : Int) * (b.toNat : Int)) = ((a.toNat * b.toNat : Nat) : Int) := by push_cast; rfl
  cases c
  · obtain ⟨r, hr, hw⟩ := eval_mul_u_wrap (toK k) a b
    refine ⟨r, hr, ?_⟩
    simp only [arith]
    rw [e]
    exact matchU_wrap k ha.1 _ _ _ hw rfl
  · obtain ⟨r, hr, hc⟩ := eval_mul_u_checked (toK k) a b
    refine ⟨r, hr, ?_⟩
    simp only [arith]
    rw [e]
    exact matchU_checked k ha.1 _ _ hc

theorem link_sub_u (k : Kind) (c g : Bool) (a b : UInt64) (ha : RangeU (toK k) a) (hb : RangeU (toK k) b) :
    MatchU (arith .sub k c g a.toNat b.toNat)
      (eval_sub_u (toK k) (if c then .Checked else .Wrap) a b) := by
  have hs := ha.1
  cases c
  · have hw := eval_sub_u_wrap (toK k) a b
    refine matchU_wrap k hs _ _ _ hw ?_
    have hb2 := u64_toNat_lt b
    have e : ((2 ^ 64 - b.toNat + a.toNat : Nat) : Int) = 18446744073709551616 - (b.toNat : Int) + a.toNat := by
      omega
    rw [e]
    cases k <;> simp only [toK, bitsSpec] <;> omega
  · by_cases hab : b.toNat ≤ a.toNat
    · obtain ⟨hc, -⟩ := eval_sub_u_checked (toK k) a b ha
      have hc := hc hab
      have e : (a.toNat : Int) - (b.toNat : Int) = ((a.toNat - b.toNat : Nat) : Int) := by omega
      simp only [arith]
      rw [e]
      exact matchU_checked k hs _ _ hc
    · obtain ⟨-, hc⟩ := eval_sub_u_checked (toK k) a b ha
      have hc := hc (by omega)
      simp only [arith, ovf, ite_true, lo_agree, hi_agree]
      have hs' : signedSpec (toK k) = false := hs
      simp only [loSpec, hiSpec, hs', Bool.false_eq_true, ite_false]
      have hn : ¬(0 ≤ (a.toNat : Int) - (b.toNat : Int) ∧
          (a.toNat : Int) - (b.toNat : Int) ≤ (2 : Int) ^ bitsSpec (toK k) - 1) := by omega
      simp only [hn, ite_false]
      exact hc

-- ------------------------------------------------------------------ / % (signed and unsigned)

theorem div_cond_iff (k : Kind) (a b : Int64) (ha : RangeS (toK k) a) :
    (k.signed = true ∧ a.toInt = k.lo ∧ b.toInt = -1) ↔ (a.toInt = loSpec (toK k) ∧ b.toInt = -1) := by
  rw [signed_agree, lo_agree]
  simp [ha.1]

theorem link_div_s (k : Kind) (c : Bool) (a b : Int64) (ha : RangeS (toK k) a) :
    ∃ r, eval_div_s (toK k) a b = some r ∧ MatchS (arith .div k c true a.toInt b.toInt) r := by
  obtain ⟨h0, h1, h2⟩ := eval_div_s_spec (toK k) a b ha
  by_cases hb0 : b.toInt = 0
  · obtain ⟨r, hr, hf⟩ := h0 hb0
    exact ⟨r, hr, by simp only [arith, ite_true, hb0]; exact hf⟩
  · by_cases hex : a.toInt = loSpec (toK k) ∧ b.toInt = -1
    · obtain ⟨r, hr, hf⟩ := h1 hb0 hex.1 hex.2
      have hc := (div_cond_iff k a b ha).mpr hex
      exact ⟨r, hr, by simp only [arith, ite_true, hc]; exact hf⟩
    · obtain ⟨r, hr, hf, hv⟩ := h2 hb0 hex
      have hc : ¬(k.signed = true ∧ a.toInt = k.lo ∧ b.toInt = -1) := fun h => hex ((div_cond_iff k a b ha).mp h)
      exact ⟨r, hr, by simp only [arith, ite_true, hb0, hc, ite_false]; exact ⟨hf, hv⟩⟩

theorem link_rem_s (k : Kind) (c : Bool) (a b : Int64) (ha : RangeS (toK k) a) :
    ∃ r, eval_rem_s (toK k) a b = some r ∧ MatchS (arith .rem k c true a.toInt b.toInt) r := by
  obtain ⟨h0, h1, h2⟩ := eval_rem_s_spec (toK k) a b ha
  by_cases hb0 : b.toInt = 0
  · obtain ⟨r, hr, hf⟩ := h0 hb0
    exact ⟨r, hr, by simp only [arith, ite_true, hb0]; exact hf⟩
  · by_cases hex : a.toInt = loSpec (toK k) ∧ b.toInt = -1
    · obtain ⟨r, hr, hf⟩ := h1 hb0 hex.1 hex.2
      have hc := (div_cond_iff k a b ha).mpr hex
      exact ⟨r, hr, by simp only [arith, ite_true, hc]; exact hf⟩
    · obtain ⟨r, hr, hf, hv⟩ := h2 hb0 hex
      have hc : ¬(k.signed = true ∧ a.toInt = k.lo ∧ b.toInt = -1) := fun h => hex ((div_cond_iff k a b ha).mp h)
      exact ⟨r, hr, by simp only [arith, ite_true, hb0, hc, ite_false]; exact ⟨hf, hv⟩⟩

theorem unsigned_no_overflow_guard (k : Kind) (hs : signedSpec (toK k) = false) (a b : Int) :
    ¬(k.signed = true ∧ a = k.lo ∧ b = -1) := by
  rw [signed_agree, hs]; simp

theorem link_div_u (k : Kind) (c : Bool) (a b : UInt64) (hs : signedSpec (toK k) = false) :
    ∃ r, eval_div_u a b = some r ∧ MatchU (arith .div k c true a.toNat b.toNat) r := by
  obtain ⟨h0, h1⟩ := eval_div_u_spec a b
  have hn := unsigned_no_overflow_guard k hs (a.toNat : Int) (b.toNat : Int)
  by_cases hb0 : b.toNat = 0
  · obtain ⟨r, hr, hf⟩ := h0 hb0
    exact ⟨r, hr, by simp only [arith, ite_true, hb0]; exact hf⟩
  · obtain ⟨r, hr, hf, hv⟩ := h1 hb0
    refine ⟨r, hr, ?_⟩
    have hb0' : ¬ ((b.toNat : Int) = 0) := by omega
    simp only [arith, ite_true, hb0', hn, ite_false]
    refine ⟨hf, ?_⟩
    have hnn : 0 ≤ (a.toNat : Int) := by omega
    rw [hv, Int.tdiv_eq_ediv]
    simp [hnn]

theorem link_rem_u (k : Kind) (c : Bool) (a b : UInt64) (hs : signedSpec (toK k) = false) :
    ∃ r, eval_rem_u a b = some r ∧ MatchU (arith .rem k c true a.toNat b.toNat) r := by
  obtain ⟨h0, h1⟩ := eval_rem_u_spec a b
  have hn := unsigned_no_overflow_guard k hs (a.toNat : Int) (b.toNat : Int)
  by_cases hb0 : b.toNat = 0
  · obtain ⟨r, hr, hf⟩ := h0 hb0
    exact ⟨r, hr, by simp only [arith, ite_true, hb0]; exact hf⟩
  · obtain ⟨r, hr, hf, hv⟩ := h1 hb0
    refine ⟨r, hr, ?_⟩
    have hb0' : ¬ ((b.toNat : Int) = 0) := by omega
    simp only [arith, ite_true, hb0', hn, ite_false]
    refine ⟨hf, ?_⟩
    have hnn : 0 ≤ (a.toNat : Int) := by omega
    rw [hv, Int.tmod_eq_emod]
    simp [hnn]

-- ------------------------------------------------------------------ << >>

theorem shr_in_range (A m L H : Int) (hL : L ≤ 0) (hH : 0 ≤ H) (hm : 1 ≤ m) (h1 : L ≤ A) (h2 : A ≤ H) :
    L ≤ A / m ∧ A / m ≤ H := by
  have hq1 := Int.ediv_mul_le A (show m ≠ 0 by omega)
  have hq2 := Int.lt_ediv_add_one_mul_self A (show 0 < m by omega)
  by_cases hq : 0 ≤ A / m
  · have h := Int.mul_nonneg hq (show 0 ≤ m - 1 by omega)
    rw [Int.mul_sub, Int.mul_one] at h
    omega
  · have h := Int.mul_nonneg (show 0 ≤ -(A / m + 1) by omega) (show 0 ≤ m - 1 by omega)
    rw [Int.neg_mul, Int.mul_sub, Int.mul_one] at h
    omega

theorem pow2_pos (n : Nat) : (1 : Int) ≤ 2 ^ n := by
  have := Nat.two_pow_pos n
  have h : ((2 ^ n : Nat) : Int) = (2 : Int) ^ n := by simp
  omega

theorem lo_nonpos (k : Kind) : k.lo ≤ 0 := by cases k <;> simp [Kind.lo, Kind.signed, Kind.bits]
theorem hi_nonneg (k : Kind) : 0 ≤ k.hi := by cases k <;> simp [Kind.hi, Kind.signed, Kind.bits]

theorem shift_guard_iff (k : Kind) (b : Int) :
    (0 ≤ b ∧ b < (k.bits : Int)) ↔ (0 ≤ b ∧ b < (bitsSpec (toK k) : Int)) := by
  rw [bits_agree]

theorem link_shl_s (k : Kind) (c : Bool) (a count : Int64) (ha : RangeS (toK k) a) :
    ∃ r, eval_shl_s (toK k) a count = some r ∧ MatchS (arith .shl k c true a.toInt count.toInt) r := by
  obtain ⟨h1, h2⟩ := eval_shl_s_spec (toK k) a count
  by_cases hc : 0 ≤ count.toInt ∧ count.toInt < (bitsSpec (toK k) : Int)
  · obtain ⟨r, hr, hf, hv⟩ := h2 hc.1 hc.2
    have hc' := (shift_guard_iff k count.toInt).mpr hc
    exact ⟨r, hr, by simp only [arith, ite_true, hc', ite_true]; exact ⟨hf, by rw [hv, wrap_signed k ha.1]⟩⟩
  · obtain ⟨r, hr, hf⟩ := h1 (by omega)
    have hc' : ¬(0 ≤ count.toInt ∧ count.toInt < (k.bits : Int)) := fun h => hc ((shift_guard_iff k _).mp h)
    exact ⟨r, hr, by simp only [arith, ite_true, hc', ite_false]; exact hf⟩

theorem link_shr_s (k : Kind) (c : Bool) (a count : Int64) (ha : RangeS (toK k) a) :
    ∃ r, eval_shr_s (toK k) a count = some r ∧ MatchS (arith .shr k c true a.toInt count.toInt) r := by
  obtain ⟨h1, h2⟩ := eval_shr_s_spec (toK k) a count
  by_cases hc : 0 ≤ count.toInt ∧ count.toInt < (bitsSpec (toK k) : Int)
  · obtain ⟨r, hr, hf, hv⟩ := h2 hc.1 hc.2
    have hc' := (shift_guard_iff k count.toInt).mpr hc
    refine ⟨r, hr, ?_⟩
    simp only [arith, ite_true, hc']
    refine ⟨hf, ?_⟩
    have hr := shr_in_range a.toInt (2 ^ count.toInt.toNat) k.lo k.hi (lo_nonpos k) (hi_nonneg k)
      (pow2_pos _) (by rw [lo_agree]; exact ha.2.1) (by rw [hi_agree]; exact ha.2.2)
    rw [hv, wrap_idem k _ hr]
  · obtain ⟨r, hr, hf⟩ := h1 (by omega)
    have hc' : ¬(0 ≤ count.toInt ∧ count.toInt < (k.bits : Int)) := fun h => hc ((shift_guard_iff k _).mp h)
    exact ⟨r, hr, by simp only [arith, ite_true, hc', ite_false]; exact hf⟩

theorem link_shl_u (k : Kind) (c : Bool) (a count : UInt64) (hs : signedSpec (toK k) = false) :
    ∃ r, eval_shl_u (toK k) a count = some r ∧
      MatchU (arith .shl k c true a.toNat count.toNat) r := by
  obtain ⟨h1, h2⟩ := eval_shl_u_spec (toK k) a count
  by_cases hc : count.toNat < bitsSpec (toK k)
  · obtain ⟨r, hr, hf, hv⟩ := h2 hc
    have hc' : 0 ≤ (count.toNat : Int) ∧ (count.toNat : Int) < (k.bits : Int) := by
      rw [bits_agree]; omega
    refine ⟨r, hr, ?_⟩
    simp only [arith, ite_true, hc']
    refine ⟨hf, ?_⟩
    rw [wrap_unsigned k hs]
    have hv' := congrArg (fun x : Nat => (x : Int)) hv
    push_cast at hv'
    simpa using hv'
  · obtain ⟨r, hr, hf⟩ := h1 (by omega)
    have hc' : ¬(0 ≤ (count.toNat : Int) ∧ (count.toNat : Int) < (k.bits : Int)) := by
      rw [bits_agree]; omega
    exact ⟨r, hr, by simp only [arith, ite_true, hc', ite_false]; exact hf⟩

theorem link_shr_u (k : Kind) (c : Bool) (a count : UInt64) (hs : signedSpec (toK k) = false)
    (ha : RangeU (toK k) a) :
    ∃ r, eval_shr_u (toK k) a count = some r ∧
      MatchU (arith .shr k c true a.toNat count.toNat) r := by
  obtain ⟨h1, h2⟩ := eval_shr_u_spec (toK k) a count
  by_cases hc : count.toNat < bitsSpec (toK k)
  · obtain ⟨r, hr, hf, hv⟩ := h2 hc
    have hc' : 0 ≤ (count.toNat : Int) ∧ (count.toNat : Int) < (k.bits : Int) := by
      rw [bits_agree]; omega
    refine ⟨r, hr, ?_⟩
    simp only [arith, ite_true, hc']
    refine ⟨hf, ?_⟩
    have hp := pow2_pos count.toNat
    have hrng := shr_in_range (a.toNat : Int) (2 ^ count.toNat) k.lo k.hi (lo_nonpos k) (hi_nonneg k) hp
      (by rw [lo_agree]; simp only [loSpec, hs]; simp)
      (by
        rw [hi_agree]
        simp only [hiSpec, hs, Bool.false_eq_true, ite_false]
        have h2 := ha.2
        have h3 : ((2 ^ bitsSpec (toK k) : Nat) : Int) = (2 : Int) ^ bitsSpec (toK k) := by simp
        have h4 := Nat.two_pow_pos (bitsSpec (toK k))
        omega)
    simp only [Int.toNat_natCast]
    rw [wrap_idem k _ hrng]
    have hv' := congrArg (fun x : Nat => (x : Int)) hv
    push_cast at hv'
    simpa using hv'
  · obtain ⟨r, hr, hf⟩ := h1 (by omega)
    have hc' : ¬(0 ≤ (count.toNat : Int) ∧ (count.toNat : Int) < (k.bits : Int)) := by
      rw [bits_agree]; omega
    exact ⟨r, hr, by simp only [arith, ite_true, hc', ite_false]; exact hf⟩

-- ------------------------------------------------------------------ guard-elision predicates

/-- The model's elision predicate is the production kernel's, for signed division. -/
theorem elide_div_s_agrees (k : Kind) (n : Int64) :
    elidable .div k (.lit n.toInt) = can_elide_div_guard_s (toK k) true n := by
  unfold can_elide_div_guard_s
  simp only [elidable, Id.run, pure, Bool.true_and, int_signed_spec, ← signed_agree]
  have h0 : (n ≠ 0) ↔ n.toInt ≠ 0 := by rw [ne_eq, ne_eq, i64_eq_zero_iff]
  have h1 : (n ≠ -1) ↔ n.toInt ≠ -1 := by rw [ne_eq, ne_eq, ← Int64.toInt_inj, neg_one_toInt]
  rw [decide_eq_decide.mpr h0, decide_eq_decide.mpr h1]

theorem elide_div_u_agrees (k : Kind) (hs : signedSpec (toK k) = false) (n : UInt64) :
    elidable .div k (.lit (n.toNat : Int)) = can_elide_div_guard_u true n := by
  unfold can_elide_div_guard_u
  have hk : k.signed = false := by rw [signed_agree]; exact hs
  simp only [elidable, Id.run, pure, Bool.true_and, hk, Bool.not_false, Bool.true_or, Bool.and_true]
  have h0 : (n ≠ 0) ↔ (n.toNat : Int) ≠ 0 := by
    rw [ne_eq, ne_eq, ← UInt64.toNat_inj]; simp
  exact decide_eq_decide.mpr h0.symm

theorem elide_shift_s_agrees (k : Kind) (op : BOp) (hop : op = .shl ∨ op = .shr) (n : Int64) :
    elidable op k (.lit n.toInt) = can_elide_shift_guard_s (toK k) true n := by
  unfold can_elide_shift_guard_s
  have hb := bits_ofint (toK k)
  rcases hop with rfl | rfl <;>
  · simp only [elidable, Id.run, pure, Bool.true_and, ge_iff_le, Int64.lt_iff_toInt_lt,
      Int64.le_iff_toInt_le, Int64.toInt_zero, hb, bits_agree]

theorem elide_shift_u_agrees (k : Kind) (op : BOp) (hop : op = .shl ∨ op = .shr) (n : UInt64) :
    elidable op k (.lit (n.toNat : Int)) = can_elide_shift_guard_u (toK k) true n := by
  unfold can_elide_shift_guard_u
  have hb := bits_ofint_u (toK k)
  rcases hop with rfl | rfl <;>
  · simp only [elidable, Id.run, pure, Bool.true_and, UInt64.lt_iff_toNat_lt, hb, bits_agree]
    simp

-- ------------------------------------------------------------------ commit / rollback

/-- Compare an arbitrary observation of the state returned by the model with the
handle exposed by the extracted production transaction. A failed computation may
have performed any number of intermediate writes before the fault. -/
theorem commit_rule_fault (body : Stmt) (args s : Nat → Int) (f : Fault)
    (failed : exec body ⟨args, s⟩ = .fault f)
    (observe : (Nat → Int) → UInt64) (t : Tx_State) (writes : List UInt64) (rest : List Op) :
    tx_result_state (run (tx_begin t (observe s))
      (writes.map Op.write ++ .fault (toFK f) :: rest)) =
      observe (callProc body args s).1 := by
  rw [tx_fault_atomic t (observe s) writes (toFK f) (toFK_ne_none f) rest]
  simp [callProc, failed]

theorem commit_rule_return (body : Stmt) (args s : Nat → Int) (fr : Frame) (v : Int)
    (returned : exec body ⟨args, s⟩ = .returned fr v)
    (observe : (Nat → Int) → UInt64) (t : Tx_State) (rest : List Op) :
    tx_result_state (run (tx_begin t (observe s)) (.write (observe fr.sta) :: .ret :: rest)) =
      observe (callProc body args s).1 := by
  rw [show tx_result_state (run (tx_begin t (observe s))
        (.write (observe fr.sta) :: .ret :: rest)) = observe fr.sta from
      tx_return_atomic t (observe s) [observe fr.sta] rest]
  simp [callProc, returned]

theorem commit_rule_fallthrough (body : Stmt) (args s : Nat → Int) (fr : Frame)
    (normal : exec body ⟨args, s⟩ = .normal fr)
    (observe : (Nat → Int) → UInt64) (t : Tx_State) :
    tx_result_state (run (tx_begin t (observe s)) [.write (observe fr.sta)]) =
      observe (callProc body args s).1 := by
  rw [show tx_result_state (run (tx_begin t (observe s)) [.write (observe fr.sta)]) =
        observe fr.sta from tx_fallthrough_commits t (observe s) [observe fr.sta]]
  simp [callProc, normal]

end KernelLink
