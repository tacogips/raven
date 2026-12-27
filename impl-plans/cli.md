# Native Odin CLI (`cli/`)

Replaces the four Bash scripts `scripts/raven`, `scripts/raven-ir`, `scripts/raven-lean`,
`scripts/raven-quint` with one Odin binary. In this copy the scripts stay as reference only.

## Layout

| Path | Role |
| --- | --- |
| `cli/main.odin` | dispatch (subcommands, argv[0] aliases), `verify`, `self-link`, `version` |
| `cli/ir.odin` | `raven-ir`: compiler gate, advanced flags, IR worker build with content fingerprint |
| `cli/lean.odin` | `raven-lean`: prove, audit, bindings, build, run, olean |
| `cli/quint.odin` | `raven-quint`: check, simulate, test, replay, shrink, verify, codegen, check-codegen |
| `cli/util.odin` | tool lookup, process spawning (argument arrays), paths, fingerprint |
| `cli/cli_test.odin` | `odin test cli` unit tests of the pure logic |
| `tests/cli/main.odin` | integration driver (also acts as the recording fake tool) |

## Usage

`bin/raven` is the only binary; `bin/raven-ir`, `bin/raven-lean`, `bin/raven-quint` are relative
symlinks to it (copies where symlinks fail), created by `bin/raven self-link [DIR]`. The invoked
name selects the tool, so every form works: `raven-ir check P`, `raven ir check P`,
`raven raven-ir check P`. `raven verify` = quint check, quint verify (tlc), quint test, lean run.
`raven version`, `raven help`.

Everything of the legacy command lines is kept (same arguments, environment variables, output
files, exit codes). Differences:

* Unknown subcommands and bad numeric arguments print a message to stderr (still exit 2).
* A tool missing from `PATH` exits 127 with a message; start failures exit 126; a child killed
  by a signal exits 128+signal. Child exit codes are propagated unchanged.
* `raven-ir bounds` and `--fragment=core|advanced` are accepted per `.raven/advanced-wrapper.txt`:
  `--fragment=advanced` adds `-collection:raven=$RAVEN_SPEC_ROOT` (default `tests/parity_native`)
  to the `odin check` gate (once, however often the flag is repeated); `$RAVEN_ODIN_FLAGS` words are
  appended, with `'..'`/`".."` grouping so values may contain spaces; `RAVEN_IR_NO_ODIN_CHECK=1`
  skips the gate. The worker in this copy predates `--fragment`; it reports
  `unknown option --fragment=advanced` after the gate passed, which the advanced worker will accept.
* `raven-ir build-worker [--force]` is new (see below). `RAVEN_TOOL_<NAME>` (e.g.
  `RAVEN_TOOL_QUINT`, `RAVEN_TOOL_ODIN`) overrides where a tool is found; used by tests.
* `raven-lean` sets `RAVEN_TOOL_LEAN` to `mise where github:leanprover/lean4`/bin/lean when `mise`
  exists and `RAVEN_TOOL_LEAN` is unset, keeping `PATH` intact so `odin` links with the caller's
  native toolchain. The `diff -u` on stale bindings is still printed by
  the external `diff` when present; the comparison itself is in process.
* The trace-file glob of `simulate/test` is sorted lexicographically, as the shell glob was.

No shell: no `sh -c`, no Bash launcher, no `exec`; processes are started with argument arrays
(`os.process_start`), so spaces and quotes in paths and in `RAVEN_*` values need no escaping.
The only quoting is the literal `-L"..."` inside `-extra-linker-flags:` which `odin` passes to the
system linker command (as before).

## IR worker freshness

`.raven/raven-ir` is rebuilt (`odin build ir/cmd -o:minimal -custom-attribute:raven_checked,raven_wrap`)
when the binary is missing, not executable, empty, or `.raven/raven-ir.stamp` (three lines:
`src=`, `odin=`, `bin=`) differs: `src` is FNV-1a over the build flags and the path+content of
every `ir/**/*.odin` (sorted), `odin` over the `odin version` text, `bin` the size and FNV-1a of
the worker itself. Content instead of mtimes: checkouts, copies and `touch` neither cause nor hide a
rebuild; compiler upgrades, added/removed files and a replaced or damaged worker do. If `odin` is
unavailable a worker whose `src` and `bin` match is still used (so `RAVEN_IR_NO_ODIN_CHECK=1`
needs no compiler); when a build is needed the exit status is 127. A worker built by
`tests/stage6_ir.sh` has no stamp, so the CLI rebuilds it once. The build writes `raven-ir.new.<pid>` and
publishes with `rename`, then writes the stamp the same way, so an interrupted, failed or
concurrent build never leaves a worker that looks fresh (a failed build keeps the old binary and
stamp). `raven-ir build-worker` forces nothing unless `--force`; every other command calls the same
check first. `ir/ir_test.odin` imports `examples/gate_controller`, so the worker build needs that
directory present (the clean-bootstrap test copies it).

## mise tasks (added to `mise.toml` in this copy)

