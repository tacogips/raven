/-!
Name freshness of `emit_proc` in `ir/emit_lean.odin` (the fix for the shadowing bugs).

The allocator reserves the type names and namespace, then inserts each chosen name.
The local stream tries the base and decimal suffixes starting at the local id. For quoted
identifiers the suffix goes inside the guillemets. The state stream tries the base,
then the base with _state and finally decimal suffixes starting at 2.
Both streams are injective by decimal decoding. The model assumes unbounded natural
counters and starts after the Odin identifier has been converted to its Lean spelling.
-/

namespace NameFreshness

structure Req where
  cand : Nat → String
  inj : Function.Injective cand


/-- Recover each numeric suffix by reading its decimal digits. -/
theorem decimal_injective : Function.Injective Nat.repr := by
  intro m n h
  have he := congrArg (fun s : String => Nat.ofDigitChars 10 s.toList 0) h
  simpa [Nat.toList_repr] using he

/-- A quoted identifier has a closing guillemet after its numeric suffix. -/
def localCandidate (stem ending : String) (first : Nat) : Nat → String
  | 0 => stem ++ ending
  | i + 1 => (stem ++ "_" ++ (first + i).repr) ++ ending

theorem local_injective (stem ending : String) (first : Nat) :
    Function.Injective (localCandidate stem ending first) := by
  intro i j h
  have one : "_".length = 1 := by decide
  cases i <;> cases j <;> simp only [localCandidate, String.append_left_inj] at h
  · rfl
  · have := congrArg String.length h
    simp at this
    omega
  · have := congrArg String.length h
    simp at this
    omega
  · have := decimal_injective ((String.append_right_inj _).mp h)
    omega

/-- State parameter collisions use the original name, then _state, _state_2, ... -/
def stateCandidate (base : String) : Nat → String
  | 0 => base
  | i + 1 => localCandidate (base ++ "_state") "" 2 i

theorem state_injective (base : String) :
    Function.Injective (stateCandidate base) := by
  intro i j h
  have one : "_".length = 1 := by decide
  cases i with
  | zero =>
    cases j with
    | zero => rfl
    | succ j =>
      have := congrArg String.length h
      cases j <;> simp [stateCandidate, localCandidate] at this <;> omega
  | succ i =>
    cases j with
    | zero =>
      have := congrArg String.length h
      cases i <;> simp [stateCandidate, localCandidate] at this <;> omega
    | succ j => exact congrArg Nat.succ (local_injective (base ++ "_state") "" 2 h)

def localRequest (stem ending : String) (id : Nat) : Req :=
  ⟨localCandidate stem ending id, local_injective stem ending id⟩

def stateRequest (base : String) : Req :=
  ⟨stateCandidate base, state_injective base⟩

/-- First candidate at index `≥ i` (within `fuel` attempts) that is not yet used. -/
def search (used : List String) (c : Nat → String) : Nat → Nat → Option String
  | 0, _ => none
  | fuel + 1, i => if c i ∈ used then search used c fuel (i + 1) else some (c i)

theorem search_sound (used : List String) (c : Nat → String) :
    ∀ (fuel i : Nat) (s : String), search used c fuel i = some s → s ∉ used := by
  intro fuel
  induction fuel with
  | zero => intro i s h; simp [search] at h
  | succ n ih =>
    intro i s h
    simp only [search] at h
    split at h
    · exact ih _ _ h
    · cases h; assumption

/-- The returned name is one of the candidates. -/
theorem search_cand (used : List String) (c : Nat → String) :
    ∀ (fuel i : Nat) (s : String), search used c fuel i = some s → ∃ j, c j = s := by
  intro fuel
  induction fuel with
  | zero => intro i s h; simp [search] at h
  | succ n ih =>
    intro i s h
    simp only [search] at h
    split at h
    · exact ih _ _ h
    · cases h; exact ⟨i, rfl⟩

