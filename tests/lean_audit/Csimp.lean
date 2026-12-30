def slow (x : Nat) : Nat := x
def fast (x : Nat) : Nat := x
@[csimp] theorem slow_eq_fast : @slow = @fast := rfl
