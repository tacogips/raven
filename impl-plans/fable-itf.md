# Adversarial review: ITF parser, typed decoders, drivers, codegen, shrinker

Reviewer: Fable 5.2 (independent). Scope: `quint-odin/{json_strict,itf,driver,replay}.odin`,
`quint-odin/{codegen,shrink}.mjs`. No production file was changed.

## Reproduction

```
mise exec -- bash tests/adversarial/itf/run.sh
```

Measured on the last run: exit status **1**, `pass=51 defect=21 broken=0`, complete log
`.raven/fable-itf.PHZrJK/run.log` (each run creates a new `.raven/fable-itf.XXXXXX/run.log` and
prints its path). The run before it (`.raven/fable-itf.48PXSY/run.log`) had the same counts and
the same 21 defect ids. Exit 1 is the intended result
while the defects below remain; the suite exits 0 once they are fixed and 2 if a positive control
fails (never counted as a defect).

Files: `tests/adversarial/itf/run.sh` (driver), `diff.mjs` (oracles), `probe/` (Odin probe with a
poisoning allocator), `runner/` (Driver-based runner with a seeded bug), `fixtures/` (two Quint
schemas and a generic runner for generated decoders).

No finding is a false pass of a wrong implementation on a well-formed Quint trace. The findings
are a fabricated counterexample from the shrinker, a crash, a use after free, and accepted
malformed traces.

## Findings

Check ids refer to lines in the log.

### 1. Shrinker rewrites the trace and reports a failure the input does not have (E1, E3, E4) — high

`shrink.mjs` builds every prefix with `JSON.parse` / `JSON.stringify` and never replays the
original bytes.

- E1: integers above 2^53 are rounded. Input fails at `step 3 action bad kind STATE_MISMATCH`.
  The shrinker prints `First failing step 2 / action add` and writes
  `{"op":"set","n":9007199254740992,...}` where the input has `9007199254740993`. The "minimal"
  trace fails on a correct implementation too. `json_strict.odin` accepts such bare integers by
  design, so the two components disagree.
- E3: a duplicate key (`"v":5,"v":6`) is silently resolved to the last value. Input fails with
  `step 0 action - kind PARSE`; the shrinker reports `step 1 action set kind STATE_MISMATCH`.
- E4: `5.0` becomes `5`; a PARSE failure becomes `step 2 action bad kind STATE_MISMATCH`.

Expected: the written prefix fails with the same step, action and kind as the input, or the
shrinker refuses. Both outcomes pass the test.
Trust assumption broken: "the shrunk trace is a prefix of the trace that failed". Real Quint
output always uses `#bigint`, so E1 needs a hand-written or third-party trace.

### 2. Non-record states are accepted, then crash the driver (B1a–d, D1.1, D1.2) — medium

`parse_trace` strips `#meta` and converts the rest of each state with `itf_from_json`, so a state
`{"#set":[]}`, `{"#bigint":"1"}`, `{"#tup":[]}` or `{"#map":[]}` parses to a non-record value.
`Trace.states` is documented as "each a Record". `driver.odin:189` then does
`tr.states[i].(Record)` unchecked.

Observed: `parse_trace` returns success; a Driver runner exits 133 with
`driver.odin(189:12) type assertion: Invalid type assertion from Value to Record` and no step
diagnostic. Expected: `Type_Mismatch`/`Bad_Trace` at parse time, or exit 1 with a typed failure.
The existing test `test_reject_null_and_nonrecord_states` only covers `1` and `[]`.

### 3. Error detail is read after its arena is freed (C1a–d) — medium

`Decode_Fault.detail` borrows the offending key or text from the trace arena for `Duplicate_Key`
(object key), `Bad_Sentinel`, `Bad_Big_Int` and `Bad_Trace` (unknown top-level key).
`parse_trace` destroys that arena on error (`defer if err != nil { destroy_trace(t) }`) before
returning. `replay_file` → `error_string`, `tests/itf/check_showcase.odin` and any other caller
then read freed memory.

Observed under an allocator that fills freed blocks with `0xDD`: detail is `dddd…` instead of
`dupkey_abcdefgh`, `#weird_sentinel`, `000123456789`, `surprise_key_xyz`. Static details
(controls C0a, C0b) read correctly. The tracking allocator in the existing tests cannot see this,
because it is a read. Stage 3 only greps `kind PARSE`, never the detail.

### 4. `loop` off by one, in the parser and the shrinker (B2b, B2c, E2b) — low

`itf.odin:359` rejects `n > len(states)`; `loop == len(states)` and `loop: 0` with no states are
accepted. `shrink.mjs` `prefix()` drops `loop` only when `loop > n`, so a 6-state trace with
`loop: 4` shrinks to 4 states with `loop: 4`. The two bugs hide each other: fixing only the
parser makes the shrinker fail on valid lasso traces (covered by E2, which must keep shrinking).

### 5. `vars` is parsed and never used (B3a–c) — low

A state that omits a declared variable, carries an undeclared one, or a `vars` list with
duplicates is accepted. Generated decoders call `require_exact_fields` against the model, so
generated drivers still fail closed; hand-written decoders in the documented `require_field`
style silently ignore the extra data. This is the one finding that is a judgement call:
ADR-015 makes `vars` the trace schema, the roadmap does not mention it.

### 6. Codegen accepts two inputs it should refuse (G2, G3) — low

- G2: a user type named `Rec_0` (or `Tuple_N`) collides with the name synthesized for an
  anonymous record; `decls`/`decoders` are `Map`s and the second definition overwrites the first.
  Exit 0, the Odin compiles, and the decoder rejects every valid trace (`Missing_Field: a/p`).
  Fails closed, but with a misleading runtime error instead of a codegen error.
- G3: an `int_types` key that matches no path (`"Expected.smal"`) is ignored; the field stays
  `i64` and the intended `u8` range check is never generated.

## Checked and found sound

- A1: `json_parse` agrees with an independent strict reference parser on 3116 documents (110
  hand-written with exact error kinds, 3006 seeded byte mutations of six seed documents; the
  reference accepts 331). The reference is cross-checked against Node `JSON.parse` on every case.
  `big_to_int`/`big_int_valid` agree with BigInt arithmetic on 1320 type/value pairs, including
  every boundary ±2 for `i8..i128`, `u8..u64`, `int`, `uint` and non-canonical text.
- G0, G1a–v: generated decoders for a schema the examples do not cover (tuples, lists, nested
  maps, int-keyed maps, sets of tuples and records, nested sums, `u8`/`i8` overrides) compile,
  decode a valid trace to exact values with 0 leaks, and reject 22 ill-typed variants with the
  expected cause.
- F1–F3: the default Stage 1 runner (`replay/`, `core:encoding/json`) rejects duplicate keys,
  trailing data, floats, leading zeros, trailing commas and comments on Odin dev-2026-12. The
  roadmap's statement that this parser silently overwrites duplicate keys does not hold for this
  toolchain version. It does read `-0` as 0, which is valid JSON and not counted.
- `check_set` is sound when `actual` contains duplicates, because `expected` is duplicate-free
  and lengths are compared (by reading, not by a new test).

## Not covered

- Allocation-failure paths beyond the existing unit test; quadratic duplicate checks on large input.
- `bin/raven-quint` argument handling and the Stage 3 shell script itself.
- Struct padding in `==` for generated types with mixed-width integers (possible spurious
  mismatches, cannot cause a false pass).
- Other colliding names in codegen (`Expected`, `Action`, `Type_Variant` vs a type of that name):
  reasoned to end in compile errors or equivalent types, not run.
