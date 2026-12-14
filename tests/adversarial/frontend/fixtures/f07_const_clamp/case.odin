package fx

// Odin folds a constant clamp as `x < lo ? lo : x > hi ? hi : x`; the frontend
// folds (and the evaluator computes) `min(max(x, lo), hi)`. They differ when
// lo > hi.
HI :: 120
LO :: 110
KA : i8 : 100

untyped_fold :: proc() -> i64 {
    return clamp(5, 7, 6)
}

typed_const :: proc() -> i8 {
    return clamp(KA, HI, LO)
}

// Positive controls: ordered bounds, and a runtime clamp with crossed bounds.
ordered :: proc() -> i64 {
    return clamp(5, 6, 7) + clamp(9, 6, 7) + clamp(-3, -2, 2)
}

runtime :: proc(x: i8, lo: i8, hi: i8) -> i8 {
    return clamp(x, lo, hi)
}
