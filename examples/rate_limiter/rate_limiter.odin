package main

// Token-bucket rate limiter, written independently of the Lean definitions.
// This file does not import lean-odin and never calls Lean; the arithmetic is
// done in u64 and clamped, instead of the saturation tests used in Lean.
//
// Mutation hook: -define:RAVEN_RL_MUTANT=true makes Consume grant a request
// whose cost equals the remaining tokens only when it is strictly smaller
// (`cost < tokens`). Both the Quint model and the Lean semantics require
// `cost <= tokens`, so replay must report ODIN != QUINT and ODIN != LEAN.

MUTANT :: #config(RAVEN_RL_MUTANT, false)

Limiter :: struct {
    tokens:   u32,
    capacity: u32,
    consumed: u32,
    rejected: u32,
}

@(private = "file")
saturate :: proc(v: u64) -> u32 {
    return u32(min(v, u64(max(u32))))
}

limiter_init :: proc(l: ^Limiter, cap: u32) {
    l^ = Limiter{tokens = cap, capacity = cap}
}

limiter_refill :: proc(l: ^Limiter, amount: u32) {
    l.tokens = u32(min(u64(l.tokens) + u64(amount), u64(l.capacity)))
}

limiter_consume :: proc(l: ^Limiter, cost: u32) {
    fits := cost < l.tokens if MUTANT else cost <= l.tokens
    if fits {
        l.tokens -= cost
        l.consumed = saturate(u64(l.consumed) + u64(cost))
    } else {
        l.rejected = saturate(u64(l.rejected) + 1)
    }
}

limiter_reset :: proc(l: ^Limiter) {
    l.tokens = l.capacity
    l.consumed = 0
    l.rejected = 0
}
