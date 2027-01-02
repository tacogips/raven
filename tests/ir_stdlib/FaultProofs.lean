import StdlibFault
open StdlibFault

theorem zero_divisor : fault_div = .error .Div_By_Zero := by rfl
theorem zero_remainder : fault_rem = .error .Div_By_Zero := by rfl
theorem short_circuit : skipped_fault = .ok false := by rfl
theorem rollback : fault_update ⟨7⟩ = .error .Div_By_Zero := by rfl
