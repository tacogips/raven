import Workers

open Workers

theorem firstOwner (s : State) (h0 : s.m0 = 0) (h1 : s.m1 = 0) (a b : Bool) :
    advance ⟨s, 0, 0, a, b⟩ 0 0 =
      .ok (⟨{s with m0 := 1}, 1, 0, a, b⟩, .Advanced) := by
  simp [advance, scheduleValid, scheduleCount, schedulePc, scheduleOp, scheduleMutex,
    scheduleOwner, scheduleBody, scheduleCommit, h0, h1]
  first | unfold t0_0_lock0 | unfold t0_0_idle
  simp_all <;> rfl

theorem contended (s : State) (h0 : s.m0 = 1) (h1 : s.m1 = 0) (a b : Bool) :
    advance ⟨s, 1, 0, a, b⟩ 1 0 = .ok (⟨s, 1, 0, a, b⟩, .Blocked) := by
  simp [advance, scheduleValid, scheduleCount, schedulePc, scheduleOp, scheduleMutex,
    scheduleOwner, h0, h1]

theorem badRelease (s : State) (h0 : s.m0 = 1) (h1 : s.m1 = 0) (a b : Bool) :
    advance ⟨s, 1, 3, a, b⟩ 1 3 = .ok (⟨s, 1, 3, a, b⟩, .Unowned) := by
  simp [advance, scheduleValid, scheduleCount, schedulePc, scheduleOp, scheduleMutex,
    scheduleOwner, h0, h1]

theorem invalidSelection (r : RunState) :
    advance r 2 0 = .ok (r, .Invalid) := by simp [advance]

theorem bodyError (r : RunState) (f : RavenFault) :
    scheduleCommit r 0 0 0 "Lock" (.error f) = .error f := by rfl
