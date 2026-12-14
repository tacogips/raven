/-
  Universal contracts of the bounded layout engine, proved over the Lean definitions that
  `raven-ir extract-lean` produced from examples/bounded_layout/bounded_layout.odin
  (proofs/extracted/BoundedLayout.lean). The statements describe what a layout must guarantee
  and are written independently of the implementation; they hold for every viewport width,
  height and gap (all of u32), every pane content with `min_w ≤ max_w`, and every drag width.

  Intended behaviour
    * the pane widths plus the gaps between visible panes never exceed the viewport
                                                                      (relayout_spec: Fits)
    * a hidden pane has width zero                                    (relayout_spec: CollapsedZero)
    * the focused pane is visible, and the main pane is always visible
                                                                      (relayout_spec: FocusVisible)
    * side panes only take room while the main pane keeps its minimum  (relayout_spec: MainKeepsMin)
    * a visible side pane stays within its bounds                      (relayout_spec: Bounds)
    * nothing underflows: `relayout` never faults (the one checked subtraction is viewport minus
      the rest), so every transition built on it is total              (relayout_spec, *_total)

  The arithmetic is the native UInt/Int arithmetic of Lean 4 (wrapping, as in Odin) plus the
  explicit `raven_*` guards of the extraction. Only the kernel tactics `simp`, `omega`, `cases`,
  `rcases`, `split` and `rfl` are used, so the axiom audit sees only propext / Classical.choice /
  Quot.sound.
-/
import proofs.extracted.BoundedLayout
open BoundedLayout
namespace Layout

/-! ## Independent vocabulary -/

/-- Number of gaps between visible panes: the main pane is always between its visible neighbours. -/
def gapsOf (s : State) : Nat := (if s.sidebar.visible then 1 else 0) + (if s.inspector.visible then 1 else 0)

def Fits (s : State) : Prop :=
  s.sidebar.width.toNat + s.main.width.toNat + s.inspector.width.toNat + gapsOf s * s.viewport.gap.toNat
    ≤ s.viewport.width.toNat

def CollapsedZero (s : State) : Prop :=
  (s.sidebar.visible = false → s.sidebar.width = 0) ∧ (s.inspector.visible = false → s.inspector.width = 0)

def Ordered (s : State) : Prop :=
  s.sidebar.min_w ≤ s.sidebar.max_w ∧ s.inspector.min_w ≤ s.inspector.max_w

/-- A visible side pane lies within its bounds. -/
def Bounds (s : State) : Prop :=
  (s.sidebar.visible = true → s.sidebar.min_w ≤ s.sidebar.width ∧ s.sidebar.width ≤ s.sidebar.max_w) ∧
  (s.inspector.visible = true → s.inspector.min_w ≤ s.inspector.width ∧ s.inspector.width ≤ s.inspector.max_w)

/-- The focused pane is visible (the main pane always is). -/
def FocusVisible (s : State) : Prop :=
  s.main.visible = true ∧
  (s.focused = Pane_Id.Sidebar → s.sidebar.visible = true) ∧
  (s.focused = Pane_Id.Inspector → s.inspector.visible = true)

/-- Side panes only take room while the main pane keeps its minimum width. -/
def MainKeepsMin (s : State) : Prop :=
  (s.sidebar.visible = true ∨ s.inspector.visible = true) → s.main.min_w.toNat ≤ s.main.width.toNat

/-- Well-formed pane contents between steps. -/
def Good (t : State) : Prop :=
  Ordered t ∧ Bounds t ∧ CollapsedZero t

/-! ## Arithmetic of the extracted helpers -/

theorem ofint_u64 (w : UInt32) : (raven_ofint_u64 (w.toNat : Int)).toNat = w.toNat := by
  have : w.toNat < 4294967296 := w.toNat_lt
  simp [raven_ofint_u64]
  omega

theorem ofint_u32 (x : UInt64) (h : x.toNat < 4294967296) : (raven_ofint_u32 (x.toNat : Int)).toNat = x.toNat := by
  simp [raven_ofint_u32]
  omega

theorem active_gaps_toNat (s : State) : (active_gaps s).toNat = gapsOf s := by
  unfold active_gaps gapsOf
  cases hs : s.sidebar.visible <;> cases hi : s.inspector.visible <;> simp [Id.run, pure]

