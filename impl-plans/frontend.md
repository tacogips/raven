# Stage 6: raven-ir frontend, evidence

## What exists
- `ir/` package: `types.odin`, `frontend.odin` (real `core:odin/parser`), `lower.odin`, `checks.odin`, `eval.odin` (reference evaluator), `json.odin` (canonical "raven-ir/1" JSON with source SHA-256), `ir_test.odin` (22 tests), `ir/cmd/main.odin`.
- CLI: `bin/raven-ir check|dump|obligations [--checked]`, also `bin/raven ir`. Exit 0 accepted, 1 rejected, 2 usage. Real `odin check -custom-attribute:raven_checked,raven_wrap` runs first, then the fragment check.
- Common example for both extractors: `examples/gate_controller/gate_controller.odin` (11 procs, enums, struct state, nested switches, 3 No_Overflow obligations).
- Corpus: `tests/ir_corpus/valid` (9), `invalid` (23 files, 63 exact code+position diagnostics), `golden` (10 snapshots).
- Test driver: `tests/stage6_ir.sh`, wired into `mise.toml` (`test:ir`, and `test`).

## Verification (all foreground, exit statuses)
| Command | Exit | Log |
|---|---|---|
| `mise exec -- bash tests/adversarial/frontend/run.sh` | 0 (45 pass, 0 defect, 0 broken, 0 skipped) | `.raven/fable-frontend.Fp93vd/run.log` |
| `mise exec -- bash tests/stage6_ir.sh` | 0 (`stage 6 ok`) | `.raven/frontend-stage6.log` |
| `mise run test` (all stages) | 0, ends with `stage 6 ok` | `.raven/frontend-full-test.log` |

Stage 6 covers: 22 unit tests (differential arithmetic against native Odin for all 8 integer types, conversions, gate controller vs native over random traces, leak test), 10 identical golden snapshots, 23 invalid files with 63 exact diagnostics (also checked against real Odin status), diagnostic format, and gate-controller source mutants being caught.

## Reviewer findings (impl-plans/fable-frontend.md)
F1–F9 all pass in the regression suite; none were weakened. F2–F5, F8, F9 were closed by hardening in `ir/frontend.odin`. F1 (update-call args lowered before the declared local), F6 (`E_STATE_ALIAS`) and F7 (`E_CONST_RANGE`) were closed in `ir/lower.odin`.

## Gaps and TCB
- Fragment only: fixed-width ints, Bool, enums, structs, `^State` update procs. No arrays/slices/maps/strings/floats, no loops, no recursion, no `or_*`, no `using`.
- Trusted: Odin's own parser/checker, the evaluator's i128 model, and the IR semantics being the same ones the extractors must honor. Not yet proven in Lean.
- Some diagnostic codes lack a dedicated inline test (covered through the corpus only where listed).
- Another process edited `ir/frontend.odin` concurrently; its changes were kept, mine were confined to the other files. Skills were not touched.