/-- Pigeonhole: with an injective stream, `used.length + 1` attempts always succeed. -/
theorem search_complete (used : List String) (c : Nat → String) (hc : Function.Injective c) :
    ∀ (fuel i : Nat), used.length < fuel → ∃ s, search used c fuel i = some s := by
  intro fuel i hf
  by_cases hex : ∃ j, i ≤ j ∧ j < i + fuel ∧ c j ∉ used
  · -- walk to the first free index
    have key : ∀ (fuel i : Nat), (∃ j, i ≤ j ∧ j < i + fuel ∧ c j ∉ used) →
        ∃ s, search used c fuel i = some s := by
      intro fuel
      induction fuel with
      | zero => intro i ⟨j, h1, h2, _⟩; omega
      | succ n ih =>
        intro i ⟨j, h1, h2, h3⟩
        simp only [search]
        split
        · apply ih
          refine ⟨j, ?_, by omega, h3⟩
          rcases Nat.eq_or_lt_of_le h1 with h | h
          · subst h; contradiction
          · omega
        · exact ⟨_, rfl⟩
    exact key fuel i hex
  · exfalso
    have hall : ∀ j, i ≤ j → j < i + fuel → c j ∈ used := by
      intro j h1 h2
      exact Classical.byContradiction fun hn => hex ⟨j, h1, h2, hn⟩
    have hnd : ((List.range fuel).map (fun j => c (i + j))).Nodup := by
      exact List.Pairwise.map _ (fun x y hxy h => hxy (by have := hc h; omega)) List.nodup_range
    have hsub : ((List.range fuel).map (fun j => c (i + j))) ⊆ used := by
      intro s hs
      simp only [List.mem_map, List.mem_range] at hs
      obtain ⟨j, hj, rfl⟩ := hs
      exact hall _ (by omega) (by omega)
    have := List.Nodup.length_le_of_subset hnd hsub
    simp at this
    omega

/-- Allocate every request in order, inserting each fresh name into the used set. -/
def allocAll : List String → List Req → List String
  | _, [] => []
  | used, r :: rs =>
    match search used r.cand (used.length + 1) 0 with
    | some n => n :: allocAll (n :: used) rs
    | none => []

theorem allocAll_length (used : List String) (rs : List Req) : (allocAll used rs).length = rs.length := by
  induction rs generalizing used with
  | nil => rfl
  | cons r rs ih =>
    obtain ⟨s, hs⟩ := search_complete used r.cand r.inj (used.length + 1) 0 (by omega)
    simp only [allocAll, hs, List.length_cons, ih]

/-- Every allocated name is fresh with respect to the initial set (type names, ...)
and all allocated names are pairwise distinct: no local shadows another local, the state
parameter, or a type. -/
theorem allocAll_fresh (rs : List Req) : ∀ (used : List String),
    (allocAll used rs).Nodup ∧ ∀ n ∈ allocAll used rs, n ∉ used := by
  induction rs with
  | nil => intro used; simp [allocAll]
  | cons r rs ih =>
    intro used
    obtain ⟨s, hs⟩ := search_complete used r.cand r.inj (used.length + 1) 0 (by omega)
    have hfresh := search_sound used r.cand _ _ _ hs
    obtain ⟨hnd, hdisj⟩ := ih (s :: used)
    simp only [allocAll, hs]
    refine ⟨?_, ?_⟩
    · refine List.nodup_cons.mpr ⟨?_, hnd⟩
      intro hmem
      exact hdisj s hmem (List.mem_cons_self)
    · intro n hn
      rcases List.mem_cons.mp hn with rfl | hn
      · exact hfresh
      · intro hu
        exact hdisj n hn (List.mem_cons_of_mem _ hu)

/-- The shape of `emit_proc`: the types seed the set; the state variable is allocated first, then
the locals.  All names are distinct and none is a type name. -/
theorem proc_names_safe (types : List String) (svar : Req) (locals : List Req) :
    (allocAll types (svar :: locals)).Nodup ∧
      ∀ n ∈ allocAll types (svar :: locals), n ∉ types :=
  allocAll_fresh (svar :: locals) types

/-- Without pigeonhole progress the allocator would return fewer names than requests; it never does. -/
theorem proc_names_total (types : List String) (svar : Req) (locals : List Req) :
    (allocAll types (svar :: locals)).length = locals.length + 1 := by
  rw [allocAll_length]; rfl

/-- Concrete collisions in both streams, including a quoted identifier. -/
theorem collision_is_resolved :
    allocAll ["Mode", "Mode_state"] [stateRequest "Mode"] = ["Mode_state_2"] := by
  decide

theorem double_collision_is_resolved :
    allocAll ["x", "x_3", "x_4", "«x»", "«x_3»"]
      [localRequest "x" "" 3, localRequest "«x" "»" 3] = ["x_5", "«x_4»"] := by
  decide

end NameFreshness