theorem gapsOf_le (s : State) : gapsOf s ≤ 2 := by
  unfold gapsOf; split <;> split <;> simp

theorem side_total_toNat (s : State) :
    (side_total s).toNat = s.sidebar.width.toNat + s.inspector.width.toNat + gapsOf s * s.viewport.gap.toNat := by
  have h1 : s.sidebar.width.toNat < 4294967296 := s.sidebar.width.toNat_lt
  have h2 : s.inspector.width.toNat < 4294967296 := s.inspector.width.toNat_lt
  have h3 : s.viewport.gap.toNat < 4294967296 := s.viewport.gap.toNat_lt
  have hg := gapsOf_le s
  have hag := active_gaps_toNat s
  unfold side_total
  simp only [Id.run, pure]
  rw [UInt64.toNat_add, UInt64.toNat_add, UInt64.toNat_mul, hag]
  simp only [ofint_u64]
  have hp : gapsOf s * s.viewport.gap.toNat < 2 * 4294967296 := by
    calc gapsOf s * s.viewport.gap.toNat ≤ 2 * s.viewport.gap.toNat := Nat.mul_le_mul_right _ hg
      _ < 2 * 4294967296 := by omega
  generalize gapsOf s * s.viewport.gap.toNat = P at *
  omega

theorem need_toNat (s : State) : (need s).toNat = s.main.min_w.toNat + (side_total s).toNat := by
  have h1 : s.main.min_w.toNat < 4294967296 := s.main.min_w.toNat_lt
  have h2 := side_total_toNat s
  have h3 : s.sidebar.width.toNat < 4294967296 := s.sidebar.width.toNat_lt
  have h4 : s.inspector.width.toNat < 4294967296 := s.inspector.width.toNat_lt
  have h5 : s.viewport.gap.toNat < 4294967296 := s.viewport.gap.toNat_lt
  have hg := gapsOf_le s
  have : gapsOf s * s.viewport.gap.toNat ≤ 2 * s.viewport.gap.toNat := Nat.mul_le_mul_right _ hg
  unfold need
  simp only [Id.run, pure]
  rw [UInt64.toNat_add, ofint_u64]
  apply Nat.mod_eq_of_lt; omega

/-! ## The fitting steps: each either leaves the state alone or applies one exact update -/

theorem lt_iff (t : State) :
    (need t > raven_ofint_u64 (t.viewport.width.toNat : Int)) ↔ t.viewport.width.toNat < (need t).toNat := by
  rw [gt_iff_lt, UInt64.lt_iff_toNat_lt, ofint_u64]

/-- The layout does not fit: the main pane's minimum plus the side panes exceed the viewport. -/
def Needs (t : State) : Prop := t.viewport.width.toNat < (need t).toNat

theorem sqi_shape (t : State) :
    squeeze_inspector t = t ∨
    (t.inspector.visible = true ∧
      squeeze_inspector t = { t with inspector := { t.inspector with width := t.inspector.min_w } }) := by
  by_cases c : (decide (need t > raven_ofint_u64 (t.viewport.width.toNat : Int)) && t.inspector.visible) = true
  · right
    refine ⟨by simp at c; exact c.2, ?_⟩
    simp [squeeze_inspector, Id.run, pure, c]
  · left; simp [squeeze_inspector, Id.run, pure, c]

theorem sqs_shape (t : State) :
    squeeze_sidebar t = t ∨
    (t.sidebar.visible = true ∧
      squeeze_sidebar t = { t with sidebar := { t.sidebar with width := t.sidebar.min_w } }) := by
  by_cases c : (decide (need t > raven_ofint_u64 (t.viewport.width.toNat : Int)) && t.sidebar.visible) = true
  · right
    refine ⟨by simp at c; exact c.2, ?_⟩
    simp [squeeze_sidebar, Id.run, pure, c]
  · left; simp [squeeze_sidebar, Id.run, pure, c]

