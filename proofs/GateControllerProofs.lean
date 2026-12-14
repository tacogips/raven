/-
  Universal contracts of the gate controller, proved over the Lean definitions that
  `raven-ir extract-lean` produced from examples/gate_controller/gate_controller.odin
  (proofs/extracted/GateController.lean). Nothing about the controller is restated here:
  the statements below are the *intended* behaviour of a pressure gate, written
  independently of the implementation, and the extracted code must satisfy them for every
  u16 pressure, every i32 threshold, every u8 arming counter and every u32 fault counter.

  Intended behaviour
    * the gate is never Open while the pressure exceeds the threshold        (reachable_open_safe)
    * the gate only opens after a full arming period                          (reachable_open_armed)
      and that period is three accepted ticks: arming starts at zero, no gate is Open after
      `Request_Open` and fewer than three ticks, the third tick opens it iff the reading is
      safe                              (step_request_open_closed, no_open_before_three_ticks,
                                         arming_opens_on_third_tick)
    * Fault is latching: only the Reset event (or a fresh init) leaves it     (update_fault_latch)
    * the fault counter never decreases                                       (update_faults_monotone)
    * no checked operation overflows on a reachable state                     (reachable_no_fault)
    * the one operation that can overflow, `margin`, does so exactly when the
      headroom `threshold - pressure` is below the i32 minimum                (margin_fault_iff)

  The arithmetic is the native UInt/Int arithmetic of Lean 4 (wrapping, as in Odin) plus the
  explicit `raven_*` guards of the extraction. Only the kernel tactics `simp`, `omega`, `cases`
  and `decide` are used, so the axiom audit sees only propext / Classical.choice / Quot.sound.
-/
import proofs.extracted.GateController
open GateController

/-! ## What "safe" means -/

/-- The pressure reading does not exceed the threshold (as mathematical integers). -/
def Safe (s : State) : Prop := (s.pressure.toNat : Int) ≤ s.threshold.toInt

def OpenSafe (s : State) : Prop := s.mode = Mode.Open → Safe s
def OpenArmed (s : State) : Prop := s.mode = Mode.Open → s.arm_ticks.toNat = 3
def ArmBounded (s : State) : Prop := s.arm_ticks.toNat ≤ 3

/-- The invariant the gate maintains. -/
structure GateInv (s : State) : Prop where
  open_safe : OpenSafe s
  open_armed : OpenArmed s
  arm_bounded : ArmBounded s

/-! ## Arithmetic of the extracted helpers -/

theorem bmod32 (x : Int) (h1 : -2147483648 ≤ x) (h2 : x < 2147483648) : x.bmod 4294967296 = x := by
  simp [Int.bmod]
  omega

theorem ofint_u16_i32 (p : UInt16) : (raven_ofint_i32 (p.toNat : Int)).toInt = p.toNat := by
  have := p.toNat_lt
  simp [raven_ofint_i32, Int32.toInt_ofInt, Int32.size, Int.bmod]
  omega

theorem raven_min_u8_toNat (a b : UInt8) : (raven_min a b).toNat = min a.toNat b.toNat := by
  unfold raven_min
  by_cases h : a ≤ b
  · simp [h, UInt8.le_iff_toNat_le.mp h]
  · have h' : ¬ a.toNat ≤ b.toNat := fun hh => h (UInt8.le_iff_toNat_le.mpr hh)
    simp [h]
    omega

/-! ## Pure helpers -/

theorem safe_to_open_iff (p : UInt16) (t : Int32) :
    safe_to_open p t = true ↔ (p.toNat : Int) ≤ t.toInt := by
  simp [safe_to_open, Int32.le_iff_toInt_le, ofint_u16_i32]

/-- `headroom` wraps: it is the mathematical difference reduced into the i32 range. -/
theorem headroom_wraps (p : UInt16) (t : Int32) :
    (headroom p t).toInt = (t.toInt - p.toNat).bmod 4294967296 := by
  simp [headroom, Int32.toInt_sub, ofint_u16_i32]

