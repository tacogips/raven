import PointerModel

open PointerModel

theorem alias_effect (s : State) (same : Bool) :
    PointerModel.alias_effect s same =
      .ok (⟨42, 7, 8, true⟩, if same then 7 else 8) := by
  cases same <;> rfl

theorem linked_write (s : State) :
    PointerModel.linked_write s = .ok (⟨42, 4, 12, true⟩, 12) := by
  rfl

def committed {α : Type} (before : State) (result : Except RavenFault α)
    (stateOf : α → State) : State :=
  match result with
  | .error _ => before
  | .ok value => stateOf value

theorem dead_alias (s : State) :
    PointerModel.dead_alias s = .error .Use_After_Free ∧
    committed s (PointerModel.dead_alias s) Prod.fst = s := by
  exact ⟨rfl, rfl⟩

theorem null_link (s : State) :
    PointerModel.null_link s = .error .Null_Deref ∧
    committed s (PointerModel.null_link s) Prod.fst = s := by
  exact ⟨rfl, rfl⟩

theorem double_free (s : State) :
    PointerModel.double_free s = .error .Double_Free ∧
    committed s (PointerModel.double_free s) id = s := by
  exact ⟨rfl, rfl⟩
