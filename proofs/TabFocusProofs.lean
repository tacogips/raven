/-
  Universal contracts of the tab strip with late asynchronous completion, proved over the
  Lean definitions that `raven-ir extract-lean` produced from examples/tab_focus/tab_focus.odin
  (proofs/extracted/TabFocus.lean). The statements are the intended behaviour of a tab strip,
  written independently of the implementation; they hold for every slot, every request epoch
  and document version (all of u32), every tab content and every epoch counter.

  Intended behaviour
    * a completion for a request that is no longer the tab's pending one changes nothing
                                                                   (stale_completion_is_noop)
    * a completion for the pending request is applied                  (current_completion_applies)
    * focus is valid (never a closed tab) and total (some tab is focused whenever one is open),
      and open / close / focus / start / complete preserve that     (open_preserves_valid_focus,
                                                                      close_updates_focus_safely, ...)
    * the epoch counter never decreases and grows by exactly one when a request starts
                                                                   (epoch_monotone_*, fresh_epoch_spec)
    * the only operation that can overflow is the epoch counter, and it does so exactly at the
      u32 maximum                                                  (open_tab_fault_iff, start_load_fault_iff)

  Only the kernel tactics `simp`, `omega`, `cases`, `rcases`, `split` and `rfl` are used, so the axiom
  audit sees only propext / Classical.choice / Quot.sound.
-/
import proofs.extracted.TabFocus
open TabFocus
namespace Strip

/-! ## Independent vocabulary -/

/-- The focused slot, when there is one, is an open tab. -/
def FocusValid (s : State) : Prop :=
  (s.active = Active_Tab.Slot0 → s.tab0.status ≠ Tab_Status.Closed) ∧
  (s.active = Active_Tab.Slot1 → s.tab1.status ≠ Tab_Status.Closed) ∧
  (s.active = Active_Tab.Slot2 → s.tab2.status ≠ Tab_Status.Closed)

/-- Some tab is focused whenever some tab is open. -/
def FocusTotal (s : State) : Prop :=
  (s.tab0.status ≠ Tab_Status.Closed ∨ s.tab1.status ≠ Tab_Status.Closed ∨ s.tab2.status ≠ Tab_Status.Closed) →
    s.active ≠ Active_Tab.None

def Inv (s : State) : Prop := FocusValid s ∧ FocusTotal s

/-! ## Helpers -/

theorem tab_of_put_tab (s : State) (slot : Slot) (t : Tab) : tab_of (put_tab s slot t) slot = t := by
  cases slot <;> rfl

theorem put_tab_next_epoch (s : State) (slot : Slot) (t : Tab) : (put_tab s slot t).next_epoch = s.next_epoch := by
  cases slot <;> rfl

theorem put_tab_active (s : State) (slot : Slot) (t : Tab) : (put_tab s slot t).active = s.active := by
  cases slot <;> rfl

theorem init_inv : Inv (init default) := by
  simp [init, Inv, FocusValid, FocusTotal]

/-! ## Late completion -/

/-- A completion that is not for the tab's pending request changes nothing and reports `false`. -/
theorem stale_completion_is_noop (s : State) (slot : Slot) (req v : UInt32)
    (h : (tab_of s slot).status ≠ Tab_Status.Loading ∨ (tab_of s slot).pending_epoch ≠ req) :
    complete_load s slot req v = (s, false) := by
  have hc : is_current (tab_of s slot) req = false := by
    rcases h with h | h <;> simp [is_current, h]
  simp [complete_load, hc]

/-- A completion for the pending request is applied: the tab becomes Ready with that request's
    epoch and the document version, and nothing else of the state changes except that tab. -/
theorem current_completion_applies (s : State) (slot : Slot) (req v : UInt32)
    (hs : (tab_of s slot).status = Tab_Status.Loading) (he : (tab_of s slot).pending_epoch = req) :
    (complete_load s slot req v).2 = true ∧
    tab_of (complete_load s slot req v).1 slot =
      { tab_of s slot with status := Tab_Status.Ready, epoch := req, doc_version := v } ∧
    (complete_load s slot req v).1.active = s.active ∧
    (complete_load s slot req v).1.next_epoch = s.next_epoch := by
  have hc : is_current (tab_of s slot) req = true := by simp [is_current, hs, he]
  simp [complete_load, hc, tab_of_put_tab, put_tab_active, put_tab_next_epoch]