| Task | What |
| --- | --- |
| `build:cli` | `odin build cli -out:cli/raven-boot` (git-ignored via `cli/.gitignore`), then `cli/raven-boot install bin`: the binary creates `bin/`, copies itself to `bin/raven` and links the aliases. No shell utility. `outputs` lists the binary and all three aliases, so a deleted alias reruns the task. |
| `build:ir` | depends on `build:cli`, runs `bin/raven ir build-worker` |
| `test:cli` | depends on `build:cli`; `odin test cli` then `odin run tests/cli`. `RAVEN_CLI_TEST_SLOW=1` adds real `raven-lean build/run/bindings` into an isolated `RAVEN_LEAN_OUT` |

`bin/` is already in `.gitignore`. Verified here from a clean state: `rm -rf bin .raven/raven-ir*`
then `mise run build:ir` builds everything; `mise run test:cli` passes (178 checks, 186 with slow).

## Tests (`tests/cli`, Odin, no shell)

* dispatch: subcommands, symlink aliases, usage text equality, exit 2 on unknown commands;
* errors: missing Lean file, ill-formed module paths, bad numbers, wrong arity, 127 for a missing
  tool, child exit codes (7, 9, 3, 6, 5, 4) propagated, usage error creates no `.raven`;
* inputs: exact argv recorded by fake tools for quint/node/odin/lean (spaces in every path),
  `verify` sequence without Apalache/TLC (the `tlc` step goes to a fake), advanced collection and
  `RAVEN_ODIN_FLAGS` words, local Lean import ordering and `LEAN_PATH`;
* freshness: no rebuild when unchanged or only mtime changed; rebuild on edit, add, remove,
  compiler version change, missing worker, missing stamp, `--force`; failed build publishes nothing;
* clean bootstrap: copy `cli/`+`ir/` to a spaced path, `odin build cli`, `self-link`, worker build,
  `raven-ir check`; static scan that no CLI source names a shell;
* real compilation: `raven-ir check/obligations/extract-*/check-*/dump` on real packages
  (also under a spaced path), invalid Odin rejected, `raven-quint check/test/simulate/check-codegen/replay`,
  `raven-lean audit` (accepts `proofs/Verified.lean`, rejects `CustomAxiom.lean`).

## Review findings resolved (`impl-plans/fable-cli.md`)

1. Signals: on POSIX the child is reaped with `waitpid` (`cli/sys_posix.odin`), giving 128+signal.
2. Tool lookup skips files without the execute bit (`is_executable_file`, `access(X_OK)`).
3. `build:cli` outputs include the aliases; `build:ir` calls `bin/raven ir build-worker`.
4. Stamp records the worker's size and hash; non-executable, empty or replaced workers are rebuilt.
5. A fresh worker needs no `odin`; a required build without `odin` exits 127.
6. `build:cli` has no `mkdir`: new `raven install [DIR]` (see above).
7. An empty command argument prints help and exits 0 in all four entry points.

Evidence (this copy, real `odin`; `quint`/`lean`/`node`/`cc` are fakes in the adversarial run; no
Apalache/TLC, no repository suite):

* `mise exec -- python3 tests/adversarial/cli/run.py`: exit 0, `pass=214 defect=0 broken=0
  documented=5 skipped=0` (was `pass=193 defect=21`), log
  `.raven/fable-cli.15w4mgi9/run.log`. Includes the clean `mise run build:cli`/`build:ir` bootstrap.
* `mise run test:cli`: unit tests 10/10, integration `186 checks passed, 0 failed`, exit 0.
* No new tests were added under `tests/cli`; the adversarial suite is the regression for the seven
  findings (it lives outside the allowed edit scope). Existing tests are unchanged.

## Migration for the coordinator

1. Merge the three tasks above; run `mise run build:cli` before tasks that call the tools.
2. Replace `scripts/raven*` references: `[env] _.path = ["./scripts"]` → `["./bin"]`, task bodies
   `scripts/raven-lean X` → `raven-lean X` (add `depends = ["build:cli"]`; `build:ir` for IR users).
   `tests/*.sh` already call bare `raven-quint`/`raven-lean`/`scripts/raven-ir`; change
   `scripts/raven-ir` to `raven-ir` and keep `bash` only for the stage scripts themselves.
   Stage 6 builds `.raven/raven-ir` itself with the same flags, which is compatible, but then the
   stamp is stale and the CLI rebuilds once; prefer `raven-ir build-worker` there.
3. Delete `scripts/` and update docs/templates (the skills mention `scripts/raven-*`).
4. The advanced worker needs no wrapper change: arguments are forwarded verbatim.

## Validation done in the isolated copy

No Apalache/TLC and no full suite were run (`verify`'s tlc step is covered only with a fake).
Real runs: `raven-lean prove`, `run`, `build`, `bindings`, `olean`, import-ordering `prove` of
`proofs/GateControllerProofs.lean`; `raven-ir` worker build, check, obligations, extract/check
quint and lean; `raven-quint check`, `test`, `simulate`, `replay`, `check-codegen`, `shrink`
dispatch; all through `bin/raven-*` symlinks.
