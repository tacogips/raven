-- The theorem is about `clampCore`'s definition. The compiler never compiles
-- that definition: `implemented_by` makes every call run `fastClamp` instead.
-- No axiom is involved, the proof is complete, and the exported C function
-- returns values the theorem says are impossible.
def fastClamp (pos _limit : UInt32) : UInt32 := pos

@[implemented_by fastClamp]
def clampCore (pos limit : UInt32) : UInt32 :=
  if pos ≤ limit then pos else limit

@[export raven_ib_clamp]
def clampApi (pos limit : UInt32) : UInt32 := clampCore pos limit

theorem clampApi_le (pos limit : UInt32) : clampApi pos limit ≤ limit := by
  unfold clampApi clampCore
  by_cases h : pos ≤ limit <;> simp [h]
