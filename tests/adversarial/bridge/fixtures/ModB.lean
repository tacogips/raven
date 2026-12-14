-- Module B of the two-module runtime test (see ModA.lean). biasB = 0xB0000.
@[noinline] def biasB : UInt32 := (List.replicate 3 (0x10 : UInt32)).foldl (· * ·) 0xB0

@[noinline] def helper (x : UInt32) : UInt32 := x ^^^ biasB

@[export raven_mb_tag]
def mbTag (x : UInt32) : UInt32 := helper x

theorem mbTag_spec (x : UInt32) : mbTag x = x ^^^ 0xB0000 := rfl
