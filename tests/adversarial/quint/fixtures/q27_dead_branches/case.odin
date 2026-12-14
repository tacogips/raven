package fx

// Constructs the emitter has code for (enum ordering, bool -> int conversion)
// or would emit an integer for where Quint needs a constructor (int -> enum).
// The frontend must keep rejecting them, or the emitter must handle them.
Mode :: enum u8 {
    Closed,
    Open,
}

order :: proc(a, b: Mode) -> bool {
    return a < b
}

b2i :: proc(a: bool) -> i32 {
    return i32(a)
}

from_int :: proc(x: u8) -> Mode {
    return Mode(x)
}