/-- `headroom_checked` returns the exact difference whenever it fits. -/
theorem headroom_checked_ok (p : UInt16) (t : Int32) (h : -2147483648 ≤ t.toInt - p.toNat) :
    ∃ r, headroom_checked p t = some r ∧ r.toInt = t.toInt - p.toNat := by
  have hp := p.toNat_lt
  have ht := t.toInt_lt
  have ht' := t.le_toInt
  refine ⟨t - raven_ofint_i32 p.toNat, ?_, ?_⟩
  · simp [headroom_checked, raven_sub_i32, ofint_u16_i32]
    omega
  · rw [Int32.toInt_sub, ofint_u16_i32]
    exact bmod32 _ (by omega) (by omega)

theorem headroom_checked_fault (p : UInt16) (t : Int32) (h : t.toInt - p.toNat < -2147483648) :
    headroom_checked p t = none := by
  simp [headroom_checked, raven_sub_i32, ofint_u16_i32]
  omega

theorem u32_max_iff (n : UInt32) : n = 4294967295 ↔ n.toNat = 4294967295 := by
  constructor
  · intro h
    subst h
    rfl
  · intro h
    exact UInt32.toNat_inj.mp (by simpa using h)

/-- The fault counter saturates at the u32 maximum and never faults. -/
theorem saturating_incr_spec (n : UInt32) :
    ∃ r, saturating_incr n = some r ∧ r.toNat = min (n.toNat + 1) 4294967295 := by
  have hn := n.toNat_lt
  by_cases h : n = 4294967295
  · have h' := (u32_max_iff n).mp h
    exact ⟨n, by simp [saturating_incr, h], by omega⟩
  · have h' : n.toNat ≠ 4294967295 := fun e => h ((u32_max_iff n).mpr e)
    refine ⟨n + 1, ?_, ?_⟩
    · simp [saturating_incr, h, raven_add_u32]
      omega
    · simp [UInt32.toNat_add]
      omega

theorem next_arm_ticks_ok (t : UInt8) (h : t.toNat < 255) :
    ∃ r, next_arm_ticks t = some r ∧ r.toNat = min (t.toNat + 1) 3 := by
  have hn := t.toNat_lt
  refine ⟨raven_min (t + 1) 3, ?_, ?_⟩
  · simp [next_arm_ticks, raven_add_u8, show t.toNat + 1 < 256 by omega]
  · rw [raven_min_u8_toNat]
    simp [UInt8.toNat_add]
    omega

/-- The arming counter step faults exactly when the u8 counter is already at its maximum. -/
theorem next_arm_ticks_fault (t : UInt8) (h : t.toNat = 255) : next_arm_ticks t = none := by
  simp [next_arm_ticks, raven_add_u8]
  omega

