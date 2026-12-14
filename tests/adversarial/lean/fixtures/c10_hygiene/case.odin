package fx

// Positive control. Declarations named like the Lean functions and classes behind the notation
// the extraction uses (`!`, `&&`, `||`, `≤`, `+`, `if`, `decide`, `&&&`).
// They live in the namespace of the extraction; the notation must still mean
// the Lean builtin.

LE :: struct {
    le: i32,
}

HAdd :: struct {
    hAdd: i32,
}

Neg :: enum u8 {
    neg,
    other,
}

not :: proc(b: bool) -> bool {
    return b
}

and :: proc(a, b: bool) -> bool {
    return a != b
}

or :: proc(a, b: bool) -> bool {
    return a == b
}

ite :: proc(c: bool, a, b: i32) -> i32 {
    if c {
        return b
    }
    return a
}

max :: proc(a, b: i32) -> i32 {
    return a
}

instDecidableAnd :: proc(a: i32) -> i32 {
    return a
}

logic :: proc(a, b: bool) -> bool {
    return !a && (b || !b) || a && !b
}

arith :: proc(x: LE, y: HAdd, n: Neg) -> i32 {
    r := x.le + y.hAdd
    if x.le <= y.hAdd && n == .neg {
        r = -r
    }
    if r >= 100 || r < -100 {
        r = r & 0xFF
    }
    return r
}

uses :: proc(a, b: bool, v: i32) -> i32 {
    if not(a) && and(a, b) || or(a, b) {
        return ite(a, v, 2) + max(v, 3)
    }
    return instDecidableAnd(v)
}
