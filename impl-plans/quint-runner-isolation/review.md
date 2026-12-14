# Quint runner isolation: independent review

## Verdict: APPROVE (Round 2)

- **Production fix (`cli/quint.odin`), `tests/cli/main.odin`, `tests/adversarial/cli/*`, coordinator barrier test (`tests/runner_isolation.py`), and `tests/runner_isolation_matrix.py`:** **PASS**.
- All Round 1 blocking and medium findings (#1–#3) are resolved:
  1. Default-route sibling check bug in `tests/runner_isolation_matrix.py` is fixed (`survivors(default_built=True)`).
  2. Matrix assertions now verify exact raw `argv[0]` and verbatim `sys.argv[1:]`, fake `python` implicit `shrink` (`RAVEN_RUNNER_BIN == -out:` raw path + status `7` preservation), caller environment isolation (`RAVEN_RUNNER`/`RAVEN_RUNNER_BIN` stripped), and read-only `.raven` (`0o555`) reservation failure.
  3. Coordinator included `tests/runner_isolation_matrix.py` in scope and wired it into `mise.toml` under `test:cli`.
- Independent Round 2 execution of `mise run build:cli`, `mise exec -- python tests/runner_isolation_matrix.py` (clean and with leaked `RAVEN_RUNNER`/`RAVEN_RUNNER_BIN`), `mise run test:cli`, `mise exec -- python tests/runner_isolation.py`, and `mise exec -- python tests/adversarial/cli/run.py` all exited `0` on macOS with `odin version dev-2026-12-nightly:709b1cf`.
- No CLI changes were introduced in Round 2; no regressions were found. Only non-blocking informational/documentation notes remain below.

---

## Round 2 verification evidence

All commands ran in the foreground from `/Users/taco/gits/tacogips/raven` on macOS with Odin `dev-2026-12-nightly:709b1cf` and mise Python 3.13. Every log contains complete combined stdout/stderr and a trailing `EXIT=<code>` line.

| Check | Command | Exit | Result | Complete log |
| --- | --- | --- | --- | --- |
| CLI build check | `mise run build:cli` | `0` | `builds:prepare` ran; `build:cli` up-to-date | `.raven/review-logs/round2/01-build-cli.log` |
| Matrix test (standalone) | `mise exec -- python tests/runner_isolation_matrix.py` | `0` | `Runner isolation matrix checks passed` (read-only `0o555` check executed, not skipped) | `.raven/review-logs/round2/02-runner-isolation-matrix.log` |
| Matrix env-leak probe | `RAVEN_RUNNER=leaked/pkg RAVEN_RUNNER_BIN=/tmp/leaked_bin mise exec -- python tests/runner_isolation_matrix.py` | `0` | `Runner isolation matrix checks passed` (confirms unset-env isolation) | `.raven/review-logs/round2/02b-matrix-env-leak-probe.log` |
| CLI unit, integration, barrier & matrix suite | `mise run test:cli` | `0` | 10/10 Odin unit tests, 190/190 CLI integration checks, `tests/runner_isolation.py` (`Concurrent Raven runner checks passed`), `tests/runner_isolation_matrix.py` (`Runner isolation matrix checks passed`) in 52.92s | `.raven/review-logs/round2/03-test-cli.log` |
| Adversarial CLI suite | `mise exec -- python tests/adversarial/cli/run.py` | `0` | `pass=220 defect=0 broken=0 documented=0 skipped=0` (including Q24, Q29, Q49, T01–T04, B01–B10) | `.raven/review-logs/round2/04-adversarial-cli.log` (harness log: `/Volumes/Samsung SSD/builds/raven/raven-9750168873411435/fable-cli.7yerk_l2/run.log`) |
| Overlap barrier test (standalone) | `mise exec -- python tests/runner_isolation.py` | `0` | `Concurrent Raven runner checks passed` | `.raven/review-logs/round2/05-runner-isolation-barrier.log` |

Round 1 evidence (still valid; `cli/quint.odin`, `tests/cli/main.odin`, and `tests/adversarial/cli/*` are byte-identical to Round 1):

| Check | Command | Exit | Result | Complete log |
| --- | --- | --- | --- | --- |
| Forced clean CLI compile | `mise run -f build:cli` | `0` | `odin build cli` + `cli/raven-boot install bin` succeeded in 2.71s | `.raven/review-logs/01b-build-cli-force.log` |
| Independent invariant & edge-case probes | Foreground Python probe against `bin/raven` | `0` | Verified raw `-out:` == `argv[0]` == `RAVEN_RUNNER_BIN`, verbatim trace args, edge packages (`/` `..` `.` `./replay` `replay/`), explicit `--runner`, exit codes `126`/`127`/`130`/`7`, read-only `.raven` (`Permission_Denied`), staggered failing peer + identical-package survivor | `.raven/review-logs/05-review-probes.log` |

---

## Resolution of Round 1 findings

| # | Round 1 severity | Summary | Round 2 status |
| --- | --- | --- | --- |
| 1 | Blocking | `tests/runner_isolation_matrix.py` failed on default-route `.raven/replay` check | **Fixed** (`tests/runner_isolation_matrix.py:83-88, 126-132`); passes standalone and inside `mise run test:cli`. |
| 2 | Medium | Unchecked `r.stdout`/args, broken sequential `shrink`, leaked caller `RAVEN_RUNNER`, missing read-only `.raven` check, unused `stat` import | **Fixed** (`tests/runner_isolation_matrix.py:18-52, 100-118, 147-159`); all assertions active and verified passing (including leaked-env probe). |
| 3 | Medium (Scope) | `tests/runner_isolation_matrix.py` outside stated target paths and unwired | **Resolved** — coordinator explicitly added it to Round 2 scope and wired it into `mise.toml:162` under `test:cli`. |
| 4 | Low | `tests/adversarial/cli/run.py` normalizes build and shrink log lines independently | **Accepted / Non-blocking** — documented in `implementation.md:54-57`; raw build-to-shrink path equality is now enforced on every `mise run test:cli` via `tests/runner_isolation_matrix.py:112`. |
| 5 | Low / Info | Minor assertion gaps in `tests/cli/main.odin:344-358` and stale `NOT RUN` notes in docs | **Partially resolved / Non-blocking** — `implementation.md` updated cleanly; minor stale notes remain in `tests.md` (see non-blocking notes below). |

---

## Non-blocking notes (optional follow-up)

1. **`impl-plans/quint-runner-isolation/tests.md` minor stale notes:**
   - Line 12 still notes `tests/runner_isolation_matrix.py` is `"not wired into mise"`; it is now wired under `test:cli` in `mise.toml:162`.
   - Lines 26–27 state `.raven/replay` survives "every case"; strictly, it survives every custom-package case while default routes rebuild it by design.
   - Lines 43–46 still describe the `..` package case, unwritable-parent reservation failure, and `[A-Za-z0-9]+` temp-name alphabet as "untested assumptions" / "unchecked"; all three have now been empirically verified (Round 1 stdlib audit + probes, and Round 2 matrix execution).
2. **`tests/runner_isolation_matrix.py` minor assertion tightness:**
   - Lines 121 and 128 (`sequential replay` and `default routes`) do not explicitly check `r.returncode == 0` (the fake runner exits 0 and `records(work)` verifies the exact `odin build` argv, so failures would still surface on build mismatches).
   - Lines 135–145 (`ODIN_MODE="partial_fail"` and `RUNNER_EXIT="4"`) assert `scratch(work) == ["runner.keep"]` but do not re-call `survivors(default_built=True)` to re-verify `.raven/runner.keep/runner_replay` and `.raven/runner_replay` contents after failure returns (already covered by `cli/quint.odin`'s scoped `defer os.remove_all(dir)` and Round 1 probe `OK 5`).
3. **`tests/adversarial/cli/run.py:99-114` & `tests/cli/main.odin:344-358`:**
   - Carried over from Round 1 Findings #4–#5; non-blocking because `tests/runner_isolation.py` and `tests/runner_isolation_matrix.py` (both in `mise run test:cli`) continuously enforce raw build-to-consumer/shrink path equality, consumer execution, and scratch cleanup.

---

## Independent verification of invariants, parity, and ownership

### Production implementation (`cli/quint.odin`)

Unchanged from Round 1; re-verified against sources (`cli/quint.odin`, `cli/util.odin`, `cli/sys_posix.odin`, `cli/main.odin`, `quint-odin/shrink.py`):

- **Exclusive creation (PASS):** `run_with_runner` calls `os.make_directory_temp(".raven", "runner.", context.allocator)` for every non-default package (atomic `make_directory` with `.Exist` retry up to `8192` attempts, 10 decimal digits matching `[A-Za-z0-9]+`). No lock, shared cache, or serialization.
- **Containment & path handling (PASS):** Default classification (`pkg == ""` -> `"replay"`, then `pkg == "replay"` -> `".raven/replay"`) runs before `basename(pkg)`, so `./replay` and `replay/` stay isolated. Custom builds pass `pkg` verbatim to `odin build` and write only `join_path(dir, strings.concatenate({"runner_", basename(pkg)}))`. Verified across `"odin/jobs/replay"`, `"pk gs/my run/"`, `"/abs/x"`, `"../up/y"`, `"./replay"`, `"replay/"`, `"a/b/"`, `".."`, `"."`, and `"/"`.
- **Lifetime & cleanup (PASS):** `defer os.remove_all(dir)` lives inside the `else` scope of `run_with_runner` enclosing synchronous `build_and_consume(pkg, bin, args, shrinking)`. `cli/sys_posix.odin:wait_exit_code` retries `EINTR` and propagates exit/signal status; `quint-odin/shrink.py:once` invokes every runner probe synchronously with `subprocess.run`; command strings live in `main`'s growing virtual arena (`cli/main.odin:155-159`), outliving cleanup. Verified cleanup on success, partial build failure (`3`), runner failure (`4`), Python failure (`7`), start error (`126`), missing tool (`127`), and `SIGINT` (`130`) without touching siblings.
- **Route parity & error paths (PASS):**
  - Default (`RAVEN_RUNNER` unset, `""`, or `"replay"`): builds `.raven/replay`, creates no scratch directory, never deletes `.raven/replay`.
  - `replay`, `test`, `simulate`, implicit `shrink`, and explicit `--runner` preserve exact validation, argument vectors, trace retention, and `RAVEN_RUNNER_BIN` scoping.
  - Unusable `.raven` (regular file) exits `1` with `raven: cannot create .raven`; read-only `.raven` (`0o555`) exits `1` with `raven: cannot create a runner directory under .raven: Permission_Denied`; neither invokes `odin` or falls back to a shared path.

### File ownership & diff hygiene

- Modified tracked files:
  - `cli/quint.odin` — in scope, clean and minimal.
  - `tests/cli/main.odin` — in scope, narrow update to spaced `RAVEN_RUNNER` assertion.
  - `tests/adversarial/cli/run.py` & `tests/adversarial/cli/expected.json` — in scope; only Q24, Q29, Q49 updated in `expected.json`; Q29 failing tool name `runner_x y` and all default paths preserved.
  - `mise.toml` — coordinator-owned additions of `"python tests/runner_isolation.py"` and `"python tests/runner_isolation_matrix.py"` under `test:cli`.
- Untracked files:
  - `impl-plans/quint-runner-isolation/{design,implementation,tests,review}.md` — all markdown docs kept inside `impl-plans/quint-runner-isolation/`.
  - `tests/runner_isolation.py` — coordinator-owned overlap barrier test, passing.
  - `tests/runner_isolation_matrix.py` — coordinator-approved Round 2 scope addition, standard-library Python only, wired into `test:cli`, passing.
- No generated models, translator files, Lean proofs, Quint specs, `cli/util.odin`, `cli/sys_posix.odin`, or `quint-odin/shrink.py` were modified. No shell scripts, git writes, or external dependencies were introduced.