theorem next_arm_ticks_some (t r : UInt8) (h : next_arm_ticks t = some r) :
    t.toNat < 255 ∧ r.toNat = min (t.toNat + 1) 3 := by
  have hn := t.toNat_lt
  by_cases hlt : t.toNat < 255
  · obtain ⟨r', hr', hv⟩ := next_arm_ticks_ok t hlt
    rw [hr'] at h
    cases h
    exact ⟨hlt, hv⟩
  · have : t.toNat = 255 := by omega
    rw [next_arm_ticks_fault t this] at h
    cases h

/-! ## State transitions -/

theorem init_spec (s : State) (t : Int32) :
    GateInv (init s t) ∧ (init s t).mode = Mode.Closed ∧ (init s t).faults = 0 ∧ (init s t).threshold = t := by
  refine ⟨⟨?_, ?_, ?_⟩, rfl, rfl, rfl⟩ <;> simp [init, OpenSafe, OpenArmed, ArmBounded]

theorem enter_fault_spec (s : State) :
    ∃ s', enter_fault s = some s' ∧ s'.mode = Mode.Fault ∧ s'.arm_ticks = 0 ∧
      s'.pressure = s.pressure ∧ s'.threshold = s.threshold ∧ s.faults.toNat ≤ s'.faults.toNat := by
  have hn := s.faults.toNat_lt
  obtain ⟨r, hr, hv⟩ := saturating_incr_spec s.faults
  refine ⟨{ s with mode := Mode.Fault, arm_ticks := 0, faults := r }, ?_, rfl, rfl, rfl, rfl, ?_⟩
  · simp [enter_fault, hr]
  · simp only
    omega

theorem fault_inv (s : State) (h : s.mode = Mode.Fault) (hab : ArmBounded s) : GateInv s := by
  refine ⟨?_, ?_, hab⟩ <;> intro hm <;> rw [h] at hm <;> cases hm

theorem sense_eq (s : State) (p : UInt16) : sense s p =
    if s.mode = Mode.Fault then some { s with pressure := p }
    else if 65000 ≤ p then enter_fault { s with pressure := p }
    else if s.mode = Mode.Open ∧ safe_to_open p s.threshold = false then enter_fault { s with pressure := p }
    else some { s with pressure := p } := by
  simp [sense]

/-- The four ways a sensor reading can be handled. -/
theorem sense_cases (s : State) (p : UInt16) (s' : State) (h : sense s p = some s') :
    (s.mode = Mode.Fault ∧ s' = { s with pressure := p }) ∨
    (s.mode ≠ Mode.Fault ∧ 65000 ≤ p ∧ enter_fault { s with pressure := p } = some s') ∨
    (s.mode ≠ Mode.Fault ∧ ¬ 65000 ≤ p ∧ (s.mode = Mode.Open ∧ safe_to_open p s.threshold = false) ∧
      enter_fault { s with pressure := p } = some s') ∨
    (s.mode ≠ Mode.Fault ∧ ¬ 65000 ≤ p ∧ ¬ (s.mode = Mode.Open ∧ safe_to_open p s.threshold = false) ∧
      s' = { s with pressure := p }) := by
  rw [sense_eq] at h
  split at h
  · rename_i h1
    exact Or.inl ⟨h1, (Option.some.inj h).symm⟩
  · rename_i h1
    split at h
    · rename_i h2
      exact Or.inr (Or.inl ⟨h1, h2, h⟩)
    · rename_i h2
      split at h
      · rename_i h3
        exact Or.inr (Or.inr (Or.inl ⟨h1, h2, h3, h⟩))
      · rename_i h3
        exact Or.inr (Or.inr (Or.inr ⟨h1, h2, h3, (Option.some.inj h).symm⟩))

theorem sense_total (s : State) (p : UInt16) : ∃ s', sense s p = some s' := by
  obtain ⟨e, he, -⟩ := enter_fault_spec { s with pressure := p }
  rw [sense_eq]
  split
  · exact ⟨_, rfl⟩
  · split
    · exact ⟨e, he⟩
    · split
      · exact ⟨e, he⟩
      · exact ⟨_, rfl⟩

theorem sense_inv (s : State) (p : UInt16) (s' : State) (hi : GateInv s)
    (h : sense s p = some s') : GateInv s' := by
  obtain ⟨hos, hoa, hab⟩ := hi
  obtain ⟨e, he, hem, hea, -⟩ := enter_fault_spec { s with pressure := p }
  have hef : GateInv e := fault_inv e hem (by simp [ArmBounded, hea])
  rcases sense_cases s p s' h with ⟨h1, rfl⟩ | ⟨h1, h2, he'⟩ | ⟨h1, h2, h3, he'⟩ | ⟨h1, h2, h3, rfl⟩
  · refine ⟨?_, ?_, hab⟩ <;> intro hm <;> simp [h1] at hm
  · rw [he] at he'
    cases he'
    exact hef
  · rw [he] at he'
    cases he'
    exact hef
  · refine ⟨?_, ?_, hab⟩
    · intro hm
      have hm' : s.mode = Mode.Open := hm
      have hsafe : safe_to_open p s.threshold = true := by
        cases hb : safe_to_open p s.threshold
        · exact absurd ⟨hm', hb⟩ h3
        · rfl
      simpa [Safe] using (safe_to_open_iff p s.threshold).mp hsafe
    · intro hm
      exact hoa hm

theorem sense_latch (s : State) (p : UInt16) (s' : State) (hf : s.mode = Mode.Fault)
    (h : sense s p = some s') : s'.mode = Mode.Fault := by
  rcases sense_cases s p s' h with ⟨-, rfl⟩ | ⟨h1, -⟩ | ⟨h1, -⟩ | ⟨h1, -⟩
  · exact hf
  · exact absurd hf h1
  · exact absurd hf h1
  · exact absurd hf h1

theorem sense_faults_monotone (s : State) (p : UInt16) (s' : State)
    (h : sense s p = some s') : s.faults.toNat ≤ s'.faults.toNat := by
  obtain ⟨e, he, -, -, -, -, hmono⟩ := enter_fault_spec { s with pressure := p }
  rcases sense_cases s p s' h with ⟨-, rfl⟩ | ⟨h1, h2, he'⟩ | ⟨h1, h2, h3, he'⟩ | ⟨h1, h2, h3, rfl⟩
  · exact Nat.le_refl _
  · rw [he] at he'
    cases he'
    exact hmono
  · rw [he] at he'
    cases he'
    exact hmono
  · exact Nat.le_refl _

/-- `step` cannot fault while the arming counter is inside its bound (it never reaches u8 max). -/
theorem step_total (s : State) (ev : Event) (hab : ArmBounded s) : ∃ r, step s ev = some r := by
  have hlt : s.arm_ticks.toNat < 255 := by
    simp only [ArmBounded] at hab
    omega
  obtain ⟨r, hr, -⟩ := next_arm_ticks_ok s.arm_ticks hlt
  cases hm : s.mode <;> cases ev <;> simp [step, hm, hr]
  -- remaining: the arming tick
  by_cases hc : 3 ≤ r ∧ safe_to_open s.pressure s.threshold = true <;> simp [hc]

theorem step_inv (s : State) (ev : Event) (s' : State) (r : Bool) (hi : GateInv s)
    (h : step s ev = some (s', r)) : GateInv s' := by
  obtain ⟨hos, hoa, hab⟩ := hi
  cases hm : s.mode <;> cases ev <;> simp [step, hm] at h
  -- every case but the arming tick is a plain state update
  all_goals try
    (obtain ⟨rfl, -⟩ := h
     first
       | exact ⟨hos, hoa, hab⟩
       | (refine ⟨?_, ?_, ?_⟩ <;> simp [OpenSafe, OpenArmed, ArmBounded]; done))
  -- the arming tick: the counter advances, and the gate opens only after a full, safe period
  rcases hn : next_arm_ticks s.arm_ticks with _ | t1
  · simp [hn] at h
  · simp [hn] at h
    obtain ⟨-, hv⟩ := next_arm_ticks_some _ _ hn
    by_cases hc : 3 ≤ t1 ∧ safe_to_open s.pressure s.threshold = true
    · simp [hc] at h
      obtain ⟨rfl, -⟩ := h
      have h3 : t1.toNat = 3 := by
        have := UInt8.le_iff_toNat_le.mp hc.1
        simp at this
        omega
      refine ⟨?_, ?_, ?_⟩
      · intro _
        simpa [Safe] using (safe_to_open_iff _ _).mp hc.2
      · intro _
        exact h3
      · simp only [ArmBounded]
        omega
    · simp [hc] at h
      obtain ⟨rfl, -⟩ := h
      refine ⟨?_, ?_, ?_⟩
      · simp [OpenSafe]
      · simp [OpenArmed]
      · simp only [ArmBounded]
        omega

theorem step_fault_latch (s : State) (ev : Event) (hf : s.mode = Mode.Fault) (hne : ev ≠ Event.Reset) :
    step s ev = some (s, false) := by
  cases ev <;> simp [step, hf] at hne ⊢

theorem step_reset (s : State) (hf : s.mode = Mode.Fault) :
    step s Event.Reset = some ({ s with mode := Mode.Closed, arm_ticks := 0 }, true) := by
  simp [step, hf]

theorem step_faults (s : State) (ev : Event) (s' : State) (r : Bool)
    (h : step s ev = some (s', r)) : s'.faults = s.faults := by
  cases hm : s.mode <;> cases ev <;> simp [step, hm] at h
  all_goals try (obtain ⟨rfl, -⟩ := h; rfl)
  rcases hn : next_arm_ticks s.arm_ticks with _ | t1
  · simp [hn] at h
  · simp [hn] at h
    by_cases hc : 3 ≤ t1 ∧ safe_to_open s.pressure s.threshold = true
    · simp [hc] at h
      obtain ⟨rfl, -⟩ := h
      rfl
    · simp [hc] at h
      obtain ⟨rfl, -⟩ := h
      rfl

/-! ## The arming period

`reachable_open_armed` says an open gate carries `arm_ticks = 3`; by itself that does not tie the
counter to three ticks (a controller that starts arming at 2 satisfies it). The statements below do:
arming starts from zero, each accepted tick adds one up to the bound, and the gate opens on the
tick that makes the counter reach 3 (and the reading is safe), never earlier. -/

/-- Requesting to open from Closed starts the arming period at zero. -/
theorem step_request_open_closed (s : State) (hm : s.mode = Mode.Closed) :
    step s Event.Request_Open = some ({ s with mode := Mode.Arming, arm_ticks := 0 }, true) := by
  simp [step, hm]

/-- A tick while Arming adds one to the counter (bounded by 3) and opens the gate only when the new
count is 3 and the reading is safe. -/
theorem step_tick_arming (s s' : State) (r : Bool) (hm : s.mode = Mode.Arming)
    (h : step s Event.Tick = some (s', r)) :
    s'.arm_ticks.toNat = min (s.arm_ticks.toNat + 1) 3 ∧ r = true ∧
      s'.pressure = s.pressure ∧ s'.threshold = s.threshold ∧
      (s'.mode = Mode.Open ↔ (3 ≤ s'.arm_ticks.toNat ∧ safe_to_open s.pressure s.threshold = true)) ∧
      (s'.mode ≠ Mode.Open → s'.mode = Mode.Arming) := by
  rcases hn : next_arm_ticks s.arm_ticks with _ | t1
  · simp [step, hm, hn] at h
  · obtain ⟨hlt, hv⟩ := next_arm_ticks_some _ _ hn
    by_cases hc : 3 ≤ t1 ∧ safe_to_open s.pressure s.threshold = true
    · simp [step, hm, hn, hc] at h
      obtain ⟨rfl, rfl⟩ := h
      have h3 : 3 ≤ t1.toNat := by
        have := UInt8.le_iff_toNat_le.mp hc.1
        simpa using this
      refine ⟨hv, rfl, rfl, rfl, ?_, ?_⟩
      · simp [hc.2, h3]
      · intro hne
        exact absurd rfl hne
    · simp [step, hm, hn, hc] at h
      obtain ⟨rfl, rfl⟩ := h
      refine ⟨hv, rfl, rfl, rfl, ?_, fun _ => rfl⟩
      constructor
      · intro hmo
        simp at hmo
      · intro ⟨h3, hs⟩
        apply absurd _ hc
        refine ⟨?_, hs⟩
        exact UInt8.le_iff_toNat_le.mpr (by simpa using h3)

/-- Three ticks are needed: from a Closed gate, `Request_Open` followed by at most two accepted
ticks never leaves the gate Open. -/
theorem no_open_before_three_ticks (s s1 s2 s3 : State) (r1 r2 r3 : Bool)
    (hc : s.mode = Mode.Closed)
    (h1 : step s Event.Request_Open = some (s1, r1))
    (h2 : step s1 Event.Tick = some (s2, r2))
    (h3 : step s2 Event.Tick = some (s3, r3)) :
    s1.mode ≠ Mode.Open ∧ s2.mode ≠ Mode.Open ∧ s3.mode ≠ Mode.Open := by
  rw [step_request_open_closed s hc] at h1
  cases h1
  have hm1 : ({ s with mode := Mode.Arming, arm_ticks := 0 } : State).mode = Mode.Arming := rfl
  obtain ⟨c2, -, -, -, o2, a2⟩ := step_tick_arming _ _ _ hm1 h2
  have s2_arm : s2.arm_ticks.toNat = 1 := by simpa using c2
  have s2_mode : s2.mode ≠ Mode.Open := by
    intro hm
    have := o2.mp hm
    omega
  have s2_arming := a2 s2_mode
  obtain ⟨c3, -, -, -, o3, a3⟩ := step_tick_arming _ _ _ s2_arming h3
  have s3_arm : s3.arm_ticks.toNat = 2 := by omega
  refine ⟨by simp, s2_mode, ?_⟩
  intro hm
  have := o3.mp hm
  omega

/-- The third accepted tick after `Request_Open` opens the gate exactly when the reading is safe. -/
theorem arming_opens_on_third_tick (s s1 s2 s3 s4 : State) (r1 r2 r3 r4 : Bool)
    (hc : s.mode = Mode.Closed)
    (h1 : step s Event.Request_Open = some (s1, r1))
    (h2 : step s1 Event.Tick = some (s2, r2))
    (h3 : step s2 Event.Tick = some (s3, r3))
    (h4 : step s3 Event.Tick = some (s4, r4)) :
    s4.mode = Mode.Open ↔ safe_to_open s.pressure s.threshold = true := by
  rw [step_request_open_closed s hc] at h1
  cases h1
  have hm1 : ({ s with mode := Mode.Arming, arm_ticks := 0 } : State).mode = Mode.Arming := rfl
  obtain ⟨c2, -, p2, t2, o2, a2⟩ := step_tick_arming _ _ _ hm1 h2
  have s2_arm : s2.arm_ticks.toNat = 1 := by simpa using c2
  have s2_mode : s2.mode ≠ Mode.Open := by
    intro hm
    have := o2.mp hm
    omega
  obtain ⟨c3, -, p3, t3, o3, a3⟩ := step_tick_arming _ _ _ (a2 s2_mode) h3
  have s3_arm : s3.arm_ticks.toNat = 2 := by omega
  have s3_mode : s3.mode ≠ Mode.Open := by
    intro hm
    have := o3.mp hm
    omega
  obtain ⟨c4, -, p4, t4, o4, -⟩ := step_tick_arming _ _ _ (a3 s3_mode) h4
  have s4_arm : s4.arm_ticks.toNat = 3 := by omega
  have e : s3.threshold = s.threshold := by rw [t3, t2]
  have ep : s3.pressure = s.pressure := by rw [p3, p2]
  rw [o4, e, ep]
  simp [s4_arm]

/-! ## One controller cycle -/

theorem update_some (s : State) (ev : Event) (p : UInt16) (s' : State) (r : Bool) :
    update s ev p = some (s', r) ↔ ∃ s1, sense s p = some s1 ∧ step s1 ev = some (s', r) := by
  cases hs : sense s p with
  | none => simp [update, hs]
  | some s1 =>
    cases ht : step s1 ev with
    | none => simp [update, hs, ht]
    | some t =>
      obtain ⟨a, b⟩ := t
      simp [update, hs, ht]

theorem update_total (s : State) (ev : Event) (p : UInt16) (hi : GateInv s) :
    ∃ r, update s ev p = some r := by
  obtain ⟨s1, hs⟩ := sense_total s p
  obtain ⟨r, hr⟩ := step_total s1 ev (sense_inv s p s1 hi hs).arm_bounded
  exact ⟨r, by simp [update, hs, hr]⟩

theorem update_inv (s : State) (ev : Event) (p : UInt16) (s' : State) (r : Bool) (hi : GateInv s)
    (h : update s ev p = some (s', r)) : GateInv s' := by
  obtain ⟨s1, hs, ht⟩ := (update_some s ev p s' r).mp h
  exact step_inv s1 ev s' r (sense_inv s p s1 hi hs) ht

theorem update_fault_latch (s : State) (ev : Event) (p : UInt16) (s' : State) (r : Bool)
    (hf : s.mode = Mode.Fault) (hne : ev ≠ Event.Reset) (h : update s ev p = some (s', r)) :
    s'.mode = Mode.Fault := by
  obtain ⟨s1, hs, ht⟩ := (update_some s ev p s' r).mp h
  have hf1 := sense_latch s p s1 hf hs
  rw [step_fault_latch s1 ev hf1 hne] at ht
  cases ht
  exact hf1

theorem update_reset_leaves_fault (s : State) (p : UInt16) (s' : State) (r : Bool)
    (hf : s.mode = Mode.Fault) (h : update s Event.Reset p = some (s', r)) : s'.mode = Mode.Closed := by
  obtain ⟨s1, hs, ht⟩ := (update_some s Event.Reset p s' r).mp h
  have hf1 := sense_latch s p s1 hf hs
  rw [step_reset s1 hf1] at ht
  cases ht
  rfl

theorem update_faults_monotone (s : State) (ev : Event) (p : UInt16) (s' : State) (r : Bool)
    (h : update s ev p = some (s', r)) : s.faults.toNat ≤ s'.faults.toNat := by
  obtain ⟨s1, hs, ht⟩ := (update_some s ev p s' r).mp h
  have h1 := sense_faults_monotone s p s1 hs
  have h2 := step_faults s1 ev s' r ht
  rw [h2]
  exact h1

/-! ## The one operation that can overflow -/

theorem margin_fault_iff (s : State) :
    margin s = none ↔ s.threshold.toInt - s.pressure.toNat < -2147483648 := by
  by_cases h : -2147483648 ≤ s.threshold.toInt - s.pressure.toNat
  · obtain ⟨r, hr, -⟩ := headroom_checked_ok s.pressure s.threshold h
    simp [margin, hr]
    omega
  · have h' : s.threshold.toInt - s.pressure.toNat < -2147483648 := by omega
    simp [margin, headroom_checked_fault s.pressure s.threshold h', h']

theorem margin_value (s s' : State) (r : Int32) (h : margin s = some (s', r)) :
    s' = s ∧ r.toInt = s.threshold.toInt - s.pressure.toNat := by
  by_cases hc : -2147483648 ≤ s.threshold.toInt - s.pressure.toNat
  · obtain ⟨r', hr, hv⟩ := headroom_checked_ok s.pressure s.threshold hc
    simp [margin, hr] at h
    obtain ⟨rfl, rfl⟩ := h
    exact ⟨rfl, hv⟩
  · rw [(margin_fault_iff s).mpr (by omega)] at h
    cases h

/-- The documented input domain: a threshold at least 65535 above the i32 minimum cannot overflow. -/
theorem margin_total (s : State) (h : -2147483648 + 65535 ≤ s.threshold.toInt) : margin_no_fault s := by
  have hp := s.pressure.toNat_lt
  have hnf : ¬ margin s = none := by
    intro hn
    have := (margin_fault_iff s).mp hn
    omega
  simp only [margin_no_fault]
  cases hm : margin s with
  | none => exact absurd hm hnf
  | some v => rfl

/-! ## Reachable states -/

/-- States of the controller reachable by its public operations from any initial threshold. -/
inductive Reachable : State → Prop
  | fresh (s : State) (t : Int32) : Reachable (init s t)
  | sensed (s s' : State) (p : UInt16) : Reachable s → sense s p = some s' → Reachable s'
  | stepped (s s' : State) (ev : Event) (r : Bool) : Reachable s → step s ev = some (s', r) → Reachable s'
  | updated (s s' : State) (ev : Event) (p : UInt16) (r : Bool) :
      Reachable s → update s ev p = some (s', r) → Reachable s'

theorem reachable_inv {s : State} (hr : Reachable s) : GateInv s := by
  induction hr with
  | fresh s t => exact (init_spec s t).1
  | sensed s s' p _ h ih => exact sense_inv s p s' ih h
  | stepped s s' ev r _ h ih => exact step_inv s ev s' r ih h
  | updated s s' ev p r _ h ih => exact update_inv s ev p s' r ih h

/-- The gate is never Open while the pressure exceeds the threshold. -/
theorem reachable_open_safe {s : State} (hr : Reachable s) (h : s.mode = Mode.Open) :
    s.pressure.toNat ≤ s.threshold.toInt := (reachable_inv hr).open_safe h

/-- The gate is only Open after a full arming period. -/
theorem reachable_open_armed {s : State} (hr : Reachable s) (h : s.mode = Mode.Open) :
    s.arm_ticks.toNat = 3 := (reachable_inv hr).open_armed h

/-- No checked operation faults on a reachable state: the obligations of the extraction hold. -/
theorem reachable_no_fault {s : State} (hr : Reachable s) :
    enter_fault_no_fault s ∧ (∀ p, sense_no_fault s p) ∧ (∀ ev, step_no_fault s ev) ∧
      (∀ ev p, update_no_fault s ev p) := by
  have hi := reachable_inv hr
  refine ⟨?_, ?_, ?_, ?_⟩
  · obtain ⟨e, he, -⟩ := enter_fault_spec s
    simp [enter_fault_no_fault, he]
  · intro p
    obtain ⟨s', h⟩ := sense_total s p
    simp [sense_no_fault, h]
  · intro ev
    obtain ⟨r, h⟩ := step_total s ev hi.arm_bounded
    simp [step_no_fault, h]
  · intro ev p
    obtain ⟨r, h⟩ := update_total s ev p hi
    simp [update_no_fault, h]
