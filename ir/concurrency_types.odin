package ir

Schedule :: struct {
    present: bool,
    count:   [2]u8,
    steps:   [2][8]Thread_Step,
}

Thread_Step :: struct {
    proc_index: int,
    op:         Thread_Op,
    mutex:      u8,
}

Thread_Op :: enum u8 {
    Invalid, Lock, Unlock, Read, Write_Add, Atomic_Load, Atomic_Store,
    Atomic_Add, Atomic_Compare_Exchange, Idle,
}

Run_State :: struct {
    x, a, l0, l1, m0, m1: u8,
    ok0, ok1: bool,
    pc: [2]u8,
    seen01, seen10: bool,
}

Step_Status :: enum u8 { Invalid, Advanced, Blocked, Done, Double_Lock, Unowned }
