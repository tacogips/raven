// Token-bucket rate limiter: the Quint side of the Quint/Lean/Odin transition contract.
//
// State {tokens, capacity, consumed, rejected} is a quadruple of u32 values.
// Actions: Init(cap) | Refill(amount) | Consume(cost) | Reset.
//   Refill  tokens' = min(capacity, tokens + amount)
//   Consume tokens' = tokens - cost, consumed' = sat_add(consumed, cost)   when cost <= tokens
//           rejected' = sat_add(rejected, 1)                               otherwise
//   Reset   tokens' = capacity, consumed' = 0, rejected' = 0
// Counters saturate at the u32 maximum, exactly like the Lean and Odin sides.
//
// The model is finite for TLC: at most BUDGET non-reset actions happen between
// resets. The `prev_*`, `last_kind` and `last_arg` variables are ghost state
// that lets the invariants talk about one transition; implementations compare
// only tokens/capacity/consumed/rejected.
module rate_limiter {
  type Action =
    | Init(int)
    | Refill(int)
    | Consume(int)
    | Reset

  val MAX = 4294967295
  val CAPS = Set(0, 1, 3, MAX)
  val AMOUNTS = Set(0, 1, 2, MAX)
  val BUDGET = 4

  pure def sat_add(a: int, b: int): int = if (a + b > MAX) MAX else a + b

  var tokens: int
  var capacity: int
  var consumed: int
  var rejected: int
  var budget_used: int
  var prev_tokens: int
  var prev_consumed: int
  var prev_rejected: int
  var last_kind: str
  var last_arg: int
  var last: Action

  action init = {
    nondet cap = CAPS.oneOf()
    init_at(cap)
  }

  action init_at(cap: int): bool = all {
    tokens' = cap,
    capacity' = cap,
    consumed' = 0,
    rejected' = 0,
    budget_used' = 0,
    prev_tokens' = 0,
    prev_consumed' = 0,
    prev_rejected' = 0,
    last_kind' = "init",
    last_arg' = cap,
    last' = Init(cap),
  }

  action do_refill(amount: int): bool = all {
    budget_used < BUDGET,
    tokens' = if (tokens + amount > capacity) capacity else tokens + amount,
    capacity' = capacity,
    consumed' = consumed,
    rejected' = rejected,
    budget_used' = budget_used + 1,
    prev_tokens' = tokens,
    prev_consumed' = consumed,
    prev_rejected' = rejected,
    last_kind' = "refill",
    last_arg' = amount,
    last' = Refill(amount),
  }

  action do_consume(cost: int): bool = all {
    budget_used < BUDGET,
    tokens' = if (cost <= tokens) tokens - cost else tokens,
    capacity' = capacity,
    consumed' = if (cost <= tokens) sat_add(consumed, cost) else consumed,
    rejected' = if (cost <= tokens) rejected else sat_add(rejected, 1),
    budget_used' = budget_used + 1,
    prev_tokens' = tokens,
    prev_consumed' = consumed,
    prev_rejected' = rejected,
    last_kind' = "consume",
    last_arg' = cost,
    last' = Consume(cost),
  }

  action do_reset: bool = all {
    tokens' = capacity,
    capacity' = capacity,
    consumed' = 0,
    rejected' = 0,
    budget_used' = 0,
    prev_tokens' = tokens,
    prev_consumed' = consumed,
    prev_rejected' = rejected,
    last_kind' = "reset",
    last_arg' = 0,
    last' = Reset,
  }

  action step = {
    nondet amount = AMOUNTS.oneOf()
    any {
      do_refill(amount),
      do_consume(amount),
      do_reset,
    }
  }

  // --- independent properties ------------------------------------------------

  val bounded = and {
    tokens >= 0,
    tokens <= capacity,
    capacity <= MAX,
    consumed >= 0,
    consumed <= MAX,
    rejected >= 0,
    rejected <= MAX,
  }

  // One-transition accounting, stated against the ghost pre-state.
  val accounting = and {
    (last_kind == "consume") implies
      (if (last_arg <= prev_tokens)
        and {
          tokens == prev_tokens - last_arg,
          consumed == sat_add(prev_consumed, last_arg),
          rejected == prev_rejected,
        }
      else
        and {
          tokens == prev_tokens,
          consumed == prev_consumed,
          rejected == sat_add(prev_rejected, 1),
        }),
    (last_kind == "refill") implies and {
      tokens >= prev_tokens,
      consumed == prev_consumed,
      rejected == prev_rejected,
    },
    (last_kind == "reset") implies and {
      tokens == capacity,
      consumed == 0,
      rejected == 0,
    },
    // consumed grows only when a request fit; rejected grows only when it did not.
    (consumed > prev_consumed) implies and { last_kind == "consume", last_arg <= prev_tokens },
    (rejected > prev_rejected) implies and { last_kind == "consume", last_arg > prev_tokens },
  }

  val safe = and { bounded, accounting }
}
