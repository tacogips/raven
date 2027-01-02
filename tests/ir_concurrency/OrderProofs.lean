import Workers

open Workers

theorem secondOrder (s : State) (h0 : s.m0 = 2) (h1 : s.m1 = 0) (a b : Bool) :
    advance ⟨s, 0, 1, a, b⟩ 1 1 =
      .ok (⟨{s with m1 := 2}, 0, 2, true, b⟩, .Advanced) := by
  rcases s with ⟨x, payload, l0, l1, m0, m1, b0, b1⟩
  change m0 = 2 at h0
  change m1 = 0 at h1
  subst m0
  subst m1
  cases a <;> cases b <;> rfl