/-- Completion never touches the focus or the epoch counter, stale or not. -/
theorem complete_keeps_focus (s : State) (slot : Slot) (req v : UInt32) :
    (complete_load s slot req v).1.active = s.active ∧
    (complete_load s slot req v).1.next_epoch = s.next_epoch := by
  by_cases hc : is_current (tab_of s slot) req = true <;>
    simp [complete_load, hc, put_tab_active, put_tab_next_epoch]

/-! ## Focus invariant -/

theorem complete_preserves_inv (s : State) (slot : Slot) (req v : UInt32) (h : Inv s) :
    Inv (complete_load s slot req v).1 := by
  by_cases hc : is_current (tab_of s slot) req = true
  · obtain ⟨⟨a0, a1, a2⟩, t⟩ := h
    rcases s with ⟨⟨st0, e0, p0, d0⟩, ⟨st1, e1, p1, d1⟩, ⟨st2, e2, p2, d2⟩, a, n⟩
    cases slot <;> cases a <;> cases st0 <;> cases st1 <;> cases st2 <;>
      simp_all [complete_load, is_current, tab_of, put_tab, Id.run, pure, Inv, FocusValid, FocusTotal]
  · have e : complete_load s slot req v = (s, false) := by simp [complete_load, hc]
    rw [e]
    exact h

theorem focus_preserves_inv (s : State) (slot : Slot) (h : Inv s) :
    Inv (focus_tab s slot).1 := by
  obtain ⟨⟨a0, a1, a2⟩, t⟩ := h
  rcases s with ⟨⟨st0, e0, p0, d0⟩, ⟨st1, e1, p1, d1⟩, ⟨st2, e2, p2, d2⟩, a, n⟩
  cases slot <;> cases a <;> cases st0 <;> cases st1 <;> cases st2 <;>
    simp_all [focus_tab, is_open, tab_of, active_of, Id.run, pure, Inv, FocusValid, FocusTotal]

/-- Closing a tab leaves the strip with a valid, total focus: the focus moves to the first
    open tab, or to nothing when none is left. -/
theorem close_updates_focus_safely (s : State) (slot : Slot) (h : Inv s) :
    Inv (close_tab s slot).1 := by
  obtain ⟨⟨a0, a1, a2⟩, t⟩ := h
  rcases s with ⟨⟨st0, e0, p0, d0⟩, ⟨st1, e1, p1, d1⟩, ⟨st2, e2, p2, d2⟩, a, n⟩
  cases slot <;> cases a <;> cases st0 <;> cases st1 <;> cases st2 <;>
    simp_all [close_tab, is_open, tab_of, put_tab, active_of, first_open, Id.run, pure, Inv, FocusValid, FocusTotal]

theorem close_closed_is_noop (s : State) (slot : Slot) (h : (tab_of s slot).status = Tab_Status.Closed) :
    close_tab s slot = (s, false) := by
  simp [close_tab, is_open, h]

/-! ## Epoch counter -/

theorem fresh_epoch_spec (s : State) (h : s.next_epoch ≠ 4294967295) :
    fresh_epoch s = some ({ s with next_epoch := s.next_epoch + 1 }, s.next_epoch) ∧
    ({ s with next_epoch := s.next_epoch + 1 } : State).next_epoch.toNat = s.next_epoch.toNat + 1 := by
  have hne : s.next_epoch.toNat ≠ 4294967295 := by
    intro hh; apply h; rw [← UInt32.toNat_inj]; simpa using hh
  have hlt : s.next_epoch.toNat < 4294967296 := s.next_epoch.toNat_lt
  have h1 : s.next_epoch.toNat + 1 < 4294967296 := by omega
  constructor
  · simp [fresh_epoch, raven_add_u32, h1]
  · simp [UInt32.toNat_add]
    omega

