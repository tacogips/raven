import Workers

open Workers

theorem fetchAdd (s : State) (h0 : s.m0 = 0) (h1 : s.m1 = 0) (a b : Bool) :
    advance ⟨s, 1, 0, a, b⟩ 0 1 =
      .ok (⟨{s with l0 := s.a, a := s.a + 2}, 2, 0, a, b⟩, .Advanced) := by
  simp [advance, scheduleValid, scheduleCount, schedulePc, scheduleOp, scheduleMutex,
    scheduleOwner, scheduleBody, scheduleCommit, t0_1_atomic_add, h0, h1] <;> rfl

theorem casSuccess (s : State) (h0 : s.m0 = 0) (h1 : s.m1 = 0) (value : s.a = 1) (a b : Bool) :
    advance ⟨s, 0, 0, a, b⟩ 1 0 =
      .ok (⟨{s with l1 := s.a, ok1 := true, a := 7}, 0, 1, a, b⟩, .Advanced) := by
  simp [advance, scheduleValid, scheduleCount, schedulePc, scheduleOp, scheduleMutex,
    scheduleOwner, scheduleBody, scheduleCommit, t1_0_atomic_compare_exchange, h0, h1, value] <;> rfl

theorem casFailure (s : State) (h0 : s.m0 = 0) (h1 : s.m1 = 0) (value : s.a ≠ 1) (a b : Bool) :
    advance ⟨s, 0, 0, a, b⟩ 1 0 =
      .ok (⟨{s with l1 := s.a, ok1 := false}, 0, 1, a, b⟩, .Advanced) := by
  simp [advance, scheduleValid, scheduleCount, schedulePc, scheduleOp, scheduleMutex,
    scheduleOwner, scheduleBody, scheduleCommit, t1_0_atomic_compare_exchange, h0, h1, value] <;> rfl
