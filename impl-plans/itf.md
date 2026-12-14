# Stages 2 and 3 evidence (ITF decoding, typed drivers)

All commands run from the repo root through mise (Odin dev-2026-12, Quint 0.35.0, Node 24.22.1).

## Stage 2: fail-closed ITF decoder

Files: `quint-odin/json_strict.odin`, `quint-odin/itf.odin`, `quint-odin/itf_test.odin`,
`specs/itf_showcase.qnt`, `tests/itf/*.json`, `tests/itf/check_showcase.odin`, `tests/stage2_itf.sh`.

- `json_strict.odin`: RFC 8259 parser over raw bytes. Rejects duplicate keys (including keys that
  differ only by escape spelling), non-integer numbers, leading zeros, `-0`, bad escapes, lone
  surrogates, invalid UTF-8, control characters, trailing data, depth over 256. Integers stay as text.
  An allocation guard turns any allocator failure into `Out_Of_Memory`.
- `itf.odin`: `Value` = bool, string, `Big_Int`, List, Tuple, Set, Map, Record. `Big_Int` is canonical
  decimal text with checked `to_i8..to_i64`, `to_u8..to_u64`, `to_int`, `to_uint` (via i128; anything
  larger fails closed). Sentinels `#bigint #tup #set #map` are validated (no siblings, exact shapes);
  unknown `#` keys and `#unserializable` are rejected. Duplicate set elements and map keys are found
  with order-insensitive structural `value_equal`. `decode_variant`, `require_field`,
  `require_exact_fields`, typed `expect_*`. Quint's per-state `#meta` is split into `Trace.state_meta`.
- Lifetime: a `Trace` owns a `mem.Dynamic_Arena` over the caller's allocator; `destroy_trace` frees
  everything; error returns free the arena themselves. Stage 1 `replay.odin` is untouched.

Results (`mise exec -- bash tests/stage2_itf.sh`, exit 0):
- `odin test quint-odin`: 19 ITF tests passed at the time of the Stage 2 run (25 with the Stage 3
  driver tests, all passing), each under a tracking allocator asserting 0 leaked allocations and 0
  bad frees on valid and rejected input, including a forced out-of-memory case and 200 parse/destroy cycles.
- Real `quint run specs/itf_showcase.qnt` (8 traces, 48 states, seed 11): all decoded by
  `tests/itf/check_showcase.odin` with exact checks of nested `Set[(int,str)]`, `str -> List[record]`
  maps, sum variants (unit and payload), negative ints, empty collections, `10^30 + i` exact text and
  Overflow errors when converting it to i64/u64. Output: `ITF showcase: 8 traces, 48 states decoded; leaks=0 bad_frees=0`.
- Seven malformed fixtures in `tests/itf/bad_*.json` each fail with the expected error kind
  (Duplicate_Key, Bad_Big_Int, Duplicate_Element, Duplicate_Key, Bad_Sentinel, Bad_Number,
  Trailing_Data); a tampered real trace fails the value checks.

## Stage 3: schema codegen, typed drivers, mutants, shrinking

Files: `quint-odin/{driver.odin,driver_test.odin,codegen.mjs,shrink.mjs}`, `bin/raven-quint`,
`specs/kv_lease.qnt`, `examples/{counter_declarative,kv_lease}/` (manifest, generated types/adapters,
implementation, `main.odin`), `tests/stage3_quint_connect.sh`, `tests/tamper_kv.mjs`,
`tests/codegen_negative/`, `tests/regression/*.itf.json`.

- `raven-quint codegen|check-codegen MANIFEST...` runs `quint typecheck --out` and generates typed
  `Expected`/`Action` plus decoders (structs, unions for sum types, `[]q.Entry(K,V)` for maps, slices for
  sets/lists, tuples). Header carries a SHA-256 of spec and manifest; `check-codegen` regenerates and diffs.
  Unsupported constructs fail closed (Odin keyword field names, open rows, polymorphic variables,
  operator types, anonymous sums, non-sum `action.var`, undeclared action vars).
- `q.Driver($State,$Expected,$Action)` with generated decoders, user `apply_init/apply_step/compare`;
  `compare` only appends diffs and never writes actual state from expected fields. Diagnostics:
  `PATH step N action NAME kind DECODE|ACTION_REJECTED|STATE_MISMATCH`, trace source/state index,
  decoded action, per-field expected/actual, replay command. `run_cli` runs under a tracking allocator
  and exits 3 on leaks.
- `shrink.mjs` takes `--runner BIN` (or `RAVEN_RUNNER_BIN`, default `.raven/replay`), probes every prefix
  twice for determinism, keeps `#meta`/`vars`, fails closed when the trace passes, the runner crashes
  or prints no step diagnostic, or the minimum does not fail at its last state. The Stage 1 usage
  `raven-quint shrink TRACE NEW_FILE` is unchanged.
- Stage 1 counter change: `counter/counter.odin` gained `CAP :: #config(RAVEN_COUNTER_CAP, 10)`;
  default behaviour is identical and the mutant builds with `-define:RAVEN_COUNTER_CAP=11`.

Measured (`mise exec -- bash tests/stage3_quint_connect.sh`, exit 0; also run inside `mise run test`):
- TLC: `specs/counter.qnt` safe: 421 states generated, 42 distinct, depth 4. `specs/kv_lease.qnt` safe:
  575101 generated, 4938 distinct, depth 7.
- Clean replay of real Quint traces: counter 30 traces (20 steps, seed 7), kv_lease 60 traces
  (14 steps, seed 7), both `leaks=0 bad_frees=0`.
- Mutant counter cap 11: caught as `step 4 action add kind STATE_MISMATCH`, `field value: expected 10
  actual 11`; shrunk 21 -> 5 states; shrunk trace fails identically and passes on the clean build.
- Mutant kv keep-expired (`RAVEN_KV_KEEP_EXPIRED=true`): caught at `step 7 action Tick`, diffs on `store`
  and `active`; shrunk 15 -> 8 states from the sampled trace (checked-in minimal regression trace has 3).
  Regression traces `tests/regression/{counter_cap_mutant,kv_keep_expired_mutant}.itf.json` fail on the
  mutant and pass on the clean build every run.
- Tampered traces yield ACTION_REJECTED, DECODE, `field clock: expected 5 actual ...`, `missing states`
  and `kind PARSE`; `check-codegen` rejects an edited generated file and three bad manifests.
- Full `mise run test` (Stage 1 verify, negative.sh, stage2, stage3) completed successfully.

## Gaps and limits

- Offline replay of sequential traces only; no concurrency, no temporal monitors.
- Codegen: no polymorphic types, operators or anonymous sums; ints map to `i64` unless `int_types`
  overrides; generated decoders and the driver are unverified translators checked by mutation tests.
- `value_equal`, set/map duplicate checks and object key checks are O(n^2); fine for model-sized traces.
- Odin string values in a Trace are copied, but decoded `Expected`/`Action` borrow from the per-step arena
  and must not outlive the step.
- `.claude/skills/raven-quint/SKILL.md` could not be edited in this session (write denied), so the
  skills were left byte-identical and unchanged; README documents the new workflow. The new
  codegen/driver guidance for the skill still needs to be added to both skill copies together.
- The `RAVEN_RUNNER` variable keeps its Stage 1 meaning (runner package); the shrinker binary is
  chosen with `--runner` or `RAVEN_RUNNER_BIN`, a deliberate deviation from the roadmap wording.
- Mise tasks `test:itf` and `test:quint` were added and both run in `mise run test`; `bin/raven verify`
  is unchanged.