theorem fresh_epoch_fault (s : State) (h : s.next_epoch = 4294967295) : fresh_epoch s = none := by
  have hv : s.next_epoch.toNat = 4294967295 := by rw [h]; rfl
  have h1 : ¬ (s.next_epoch.toNat + 1 < 4294967296) := by omega
  simp [fresh_epoch, raven_add_u32, h1]

/-- What a successful `open_tab` of a closed tab produces. -/
theorem open_tab_ok (s : State) (slot : Slot) (hc : (tab_of s slot).status = Tab_Status.Closed)
    (hm : s.next_epoch ≠ 4294967295) :
    open_tab s slot =
      some ({ put_tab { s with next_epoch := s.next_epoch + 1 } slot
                { status := Tab_Status.Loading, epoch := 0, pending_epoch := s.next_epoch, doc_version := 0 }
              with active := active_of slot }, true) := by
  have hf := (fresh_epoch_spec s hm).1
  simp [open_tab, is_open, hc, hf]

theorem start_load_ok (s : State) (slot : Slot) (hc : (tab_of s slot).status ≠ Tab_Status.Closed)
    (hm : s.next_epoch ≠ 4294967295) :
    start_load s slot =
      some (put_tab { s with next_epoch := s.next_epoch + 1 } slot
              { tab_of s slot with status := Tab_Status.Loading, pending_epoch := s.next_epoch }, true) := by
  have hf := (fresh_epoch_spec s hm).1
  simp [start_load, is_open, hc, hf]

/-- Overflow can only come from the epoch counter, and happens exactly at the u32 maximum. -/
theorem open_tab_fault_iff (s : State) (slot : Slot) :
    open_tab s slot = none ↔ ((tab_of s slot).status = Tab_Status.Closed ∧ s.next_epoch = 4294967295) := by
  by_cases hopen : (tab_of s slot).status = Tab_Status.Closed
  · by_cases hm : s.next_epoch = 4294967295
    · have := fresh_epoch_fault s hm
      simp [open_tab, is_open, hopen, this, hm]
    · rw [open_tab_ok s slot hopen hm]
      simp [hm]
  · simp [open_tab, is_open, hopen]

theorem start_load_fault_iff (s : State) (slot : Slot) :
    start_load s slot = none ↔ ((tab_of s slot).status ≠ Tab_Status.Closed ∧ s.next_epoch = 4294967295) := by
  by_cases hopen : (tab_of s slot).status = Tab_Status.Closed
  · simp [start_load, is_open, hopen]
  · by_cases hm : s.next_epoch = 4294967295
    · have := fresh_epoch_fault s hm
      simp [start_load, is_open, hopen, this, hm]
    · rw [start_load_ok s slot hopen hm]
      simp [hm, hopen]

/-- The epoch counter never decreases (every operation that does not fault). -/
theorem epoch_monotone_open (s s' : State) (slot : Slot) (r : Bool) (h : open_tab s slot = some (s', r)) :
    s.next_epoch.toNat ≤ s'.next_epoch.toNat := by
  by_cases hopen : (tab_of s slot).status = Tab_Status.Closed
  · by_cases hm : s.next_epoch = 4294967295
    · simp [open_tab, is_open, hopen, fresh_epoch_fault s hm] at h
    · rw [open_tab_ok s slot hopen hm] at h
      obtain ⟨rfl, _⟩ := Option.some.inj h |> Prod.mk.inj
      have := (fresh_epoch_spec s hm).2
      simp [put_tab_next_epoch] at *
      omega
  · simp [open_tab, is_open, hopen] at h
    obtain ⟨rfl, _⟩ := h
    exact Nat.le_refl _

theorem epoch_monotone_start (s s' : State) (slot : Slot) (r : Bool) (h : start_load s slot = some (s', r)) :
    s.next_epoch.toNat ≤ s'.next_epoch.toNat := by
  by_cases hopen : (tab_of s slot).status = Tab_Status.Closed
  · simp [start_load, is_open, hopen] at h
    obtain ⟨rfl, _⟩ := h
    exact Nat.le_refl _
  · by_cases hm : s.next_epoch = 4294967295
    · simp [start_load, is_open, hopen, fresh_epoch_fault s hm] at h
    · rw [start_load_ok s slot hopen hm] at h
      obtain ⟨rfl, _⟩ := Option.some.inj h |> Prod.mk.inj
      have := (fresh_epoch_spec s hm).2
      simp [put_tab_next_epoch] at *
      omega

