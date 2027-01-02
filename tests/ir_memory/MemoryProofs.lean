import MemoryModel

open MemoryModel

theorem cleanup_order (s : State) (early : Bool) :
    cleanup s early = .ok (⟨321⟩, 3) := by
  cases early <;> rfl

theorem released_ok (s : State) : released s = .ok (⟨42⟩, 7) := by
  rfl

-- The public call stages state in the result. An error has no state to publish.
def committed {α : Type} (before : State) (result : Except RavenFault α)
    (stateOf : α → State) : State :=
  match result with
  | .error _ => before
  | .ok value => stateOf value

theorem dead_read (s : State) :
    MemoryModel.dead_read s = .error .Use_After_Free ∧
    committed s (MemoryModel.dead_read s) Prod.fst = s := by
  exact ⟨rfl, rfl⟩

theorem double_release (s : State) :
    MemoryModel.double_release s = .error .Double_Free ∧
    committed s (MemoryModel.double_release s) id = s := by
  exact ⟨rfl, rfl⟩

theorem leak_exit (s : State) :
    MemoryModel.leak_exit s = .error .Memory_Leak ∧
    committed s (MemoryModel.leak_exit s) id = s := by
  exact ⟨rfl, rfl⟩
