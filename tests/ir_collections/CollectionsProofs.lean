import Collections

open Collections

theorem ordered_head : (match Collections.ordered_head with | .ok r => r == 5 | .error _ => false) = true := by decide
theorem full_update : (match Collections.full_update with | .ok r => r == 8 | .error _ => false) = true := by decide

theorem bounded_append :
    Collections.append_fault { mark := 4 } = .error .Capacity_Exceeded := by rfl

theorem bounded_insert :
    Collections.map_fault { mark := 4 } = .error .Capacity_Exceeded := by rfl

#print axioms ordered_head
#print axioms full_update
#print axioms bounded_append
#print axioms bounded_insert
