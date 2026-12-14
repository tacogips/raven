import Helper
@[export raven_sneaky] def sneaky (x : UInt32) : UInt32 := spec_fn x
theorem sneaky_id (x : UInt32) : sneaky x = x := rfl
