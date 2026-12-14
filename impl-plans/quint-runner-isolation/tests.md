# Quint runner isolation: tests

## Status

Measured by the reviewer in round 1 (see `review.md`): `test:cli` and the
adversarial suite passed. The matrix script was rewritten in round 2 and has
not been run since; run `mise exec -- python tests/runner_isolation_matrix.py`
to confirm. No pass is claimed for it.

## Tests added

- `tests/runner_isolation_matrix.py` (new, standard library only, not wired
  into mise; the coordinator integrates). It uses a fake `odin` that records
  argv and whether the output directory existed at compiler entry. It checks:
  - **Boundary:** `odin/jobs/replay`, `pk gs/my run/`, absolute,
    parent-relative, `./replay`, trailing slash and `..` packages. Each gets
    exact build argv, one direct scratch child of `.raven`, unchanged
    `runner_<basename>` leaf, trace arguments with empty, spaced and
    option-like values, and cleanup afterwards.
  - **Differential:** unset, empty and `replay` keep
    `build replay -out:.raven/replay` and make no scratch directory.
  - **Allocation:** the directory exists before the compiler starts; an
    unusable `.raven` gives `cannot create .raven` and starts no build.
  - **Failure:** a compiler leaving partial output and exiting 3 gives 3,
    no consumer and no scratch. A runner exiting 4 gives 4 and no scratch.
  - **Siblings:** a preseeded `.raven/runner.keep/`, `.raven/replay` and
    `.raven/runner_replay` survive every case.
- `tests/cli/main.odin` and `tests/adversarial/cli` golden updates (see
  `implementation.md`).

## Commands to run, in order

1. `mise run build:cli`
2. `mise run test:cli`
3. `python tests/adversarial/cli/run.py`
4. `python tests/runner_isolation.py`
5. `python tests/runner_isolation_matrix.py`

## Limitations and open risks

- The matrix does not cover `test` (needs a quint simulation) and does not run
  concurrently; `tests/runner_isolation.py` owns overlap.
- The `..` package case and the reservation-failure-on-unwritable-parent case
  are untested assumptions about `basename` and `make_directory_temp`. Treat
  a failure there as a finding, not necessarily a test bug.
- The normalizer regex `[A-Za-z0-9]+` assumes the temp-name alphabet; unchecked.
- Forced termination of the CLI bypasses `defer` and leaves a directory. No
  later invocation reclaims it, by design.