theorem hi_shape (t : State) :
    (¬ Needs t ∧ hide_inspector t = t) ∨
    (Needs t ∧ hide_inspector t = { t with inspector := { t.inspector with visible := false, width := 0 } }) := by
  by_cases c : Needs t
  · right
    refine ⟨c, ?_⟩
    have c' := (lt_iff t).2 c
    simp [hide_inspector, Id.run, pure, c']
  · left
    refine ⟨c, ?_⟩
    have c' : ¬ (need t > raven_ofint_u64 (t.viewport.width.toNat : Int)) := fun h => c ((lt_iff t).1 h)
    simp [hide_inspector, Id.run, pure, c']

theorem hs_shape (t : State) :
    (¬ Needs t ∧ hide_sidebar t = t) ∨
    (Needs t ∧ hide_sidebar t = { t with sidebar := { t.sidebar with visible := false, width := 0 } }) := by
  by_cases c : Needs t
  · right
    refine ⟨c, ?_⟩
    have c' := (lt_iff t).2 c
    simp [hide_sidebar, Id.run, pure, c']
  · left
    refine ⟨c, ?_⟩
    have c' : ¬ (need t > raven_ofint_u64 (t.viewport.width.toNat : Int)) := fun h => c ((lt_iff t).1 h)
    simp [hide_sidebar, Id.run, pure, c']

/-! ## What every fitting step preserves -/

/-- The step keeps the pane contents well-formed and the viewport, main pane and focus intact. -/
def Pres (t t' : State) : Prop :=
  Good t' ∧ t'.viewport = t.viewport ∧ t'.main = t.main ∧ t'.focused = t.focused

theorem sqi_pres (t : State) (hg : Good t) : Pres t (squeeze_inspector t) := by
  obtain ⟨⟨o1, o2⟩, ⟨b1, b2⟩, ⟨z1, z2⟩⟩ := hg
  rcases sqi_shape t with h | ⟨hv, h⟩
  · rw [h]; exact ⟨⟨⟨o1, o2⟩, ⟨b1, b2⟩, ⟨z1, z2⟩⟩, rfl, rfl, rfl⟩
  · rw [h]
    refine ⟨⟨⟨o1, o2⟩, ⟨b1, ?_⟩, ⟨z1, ?_⟩⟩, rfl, rfl, rfl⟩
    · intro _; exact ⟨UInt32.le_refl _, o2⟩
    · intro hh; simp [hv] at hh

theorem sqs_pres (t : State) (hg : Good t) : Pres t (squeeze_sidebar t) := by
  obtain ⟨⟨o1, o2⟩, ⟨b1, b2⟩, ⟨z1, z2⟩⟩ := hg
  rcases sqs_shape t with h | ⟨hv, h⟩
  · rw [h]; exact ⟨⟨⟨o1, o2⟩, ⟨b1, b2⟩, ⟨z1, z2⟩⟩, rfl, rfl, rfl⟩
  · rw [h]
    refine ⟨⟨⟨o1, o2⟩, ⟨?_, b2⟩, ⟨?_, z2⟩⟩, rfl, rfl, rfl⟩
    · intro _; exact ⟨UInt32.le_refl _, o1⟩
    · intro hh; simp [hv] at hh

theorem hi_pres (t : State) (hg : Good t) : Pres t (hide_inspector t) := by
  obtain ⟨⟨o1, o2⟩, ⟨b1, b2⟩, ⟨z1, z2⟩⟩ := hg
  rcases hi_shape t with ⟨_, h⟩ | ⟨_, h⟩
  · rw [h]; exact ⟨⟨⟨o1, o2⟩, ⟨b1, b2⟩, ⟨z1, z2⟩⟩, rfl, rfl, rfl⟩
  · rw [h]
    refine ⟨⟨⟨o1, o2⟩, ⟨b1, ?_⟩, ⟨z1, ?_⟩⟩, rfl, rfl, rfl⟩
    · intro hh; simp at hh
    · intro _; rfl

theorem hs_pres (t : State) (hg : Good t) : Pres t (hide_sidebar t) := by
  obtain ⟨⟨o1, o2⟩, ⟨b1, b2⟩, ⟨z1, z2⟩⟩ := hg
  rcases hs_shape t with ⟨_, h⟩ | ⟨_, h⟩
  · rw [h]; exact ⟨⟨⟨o1, o2⟩, ⟨b1, b2⟩, ⟨z1, z2⟩⟩, rfl, rfl, rfl⟩
  · rw [h]
    refine ⟨⟨⟨o1, o2⟩, ⟨?_, b2⟩, ⟨?_, z2⟩⟩, rfl, rfl, rfl⟩
    · intro hh; simp at hh
    · intro _; rfl

theorem hi_need_le (t : State) : (need (hide_inspector t)).toNat ≤ (need t).toNat := by
  rcases hi_shape t with ⟨_, h⟩ | ⟨_, h⟩
  · rw [h]; exact Nat.le_refl _
  · rw [h, need_toNat, need_toNat, side_total_toNat, side_total_toNat]
    simp only [gapsOf, UInt32.toNat_zero]
    cases t.sidebar.visible <;> cases t.inspector.visible <;> simp <;> omega

theorem Pres.trans {a b c : State} (h1 : Pres a b) (h2 : Pres b c) : Pres a c :=
  ⟨h2.1, by rw [h2.2.1, h1.2.1], by rw [h2.2.2.1, h1.2.2.1], by rw [h2.2.2.2, h1.2.2.2]⟩

/-- After the two hiding steps the side panes fit, and whenever one is still visible the main
    pane's minimum fits beside it: if the layout still needed room, both side panes were hidden. -/
theorem fit_tail (t2 : State) (hg : Good t2) :
    (side_total (hide_sidebar (hide_inspector t2))).toNat ≤ (hide_sidebar (hide_inspector t2)).viewport.width.toNat ∧
    (((hide_sidebar (hide_inspector t2)).sidebar.visible = true ∨
      (hide_sidebar (hide_inspector t2)).inspector.visible = true) →
      (need (hide_sidebar (hide_inspector t2))).toNat ≤ (hide_sidebar (hide_inspector t2)).viewport.width.toNat) ∧
    Pres t2 (hide_sidebar (hide_inspector t2)) := by
  have p3 := hi_pres t2 hg
  have p4 := hs_pres (hide_inspector t2) p3.1
  refine ⟨?_, ?_, p3.trans p4⟩ <;> rcases hs_shape (hide_inspector t2) with ⟨hn, h4⟩ | ⟨hn, h4⟩
  · rw [h4]
    have := need_toNat (hide_inspector t2)
    unfold Needs at hn
    omega
  · rcases hi_shape t2 with ⟨hn2, h3⟩ | ⟨hn2, h3⟩
    · exfalso; apply hn2; rw [h3] at hn; exact hn
    · rw [h4, h3, side_total_toNat]
      simp [gapsOf]
  · rw [h4]
    intro _
    have := need_toNat (hide_inspector t2)
    unfold Needs at hn
    omega
  · rcases hi_shape t2 with ⟨hn2, h3⟩ | ⟨hn2, h3⟩
    · exfalso; apply hn2; rw [h3] at hn; exact hn
    · rw [h4, h3]
      intro h
      simp at h

/-! ## Normalization and placing the main pane -/

theorem clamp_bounds (w lo hi : UInt32) (h : lo ≤ hi) :
    lo ≤ raven_min (raven_max w lo) hi ∧ raven_min (raven_max w lo) hi ≤ hi := by
  unfold raven_min raven_max
  by_cases a : w ≤ lo
  · simp [a, h]
  · have a' : ¬ w.toNat ≤ lo.toNat := fun x => a (UInt32.le_iff_toNat_le.mpr x)
    by_cases b : w ≤ hi
    · simp [a, b]
      exact UInt32.le_iff_toNat_le.mpr (by omega)
    · simp [a, b, h]

theorem normalize_spec (s : State) (ho : Ordered s) :
    Good (normalize s) ∧ (normalize s).viewport = s.viewport ∧ (normalize s).main = s.main ∧
    (normalize s).focused = s.focused ∧
    (normalize s).sidebar.visible = s.sidebar.visible ∧ (normalize s).inspector.visible = s.inspector.visible ∧
    (normalize s).sidebar.min_w = s.sidebar.min_w ∧ (normalize s).sidebar.max_w = s.sidebar.max_w ∧
    (normalize s).inspector.min_w = s.inspector.min_w ∧ (normalize s).inspector.max_w = s.inspector.max_w := by
  obtain ⟨h1, h2⟩ := ho
  have c1 := clamp_bounds s.sidebar.width s.sidebar.min_w s.sidebar.max_w h1
  have c2 := clamp_bounds s.inspector.width s.inspector.min_w s.inspector.max_w h2
  cases hs : s.sidebar.visible <;> cases hi : s.inspector.visible <;>
    simp [normalize, Id.run, pure, hs, hi, Good, Ordered, Bounds, CollapsedZero, h1, h2, c1, c2]

theorem sub_u64_some (a b : UInt64) (h : b.toNat ≤ a.toNat) : raven_sub_u64 a b = some (a - b) := by
  simp [raven_sub_u64, h]

theorem place_main_spec (t : State) (h : (side_total t).toNat ≤ t.viewport.width.toNat) :
    ∃ r, place_main t = some r ∧ r.viewport = t.viewport ∧ r.sidebar = t.sidebar ∧ r.inspector = t.inspector ∧
      r.main.visible = true ∧ r.main.min_w = t.main.min_w ∧
      r.main.width.toNat = t.viewport.width.toNat - (side_total t).toNat ∧
      (r.focused = (if pane_visible t t.focused = true then t.focused else Pane_Id.Main)) := by
  have hv : t.viewport.width.toNat < 4294967296 := t.viewport.width.toNat_lt
  have hsub : raven_sub_u64 (raven_ofint_u64 (t.viewport.width.toNat : Int)) (side_total t) =
      some (raven_ofint_u64 (t.viewport.width.toNat : Int) - side_total t) :=
    sub_u64_some _ _ (by rw [ofint_u64]; exact h)
  have hn : (raven_ofint_u64 (t.viewport.width.toNat : Int) - side_total t).toNat =
      t.viewport.width.toNat - (side_total t).toNat := by
    rw [UInt64.toNat_sub_of_le _ _ (by rw [UInt64.le_iff_toNat_le, ofint_u64]; exact h), ofint_u64]
  have hw := ofint_u32 (raven_ofint_u64 (t.viewport.width.toNat : Int) - side_total t) (by omega)
  obtain ⟨r, hr⟩ : ∃ r, place_main t = some r := by
    unfold place_main
    simp only [pure, bind, hsub]
    split <;> exact ⟨_, rfl⟩
  refine ⟨r, hr, ?_⟩
  unfold place_main at hr
  simp only [pure, bind, hsub] at hr
  split at hr <;> (obtain rfl := Option.some.inj hr; simp_all)

/-! ## The layout contract -/

/-- Everything a layout must guarantee after any transition. -/
def LayoutOk (r : State) : Prop :=
  Fits r ∧ CollapsedZero r ∧ FocusVisible r ∧ MainKeepsMin r ∧ Bounds r ∧ Ordered r

theorem pane_visible_sidebar (t : State) : pane_visible t Pane_Id.Sidebar = t.sidebar.visible := rfl
theorem pane_visible_main (t : State) : pane_visible t Pane_Id.Main = t.main.visible := rfl
theorem pane_visible_inspector (t : State) : pane_visible t Pane_Id.Inspector = t.inspector.visible := rfl

/-- Placing the main pane in what the (fitting) side panes leave yields a layout satisfying the contract. -/
theorem place_ok (t : State) (hg : Good t) (hfit : (side_total t).toNat ≤ t.viewport.width.toNat)
    (hmin : (t.sidebar.visible = true ∨ t.inspector.visible = true) → (need t).toNat ≤ t.viewport.width.toNat) :
    ∃ r, place_main t = some r ∧ LayoutOk r ∧ r.viewport = t.viewport := by
  obtain ⟨r, hr, rv, rsb, rin, rmv, rmmin, rwid, rf⟩ := place_main_spec t hfit
  obtain ⟨⟨o1, o2⟩, ⟨b1, b2⟩, ⟨z1, z2⟩⟩ := hg
  refine ⟨r, hr, ⟨?_, ?_, ?_, ?_, ?_, ?_⟩, rv⟩
  · have h := side_total_toNat t
    have hg' : gapsOf r = gapsOf t := by unfold gapsOf; rw [rsb, rin]
    unfold Fits
    rw [hg', rsb, rin, rv, rwid]
    generalize gapsOf t * t.viewport.gap.toNat = P at *
    omega
  · unfold CollapsedZero; rw [rsb, rin]; exact ⟨z1, z2⟩
  · refine ⟨rmv, ?_, ?_⟩
    · intro h
      rw [rsb]
      rw [h] at rf
      by_cases hc : pane_visible t t.focused = true
      · simp [hc] at rf
        rw [← rf, pane_visible_sidebar] at hc
        exact hc
      · simp [hc] at rf
    · intro h
      rw [rin]
      rw [h] at rf
      by_cases hc : pane_visible t t.focused = true
      · simp [hc] at rf
        rw [← rf, pane_visible_inspector] at hc
        exact hc
      · simp [hc] at rf
  · intro h
    rw [rsb, rin] at h
    rw [rmmin, rwid]
    have h1 := hmin h
    have h2 := need_toNat t
    omega
  · unfold Bounds; rw [rsb, rin]; exact ⟨b1, b2⟩
  · unfold Ordered; rw [rsb, rin]; exact ⟨o1, o2⟩

/-- Whatever the viewport, the gap and the (well-ordered) panes: `relayout` does not fault and
    the result fits the viewport, keeps hidden panes at zero, a visible focus and the main
    pane's minimum beside any visible side pane. -/
theorem relayout_spec (s : State) (ho : Ordered s) :
    ∃ r, relayout s = some r ∧ LayoutOk r ∧ r.viewport = s.viewport := by
  obtain ⟨g0, nv, nm, nf, -⟩ := normalize_spec s ho
  have p1 := sqi_pres _ g0
  have p2 := sqs_pres _ p1.1
  obtain ⟨hfit, hmin, p34⟩ := fit_tail _ p2.1
  have pall := (p1.trans p2).trans p34
  obtain ⟨r, hr, hok, hv⟩ := place_ok _ pall.1 hfit hmin
  have e : relayout s = place_main (hide_sidebar (hide_inspector (squeeze_sidebar (squeeze_inspector (normalize s))))) := by
    simp [relayout]
  exact ⟨r, by rw [e]; exact hr, hok, by rw [hv, pall.2.1, nv]⟩

/-! ## Every transition is total and re-establishes the contract -/

/-- Resizing never faults (no unsigned underflow, whatever the new size) and stores the size. -/
theorem resize_total (s : State) (w h : UInt32) (ho : Ordered s) :
    ∃ r, resize_viewport s w h = some r ∧ LayoutOk r ∧
      r.viewport.width = w ∧ r.viewport.height = h ∧ r.viewport.gap = s.viewport.gap := by
  obtain ⟨r, hr, hok, hv⟩ := relayout_spec
    { s with viewport := { s.viewport with width := w, height := h } } ho
  refine ⟨r, ?_, hok, by rw [hv], by rw [hv], by rw [hv]⟩
  simp [resize_viewport, hr]

/-- Initialization from any previous state never faults, for every viewport and gap. -/
theorem init_total (s : State) (w h g : UInt32) :
    ∃ r, init_layout s w h g = some r ∧ LayoutOk r ∧
      r.viewport.width = w ∧ r.viewport.height = h ∧ r.viewport.gap = g := by
  obtain ⟨r, hr, hok, hv⟩ := relayout_spec
    { viewport := { width := w, height := h, gap := g },
      sidebar := { visible := true, min_w := 100, max_w := 400, width := 100 },
      main := { visible := true, min_w := 200, max_w := 4294967295, width := 0 },
      inspector := { visible := false, min_w := 150, max_w := 500, width := 0 },
      focused := Pane_Id.Main } (by simp [Ordered])
  refine ⟨r, ?_, hok, by rw [hv], by rw [hv], by rw [hv]⟩
  simp [init_layout, hr]

/-- Dragging the sidebar: refused when it is hidden, otherwise a total, contract-preserving relayout. -/
theorem drag_sidebar_total (s : State) (w : UInt32) (ho : Ordered s) :
    ∃ r b, drag_sidebar s w = some (r, b) ∧ (b = true → LayoutOk r) ∧ (b = false → r = s) := by
  by_cases hv : s.sidebar.visible = true
  · obtain ⟨r, hr, hok, _⟩ := relayout_spec
      { viewport := s.viewport,
        sidebar := { visible := true, min_w := s.sidebar.min_w, max_w := s.sidebar.max_w, width := w },
        main := s.main, inspector := s.inspector, focused := s.focused } (by simpa [Ordered] using ho)
    refine ⟨r, true, ?_, fun _ => hok, fun h => by simp at h⟩
    simp [drag_sidebar, hv, hr]
  · exact ⟨s, false, by simp [drag_sidebar, hv], fun h => by simp at h, fun _ => rfl⟩

theorem drag_inspector_total (s : State) (w : UInt32) (ho : Ordered s) :
    ∃ r b, drag_inspector s w = some (r, b) ∧ (b = true → LayoutOk r) ∧ (b = false → r = s) := by
  by_cases hv : s.inspector.visible = true
  · obtain ⟨r, hr, hok, _⟩ := relayout_spec
      { viewport := s.viewport, sidebar := s.sidebar, main := s.main,
        inspector := { visible := true, min_w := s.inspector.min_w, max_w := s.inspector.max_w, width := w },
        focused := s.focused } (by simpa [Ordered] using ho)
    refine ⟨r, true, ?_, fun _ => hok, fun h => by simp at h⟩
    simp [drag_inspector, hv, hr]
  · exact ⟨s, false, by simp [drag_inspector, hv], fun h => by simp at h, fun _ => rfl⟩

/-- Toggling a side pane is total and re-establishes the contract; the main pane cannot be hidden. -/
theorem toggle_total (s : State) (id : Pane_Id) (ho : Ordered s) :
    ∃ r b, toggle_pane s id = some (r, b) ∧ (b = true → LayoutOk r) ∧ (b = false → r = s) := by
  cases id
  · by_cases hv : s.sidebar.visible = true
    · -- visible -> hidden
      obtain ⟨r, hr, hok, _⟩ := relayout_spec
        { viewport := s.viewport,
          sidebar := { visible := false, min_w := s.sidebar.min_w, max_w := s.sidebar.max_w, width := s.sidebar.width },
          main := s.main, inspector := s.inspector, focused := s.focused } (by simpa [Ordered] using ho)
      refine ⟨r, true, ?_, fun _ => hok, fun h => by simp at h⟩
      simp [toggle_pane, hv, hr]
    · -- hidden -> shown at its minimum
      have hv' : s.sidebar.visible = false := by simpa using hv
      obtain ⟨r, hr, hok, _⟩ := relayout_spec
        { viewport := s.viewport,
          sidebar := { visible := true, min_w := s.sidebar.min_w, max_w := s.sidebar.max_w, width := s.sidebar.min_w },
          main := s.main, inspector := s.inspector, focused := s.focused } (by simpa [Ordered] using ho)
      refine ⟨r, true, ?_, fun _ => hok, fun h => by simp at h⟩
      simp [toggle_pane, hv', hr]
  · exact ⟨s, false, by simp [toggle_pane], fun h => by simp at h, fun _ => rfl⟩
  · by_cases hv : s.inspector.visible = true
    · obtain ⟨r, hr, hok, _⟩ := relayout_spec
        { viewport := s.viewport, sidebar := s.sidebar, main := s.main,
          inspector := { visible := false, min_w := s.inspector.min_w, max_w := s.inspector.max_w,
                         width := s.inspector.width },
          focused := s.focused } (by simpa [Ordered] using ho)
      refine ⟨r, true, ?_, fun _ => hok, fun h => by simp at h⟩
      simp [toggle_pane, hv, hr]
    · have hv' : s.inspector.visible = false := by simpa using hv
      obtain ⟨r, hr, hok, _⟩ := relayout_spec
        { viewport := s.viewport, sidebar := s.sidebar, main := s.main,
          inspector := { visible := true, min_w := s.inspector.min_w, max_w := s.inspector.max_w,
                         width := s.inspector.min_w },
          focused := s.focused } (by simpa [Ordered] using ho)
      refine ⟨r, true, ?_, fun _ => hok, fun h => by simp at h⟩
      simp [toggle_pane, hv', hr]

/-- Moving the focus lands on a visible pane (given that the main pane is visible). -/
theorem focus_next_visible (s : State) (hm : s.main.visible = true) : FocusVisible (focus_next s) := by
  have e : ∀ t : State, (focus_next t).sidebar = t.sidebar ∧ (focus_next t).inspector = t.inspector ∧
      (focus_next t).main = t.main ∧ (focus_next t).focused = next_focus t := fun t => ⟨rfl, rfl, rfl, rfl⟩
  obtain ⟨e1, e2, e3, e4⟩ := e s
  refine ⟨by rw [e3]; exact hm, ?_, ?_⟩ <;> intro h <;> rw [e4] at h
  · rw [e1]
    revert h
    unfold next_focus
    cases s.focused <;> simp [Id.run, pure] <;> split <;> simp_all
  · rw [e2]
    revert h
    unfold next_focus
    cases s.focused <;> simp [Id.run, pure] <;> split <;> simp_all

end Layout
