package fx

// Ordinary Odin identifiers that are Lean 4.36 tokens and are missing from
// LEAN_RESERVED (ir/emit_lean.odin). Each one was confirmed on its own with
// real Lean: `def f (<word> : Int32)` is a parse error. Probed and accepted
// by Lean as identifiers: module private default set all only assert panic
// throw is induction cases extern prelude exact intro simp rfl admit lemma
// _root_ self main grind omega trivial assumption deprecated unreachable.

k_suffices :: proc(suffices: i32) -> i32 { return suffices + 1 }
k_noncomputable :: proc(noncomputable: i32) -> i32 { return noncomputable + 1 }
k_while :: proc(while: i32) -> i32 { return while + 1 }
k_include :: proc(include: i32) -> i32 { return include + 1 }
k_meta :: proc(meta: i32) -> i32 { return meta + 1 }
k_public :: proc(public: i32) -> i32 { return public + 1 }
k_nonrec :: proc(nonrec: i32) -> i32 { return nonrec + 1 }
k_sorry :: proc(sorry: i32) -> i32 { return sorry + 1 }
k_generalizing :: proc(generalizing: i32) -> i32 { return generalizing + 1 }
k_coinductive :: proc(coinductive: i32) -> i32 { return coinductive + 1 }
k_matches :: proc(matches: i32) -> i32 { return matches + 1 }
k_seal :: proc(seal: i32) -> i32 { return seal + 1 }
k_unseal :: proc(unseal: i32) -> i32 { return unseal + 1 }
