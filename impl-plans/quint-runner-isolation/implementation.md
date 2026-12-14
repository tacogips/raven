# Quint runner isolation: implementation

## Production change (`cli/quint.odin`)

- `build_runner` is replaced by `run_with_runner(args, shrinking)` plus
  `build_and_consume(pkg, bin, args, shrinking)`.
- Default route (`RAVEN_RUNNER` unset, empty or literal `replay`): builds to
  `.raven/replay`, no scratch directory, no deletion. Classification is done
  on the literal package string before `basename`, so `./replay` is custom.
- Custom route: after `mkdir_p(".raven")` (same diagnostic as before),
  `os.make_directory_temp(".raven", "runner.", context.allocator)` reserves
  an exclusive directory. A failure exits 1 with
  `cannot create a runner directory under .raven: <err>` and starts no build.
  `defer os.remove_all(dir)` lives in `run_with_runner`, whose scope
  encloses both `odin build` and the consumer, so cleanup follows the last
  child's exit on every return. The binary is `<dir>/runner_<basename(pkg)>`,
  keeping the executable basename. The same `bin` string goes into
  `-out:<bin>`, the replay/test argv[0] and `RAVEN_RUNNER_BIN` for shrink.
- Callers: `replay` (rest), `test` (sorted ITF paths), implicit `shrink`
  (`shrinking = true`, Python waits synchronously for all probes). Explicit
  `--runner` shrink is untouched. Build failure returns its code with no
  consumer. No locks, no sibling sweeping.

## Tests

- `tests/cli/main.odin`: the spaced-package assertion checks the fixed
  prefix `-out:.raven/runner.`, a non-empty token without separators, the
  exact leaf `/runner_my runner`, and that `.raven/runner_my runner` does not
  exist.
- `tests/adversarial/cli/run.py`: `normalize` maps
  `.raven/runner.<token>/runner_` to `.raven/runner.X/runner_`.
- `expected.json`: Q24, Q29, Q49 use `.raven/runner.X/runner_…`; Q29's tool
  name `runner_x y` is unchanged.
- The overlap barrier test is `tests/runner_isolation.py` (coordinator-owned,
  not edited).

## Verification status

Round 1 was measured by the reviewer (see `review.md`, Odin
`dev-2026-12-nightly:709b1cf`): `mise run build:cli` 0, `mise run test:cli` 0
(10/10 unit, 190/190 CLI, barrier test passed), adversarial CLI suite 0
(`pass=220`). The token alphabet from `os.make_directory_temp` is ten decimal
digits and matches the normalizer's `[A-Za-z0-9]+`.

Round 2 changed only `tests/runner_isolation_matrix.py` (no CLI change):
default-route runs no longer require the seeded `.raven/replay` to survive
(that route rebuilds it by design); the fake runner now reports `argv[0]` and
its arguments, which are asserted verbatim; implicit `shrink` uses a fake
`python` and asserts `RAVEN_RUNNER_BIN` equals the raw `-out:` path and that
status 7 is preserved; `RAVEN_RUNNER` and `RAVEN_RUNNER_BIN` are stripped from
the inherited environment; a read-only `.raven` (0o555) case was added.

Not yet run after round 2: `mise exec -- python tests/runner_isolation_matrix.py`
(the implementer's shell refused it). The reviewer must run it. Review finding 4
(raw build/shrink token equality in the adversarial normalizer) is not
implemented; it is covered by the reviewer's probe and by the matrix's shrink
check.
