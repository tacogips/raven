# Fixes for impl-plans/fable-itf.md

Reproduce: `mise exec -- bash tests/adversarial/itf/run.sh`.

| Run | Result | Log |
| --- | --- | --- |
| Before | `pass=51 defect=21 broken=0`, exit 1 | `.raven/fable-itf.iqejV7/run.log` |
| After | `pass=72 defect=0 broken=0`, exit 0 | `.raven/fable-itf.yBBMRW/run.log` |

Fable's tests are unchanged. `mise run test` passes stages 1-4. Stage 5 first failed
because Apalache could not bind port 8822 ("Address already in use"), most likely
another agent's concurrent run. `mise run test:contract` run alone passed
(log `.raven/fix-itf-s5.log`).

## Findings and fixes

All six findings were genuine and are fixed.

1. **Shrinker rewrites the trace (E1, E3, E4).** `quint-odin/shrink.mjs` no longer
   uses `JSON.parse`/`JSON.stringify`. A small scanner finds the byte spans of the
   top-level members and the `states` elements. Prefixes are spliced from the
   original text, so integers, duplicate keys and `5.0` are never altered.
   Duplicate top-level keys and malformed JSON are refused. The shrinker also
   refuses when the whole trace fails with `PARSE` or `BAD_TRACE`, because that is
   not a step failure. Last, the minimal prefix must fail with the same kind and
   action as the input.
2. **Non-record states (B1a-d, D1.1, D1.2).** `parse_trace` rejects any state that
   converts to a non-record with `Type_Mismatch`. `driver.run_step` no longer does
   an unchecked `.(Record)`. It reports a `BAD_TRACE` failure instead, as defence in
   depth.
3. **Use after free of error detail (C1a-d).** `parse_trace` is now a wrapper around
   `parse_trace_inner`. On error it copies `detail` into a per-thread 512-byte
   buffer (truncated) before destroying the arena. The detail stays valid until the
   next `parse_trace` failure on the same thread.
   - My first attempt put the copy in a `defer if` inside the same procedure. The
     probe still read `0xDD`. I did not find out why. The wrapper form works.
   - An earlier variant that cloned into `context.temp_allocator` was dropped in
     favour of the static buffer.
4. **`loop` off by one (B2b, B2c, E2b).** The parser now rejects `loop >= len(states)`.
   The shrinker drops `loop` when `loop >= n` and keeps the original text otherwise.
5. **`vars` unused (B3a-c).** `parse_trace` now checks the `vars` list. A duplicate
   name gives `Duplicate_Element`. Every state must have exactly the declared
   variables: a missing one gives `Missing_Field`, an extra one `Unexpected_Field`.
   The check applies only when `vars` is present.
6. **Codegen (G2, G3).** `codegen.mjs` now:
   - rejects user type names matching `Rec_N`, `Tuple_N` or `Expected`;
   - dies on any duplicate generated declaration, for example a sum-variant type
     colliding with a user type;
   - rejects an `int_types` key that is never used (typos like `Expected.smal`).

## Conflicts and judgement calls

- **G1s/G1t versus finding 5.** These preserved tests expect a missing or extra
  variable to be reported as `kind DECODE`. With `vars` enforced in `parse_trace`
  they would have been `PARSE`. `driver.replay_file` therefore reports
  `Missing_Field` (detail other than `states`) and `Unexpected_Field` from
  `parse_trace` as `DECODE`, and keeps `PARSE` for syntax and top-level errors.
  `contract.odin` has the same `.Parse` mapping and was not changed, because it is
  outside this scope.
- **Existing test fixture.** `quint-odin/itf_test.odin` `test_decode_all_value_kinds`
  declared `vars:["a","b"]` for a state with 14 unrelated fields. That is invalid
  under finding 5, so I changed the fixture to list its real variables and updated
  the count assertion to 14. No assertion was weakened.
- Quint always emits consistent `vars`, so the stricter check cannot reject real
  Quint traces. I did not run it against real Quint output beyond the repo's
  stage 3 traces, which pass.

## Claimed format semantics checked against real tools

- Duplicate keys, floats and bare big integers: the Fable report already compared
  against Node's `JSON.parse` (last duplicate wins, `5.0` becomes `5`, large
  integers round). I confirmed through the suite that the shrinker now keeps the
  original bytes for all three.
- Real Quint traces (stage 3) still parse and replay under the `vars` check.

## Remaining gaps

- No new unit tests were added in `itf_test.odin`. Coverage comes from the adversarial
  suite, which is deterministic and part of the repo.
- `contract.odin` still labels any parse error `PARSE`.
- The error detail buffer is truncated to 512 bytes.
- The shrinker's scanner is permissive about literal and number syntax. It only
  locates spans and relies on the runner to reject malformed values.
- Fable's "Not covered" items are untouched: allocation-failure paths, quadratic
  duplicate checks, `bin/raven-quint` argument handling, struct padding in
  generated `==`, and other name collisions beyond those listed above.
