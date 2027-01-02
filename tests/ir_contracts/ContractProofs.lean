import ContractModel

open ContractModel

theorem apply_ok (s : State) (success : Bool) :
    ContractModel.apply s success = .ok (⟨9⟩, if success then 7 else 3) := by
  cases success <;> rfl

def committed (before : State) (result : Except RavenFault (State × UInt8)) : State :=
  match result with
  | .error _ => before
  | .ok value => value.1

theorem operand_first (s : State) (success : Bool) :
    operand_probe s 0 success = .error .Div_By_Zero ∧
    committed s (operand_probe s 0 success) = s := by
  cases success <;> exact ⟨rfl, rfl⟩

theorem requires_rollback (s : State) (success : Bool) :
    requires_probe s success = .error .Contract_Precondition ∧
    committed s (requires_probe s success) = s := by
  cases success <;> exact ⟨rfl, rfl⟩

theorem independent_choices (first second : Bool) :
    independent first second = .ok ((if first then 2 else 0) + (if second then 1 else 0)) := by
  cases first <;> cases second <;> rfl
