@[extern "raven_audit_fixture"] def external (x : UInt32) : UInt32 := x
theorem external_spec (x : UInt32) : external x = x := rfl
