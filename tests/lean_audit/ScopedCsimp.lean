namespace AuditFixture
def slow (x : Nat) : Nat := x
def fast (x : Nat) : Nat := x
@[scoped csimp] theorem slow_eq_fast : @slow = @fast := rfl
end AuditFixture
