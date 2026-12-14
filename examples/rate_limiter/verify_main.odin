package main

// Triple-oracle runner for specs/rate_limiter.qnt:
//   QUINT  expected states from real ITF traces
//   LEAN   proofs/RateLimiter.lean, compiled and called through raven_rl_* exports
//   ODIN   rate_limiter.odin, which never touches Lean
// Usage: verify TRACE...   (exit 0 only if all three agree on every step)

import "core:os"
import q "../../quint-odin"

Op :: enum u8 { Init = 0, Refill = 1, Consume = 2, Reset = 3 }

@(private = "file")
split :: proc(a: Action) -> (op: Op, arg: u32, ok: bool) {
    switch act in a {
    case Action_Init:    return .Init, to_u32(act.value)
    case Action_Refill:  return .Refill, to_u32(act.value)
    case Action_Consume: return .Consume, to_u32(act.value)
    case Action_Reset:   return .Reset, 0, true
    }
    return .Init, 0, false
}

@(private = "file")
to_u32 :: proc(v: i64) -> (u32, bool) {
    if v < 0 || v > i64(max(u32)) { return 0, false }
    return u32(v), true
}

odin_init :: proc(s: ^Limiter, a: Action) -> bool {
    act, is_init := a.(Action_Init)
    if !is_init { return false }
    cap, ok := to_u32(act.value)
    if !ok { return false }
    limiter_init(s, cap)
    return true
}

odin_step :: proc(s: ^Limiter, a: Action) -> bool {
    op, arg, ok := split(a)
    if !ok { return false }
    switch op {
    case .Init:    return false // Init is only valid as the first state
    case .Refill:  limiter_refill(s, arg)
    case .Consume: limiter_consume(s, arg)
    case .Reset:   limiter_reset(s)
    }
    return true
}

// One Lean transition: the next state is read field by field from the exports.
@(private = "file")
lean_apply :: proc(s: ^Limiter, op: Op, arg: u32) {
    prev := s^
    s.tokens   = raven_rl_tokens(u8(op), arg, prev.tokens, prev.capacity, prev.consumed, prev.rejected)
    s.capacity = raven_rl_capacity(u8(op), arg, prev.tokens, prev.capacity, prev.consumed, prev.rejected)
    s.consumed = raven_rl_consumed(u8(op), arg, prev.tokens, prev.capacity, prev.consumed, prev.rejected)
    s.rejected = raven_rl_rejected(u8(op), arg, prev.tokens, prev.capacity, prev.consumed, prev.rejected)
}

lean_init :: proc(s: ^Limiter, a: Action) -> bool {
    act, is_init := a.(Action_Init)
    if !is_init { return false }
    arg, ok := to_u32(act.value)
    if !ok { return false }
    s^ = {}
    lean_apply(s, .Init, arg)
    return true
}

lean_step :: proc(s: ^Limiter, a: Action) -> bool {
    op, arg, ok := split(a)
    if !ok || op == .Init { return false }
    lean_apply(s, op, arg)
    return true
}

compare_expected :: proc(s: ^Limiter, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
    ok := q.check_field(diffs, "tokens", e.tokens, i64(s.tokens))
    ok = q.check_field(diffs, "capacity", e.capacity, i64(s.capacity)) && ok
    ok = q.check_field(diffs, "consumed", e.consumed, i64(s.consumed)) && ok
    ok = q.check_field(diffs, "rejected", e.rejected, i64(s.rejected)) && ok
    return ok
}

// expected = Lean's value, actual = Odin's value.
compare_impls :: proc(odin, lean: ^Limiter, diffs: ^[dynamic]q.Field_Diff) -> bool {
    ok := q.check_field(diffs, "tokens", lean.tokens, odin.tokens)
    ok = q.check_field(diffs, "capacity", lean.capacity, odin.capacity) && ok
    ok = q.check_field(diffs, "consumed", lean.consumed, odin.consumed) && ok
    ok = q.check_field(diffs, "rejected", lean.rejected, odin.rejected) && ok
    return ok
}

action_name :: proc(a: Action) -> string {
    switch _ in a {
    case Action_Init:    return "Init"
    case Action_Refill:  return "Refill"
    case Action_Consume: return "Consume"
    case Action_Reset:   return "Reset"
    }
    return "?"
}

main :: proc() {
    if raven_initialize() != 1 { os.exit(4) }
    c := q.Contract(Limiter, Expected, Action){
        name             = "rate_limiter",
        decode_action    = decode_action,
        decode_expected  = decode_expected,
        odin_init        = odin_init,
        odin_step        = odin_step,
        lean_init        = lean_init,
        lean_step        = lean_step,
        compare_expected = compare_expected,
        compare_impls    = compare_impls,
        action_name      = action_name,
    }
    os.exit(q.contract_cli(c))
}
