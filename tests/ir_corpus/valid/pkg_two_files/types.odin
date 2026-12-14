package corpus

// A package may span several files; declarations resolve across them.

Phase :: enum u8 {
    Idle,
    Busy,
    Done,
}

Job :: struct {
    phase: Phase,
    left:  u8,
}
