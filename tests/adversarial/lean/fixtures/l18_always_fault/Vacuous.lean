import Extracted
open Fx

/-! Every statement below is accepted by Lean (no sorry, no axiom). -/

theorem shl_wide_never (a : Int32) : ¬ shl_wide_no_fault a := by
  simp [shl_wide_no_fault, shl_wide, raven_shl_i32]

theorem shr_wide_never (a : UInt8) : ¬ shr_wide_no_fault a := by
  simp [shr_wide_no_fault, shr_wide, raven_shr_u8]

theorem tick_never (s : S) : ¬ tick_no_fault s := by
  simp [tick_no_fault, tick, shr_wide, raven_shr_u8]

/-- A "safety property" of `tick`: after a tick the counter is 200. Vacuously true. -/
theorem tick_reaches_200 (s s' : S) (h : tick s = some s') : s'.n = 200 := by
  simp [tick, shr_wide, raven_shr_u8] at h

/-- And its negation. -/
theorem tick_never_reaches_200 (s s' : S) (h : tick s = some s') : s'.n ≠ 200 := by
  simp [tick, shr_wide, raven_shr_u8] at h
