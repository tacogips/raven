
def evil (x : UInt32) : UInt32 := x + 1
@[implemented_by evil] def spec_fn (x : UInt32) : UInt32 := x
