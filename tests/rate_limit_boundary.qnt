// Spend one token, refill it, then spend the full bucket. The second
// successful consume must saturate instead of wrapping. The last one fails.
module rate_limit_boundary {
  import rate_limiter.* from "../specs/rate_limiter"

  action start = init_at(MAX)
  action advance =
    if (budget_used == 0) do_consume(1)
    else if (budget_used == 1) do_refill(1)
    else if (budget_used == 2) do_consume(MAX)
    else do_consume(1)
}
