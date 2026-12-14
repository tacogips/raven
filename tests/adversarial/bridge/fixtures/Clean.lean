-- Positive control: one scalar export with a real theorem. Must be accepted.
@[export raven_ctl_clamp]
def ctlClamp (pos limit : UInt32) : UInt32 :=
  if pos ≤ limit then pos else limit

theorem ctlClamp_le (pos limit : UInt32) : ctlClamp pos limit ≤ limit := by
  unfold ctlClamp
  by_cases h : pos ≤ limit <;> simp [h]