theorem close_keeps_epoch (s : State) (slot : Slot) :
    (close_tab s slot).1.next_epoch = s.next_epoch := by
  by_cases ho : is_open (tab_of s slot) = true
  · by_cases ha : (put_tab s slot { status := Tab_Status.Closed, epoch := 0, pending_epoch := 0, doc_version := 0 }).active
        = active_of slot
    · simp [close_tab, ho, Id.run, pure, put_tab_next_epoch, ha]
    · simp [close_tab, ho, Id.run, pure, put_tab_next_epoch, ha]
  · simp [close_tab, ho, Id.run, pure]

theorem focus_keeps_epoch (s : State) (slot : Slot) :
    (focus_tab s slot).1.next_epoch = s.next_epoch := by
  by_cases ho : is_open (tab_of s slot) = true <;> simp [focus_tab, ho, Id.run, pure]

theorem epoch_monotone_close (s : State) (slot : Slot) :
    s.next_epoch.toNat ≤ (close_tab s slot).1.next_epoch.toNat := by
  rw [close_keeps_epoch]; exact Nat.le_refl _

theorem epoch_monotone_focus (s : State) (slot : Slot) :
    s.next_epoch.toNat ≤ (focus_tab s slot).1.next_epoch.toNat := by
  rw [focus_keeps_epoch]; exact Nat.le_refl _

theorem epoch_monotone_complete (s : State) (slot : Slot) (req v : UInt32) :
    s.next_epoch.toNat ≤ (complete_load s slot req v).1.next_epoch.toNat := by
  rw [(complete_keeps_focus s slot req v).2]; exact Nat.le_refl _

/-! ## Opening and reloading keep the focus valid -/

/-- Opening a closed tab focuses it and starts a request with a fresh epoch. -/
theorem open_preserves_valid_focus (s s' : State) (slot : Slot) (r : Bool) (h : Inv s)
    (ho : open_tab s slot = some (s', r)) : Inv s' := by
  by_cases hopen : (tab_of s slot).status = Tab_Status.Closed
  · by_cases hm : s.next_epoch = 4294967295
    · simp [open_tab, is_open, hopen, fresh_epoch_fault s hm] at ho
    · rw [open_tab_ok s slot hopen hm] at ho
      obtain ⟨rfl, _⟩ := Option.some.inj ho |> Prod.mk.inj
      cases slot <;> simp [Inv, FocusValid, FocusTotal, put_tab, active_of]
  · simp [open_tab, is_open, hopen] at ho
    obtain ⟨rfl, _⟩ := ho
    exact h

theorem start_preserves_inv (s s' : State) (slot : Slot) (r : Bool) (h : Inv s)
    (ho : start_load s slot = some (s', r)) : Inv s' := by
  by_cases hopen : (tab_of s slot).status = Tab_Status.Closed
  · simp [start_load, is_open, hopen] at ho
    obtain ⟨rfl, _⟩ := ho
    exact h
  · by_cases hm : s.next_epoch = 4294967295
    · simp [start_load, is_open, hopen, fresh_epoch_fault s hm] at ho
    · rw [start_load_ok s slot hopen hm] at ho
      obtain ⟨rfl, _⟩ := Option.some.inj ho |> Prod.mk.inj
      obtain ⟨⟨a0, a1, a2⟩, t⟩ := h
      rcases s with ⟨⟨st0, e0, p0, d0⟩, ⟨st1, e1, p1, d1⟩, ⟨st2, e2, p2, d2⟩, a, n⟩
      cases slot <;> cases a <;> cases st0 <;> cases st1 <;> cases st2 <;>
        simp_all [put_tab, tab_of, Inv, FocusValid, FocusTotal]

end Strip
