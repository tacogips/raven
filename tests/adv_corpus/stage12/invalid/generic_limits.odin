package corpus

// Instantiation that never terminates, name collisions, bad arguments of a parametric type and a
// generic body that is only wrong for one instance. Valid Odin unless noted.
// odin-check: fails
// expect: E_MONO_CYCLE 16:17
// expect: E_MONO_CYCLE 25:12
// expect: E_MONO_COLLISION 46:8
// expect: E_GENERIC_SPEC 50:17
// expect: E_ARITY 55:8
// expect: E_CONST_RANGE 64:14
// expect: E_UNSUPPORTED_TYPE 69:12
// expect: E_TYPE_MISMATCH 77:21

Wrap :: struct($T: typeid) {
    inner: Wrap(Wrap(T)),
}

Box :: struct($T: typeid) {
    v: T,
}

// every call needs the instance for a deeper Box: 1, 2, ... never reaches a fixed point
grow :: proc(x: $T, n: u32) -> u32 {
    return grow(Box(T){x}, n)
}

use_wrap :: proc() {
    w: Wrap(u8)
}

start :: proc() -> u32 {
    return grow(u8(1), 3)
}

Pair__u8__u8 :: struct {
    z: u8,
}

Pair :: struct($A: typeid, $B: typeid) {
    first: A,
    second: B,
}

collide :: proc() -> u8 {
    p: Pair(u8, u8)
    return p.first
}

bare :: proc(p: Pair) -> u8 {
    return 0
}

too_few :: proc() -> u8 {
    p: Pair(u8)
    return 0
}

Fixed :: struct($N: u8) {
    data: [N]u8,
}

big :: proc() -> u8 {
    f: Fixed(300)
    return f.data[0]
}

not_a_type :: proc() {
    b: Box(7)
}

Sized :: struct($T: typeid, $N: u32) {
    data: [N]T,
}

typed_const :: proc() {
    s: Sized(u8, u8(3))
}
