---
name: raven-quint
description: Specify transitions in Quint and reproduce ITF divergences in Odin.
---

Write the invariant independently of the implementation. Record the operation and
all inputs in the post-state, using op = "init" initially. Check with
`mise exec -- raven-quint check` and `mise run model`. Add typed dispatch callbacks
in replay and compare every observable after initialization and each action.
Never populate actual outputs from expected fields. Run `mise run replay` and
retain the failing ITF path and seed. Use `raven-quint shrink INPUT NEW_FILE` for
deterministic step failures. Replay the shortened file before and after fixing
the implementation and keep it as a regression case.

A successful `raven-quint test` reclaims its own traces after replay. For
a downstream check that reads them, scope `RAVEN_QUINT_KEEP_ALL=1` to that
invocation. Use its printed directory and seed. Failed tests and
`raven-quint simulate` keep their evidence. A parallel test may be writing
to a neighboring directory.

For typed models, start from examples/kv_lease/raven.model.json. Map every input
and observable to its Quint declaration. Run `mise exec -- raven-quint codegen
examples/kv_lease/raven.model.json` after editing the schema. Review the generated
types and adapters, then use `check-codegen` with the same manifest to detect drift.
Use the Driver callbacks to apply only decoded inputs and compare actual fields
with the expected state. Copy borrowed strings and collections before retaining
them across steps. Run `mise run test:itf` and `mise run test:quint`. For a typed
failure, pass the compiled failing runner to `shrink INPUT NEW_FILE --runner BIN`
and verify the reduced trace also passes under the corrected runner.

For Odin-first projects run `mise run build:cli` and `raven-ir check PACKAGE`.
Generate the executable model with `raven-ir extract-quint PACKAGE -o MODEL.qnt`.
Check it with `raven-quint check MODEL.qnt` and gate subsequent changes with
`raven-ir check-quint PACKAGE MODEL.qnt`. Keep the action driver, input domain
and independent safety properties in a separate Quint module. Run the model
checker with `raven quint verify MODEL --invariant NAME` and report the
backend, bounds and initial states. Use `raven veil install` to prepare Veil.
Use `raven quint refute MODEL NAME [NAME ...]` for witnesses and mutants.
Several names share a short search, and each undecided name gets its full
single search. A simulator miss continues to Veil. Raven pins Quint 0.35.1
and Rust evaluator v0.8.0. Run `raven veil install` for the new installation.
Exit 3 means no verdict. The automatic checker refuses unknown operators and
forms, including module instances and built-ins
passed by name. The selected `init` must assign every state variable without
reading state, and the selected `step` must assign every state variable.
When Raven cannot establish definedness across a named action, move its guard
into the enclosing `all`. Name an explicit backend for options outside the
automatic path. Re-extract a source
mutant to confirm that the property detects the defect.

## Write bounded simulations

Choose the operation first. Choose values inside the action that uses them,
after its guards. A model that can end needs an idle operation, and the replay
driver must accept it. Take the step bound from the longest useful run.
A table of input values without lasting state belongs in an ordinary Odin test.
Use models for recovery, concurrency, permissions, cancellation, and protocols
where the order of operations matters.

For a model with two useful transitions, set `"steps": 3` to exercise terminal
idle once. Replay `"advance"` with the recorded value and check that `"idle"`
preserves the count and value.

```quint
module bounded_model {
  var count: int
  var value: int
  var op: str

  action init = all { count' = 0, value' = 0, op' = "init" }
  action advance = all {
    count < 2,
    {
      nondet picked = oneOf(1.to(12))
      all { count' = count + 1, value' = picked, op' = "advance" }
    },
  }
  action idle = all { count' = count, value' = value, op' = "idle" }
  action step = if (count == 2) idle else advance
  val safe = count >= 0 and count <= 2 and value >= 0 and value <= 12
}
```

See [the checked template](../../../docs/templates/bounded_model.qnt) for its
terminal-state test. Raven checks large products of choices before simulation
and reports slow measured runs by model. The default is 1,000 retried
combinations. A guard below a larger product of unrelated choices can fail verification
even if another action keeps the model running. Move the guard before the choices it does
not read. Keep
`QUINT_RETRY_NONDET_SMALLER_THAN` at its usual setting. With 0 a run ends at its
first bad choice and explores less.
