# Adversarial review: native Odin CLI (`cli/`)

Reviewer: Fable 5.2 (independent). Scope: `cli/*.odin` and the three `mise.toml` tasks added for
it, against `scripts/raven`, `scripts/raven-ir` (plus `.raven/advanced-wrapper.txt`),
`scripts/raven-lean`, `scripts/raven-quint` and the goal of a shell-free Odin CLI. No production
file was changed. No Apalache, TLC or repository suite was run; `quint`, `lean`, `node` and `cc`
are recording fakes everywhere, only `odin` is real (to build the binary and in the bootstrap).

## Reproduction

```
mise exec -- python3 tests/adversarial/cli/run.py
```

Last run: exit status **1**, `pass=193 defect=21 broken=0 documented=5 skipped=0`, complete log
`.raven/fable-cli.3zj2gdeg/run.log` (each run creates a new `.raven/fable-cli.XXXXXXXX/run.log`
and prints its path). Exit 1 is the intended result while the defects below remain; 0 once they
are fixed; 2 if a positive control fails (never counted as a defect).

The driver is `run.py`, not the requested `run.sh`: `AGENTS.md` requires new tests to be `.py`
with subprocess argument arrays and no shell. Files: `tests/adversarial/cli/run.py` (driver),
`fake_tool.py` (recording stand-in for odin/quint/node/lean/cc/mise).

Method:

- **Differential (166 cases).** Each case runs the legacy script under `/bin/bash` and the native
  binary (built from `cli/` into the scratch directory, never `bin/`) in two identical scratch
  trees whose root contains a space, with the same fakes first on `PATH`. Compared: exit status,
  the exact argv and `LEAN_PATH`/`RAVEN_RUNNER_BIN` every tool received, the files left behind,
  and stdout on success. Skipped automatically once `scripts/` is deleted.
- **Fixed expectations** for worker freshness, wrong root, help, self-link and a build race.
- **Clean bootstrap** of a copied tree through the real `mise run build:cli` / `build:ir`.

Controls (19, all pass): the fakes record exact argv on both sides, exit rules reach both sides,
the comparator reports a different argv, the legacy `raven-lean build` reaches `cc` and
`odin build`, the legacy behaviour each defect is measured against (F11, F12), and the patterns
of the static checks match seeded shell calls.

## Findings

Ids are check ids in the log.

### 1. A child killed by a signal exits with the bare signal number (R22, Q10, I20, L33, L54, Q53) — medium

`cli.md` promises 128+signal and `exit_code_of` is written for it, but the measured status is
the signal number: SIGTERM in `quint verify` gives 15 (legacy 143), SIGKILL 9 (legacy 137).
SIGINT gives **2**, the usage-error status: Ctrl-C during `raven-lean prove` or the replay
runner is indistinguishable from a bad command line, and an OOM-killed TLC (9) from an ordinary
tool failure. The `state.exited` branch is evidently taken for signalled children on this
toolchain; no existing test kills a child.

### 2. Tool lookup takes the first file on `PATH`, executable or not (Q51, Q52, L53) — medium

`find_tool` tests `os.is_file`. A non-executable file named `quint`, `node` or `lean` earlier on
`PATH` (a README, a data file, a script without `+x`) is chosen and the command fails with 126;
a shell skips it and runs the real tool. The diagnostic is also wrong:
`cannot start ".../shadow/quint": Not_Exist` for a file that exists. Directories are skipped
correctly (I35 passes with a directory named `odin`).

### 3. `build:cli` never restores a missing alias (B07, B08) — medium

`outputs = ["bin/raven"]` lets mise skip the whole task while `bin/raven` is newer than
`cli/*.odin`, so `bin/raven self-link` does not rerun. After `bin/raven-ir` is deleted,
`mise run build:cli` prints `sources up-to-date, skipping` and `mise run build:ir` fails with
`sh: bin/raven-ir: No such file or directory`. Only a manual `bin/raven self-link` recovers
(control B09). Listing the aliases in `outputs`, or running `bin/raven ir build-worker` in
`build:ir`, removes the dependency on the links.

### 4. The worker stamp vouches for the sources, not the binary (F04, F05, F06) — medium/low

- F04 (regression): a worker without the execute bit is not rebuilt; every `raven-ir` command
  exits 126 until `build-worker --force`. The legacy guard `! -x .raven/raven-ir` rebuilds (F12).
- F05: a worker replaced while the stamp still matches is run as fresh with exit 0. Reachable
  through the documented coexistence with `tests/stage6_ir.sh`, which builds `.raven/raven-ir`
  directly: build natively, edit `ir/`, run stage 6, revert the edit; the stamp matches again
  and the worker built from the edited sources is used silently.
- F06: a zero-byte worker behind a matching stamp fails with `ENOEXEC` forever. The legacy
  script does not rebuild here either; listed because the same fix covers it (record the
  binary's size and hash in the stamp, check `X_OK`).

### 5. `odin` is required even when nothing has to be compiled (F09, F10) — low

Every `raven-ir` command runs `odin version` for the fingerprint. With a fresh worker and
`RAVEN_IR_NO_ODIN_CHECK=1` the legacy script needs no compiler (F11); the native CLI exits 1 with
`cannot fingerprint ir/`. With the gate enabled a missing `odin` also exits 1, not the 127 that
`cli.md` documents for a missing tool.

### 6. `build:cli` still runs a shell utility (T03) — low, goal

`"mkdir -p bin"` is executed by mise's `sh`. Confirmed that it is not removable as is:
`odin build cli -out:<missing dir>/raven` exits 1. The goal is commands in Odin and no shell;
options are a bootstrap that builds to the existing `.raven/` and lets the binary install itself
into `bin/` (`self-link` already creates directories, S01), or a tracked placeholder.

### 7. An empty command argument is a usage error (R04, Q04, I04, L04) — low

`raven ""`, `raven-ir ""`, `raven-lean ""`, `raven-quint ""` exit 2; the scripts print help and
exit 0 (`${1:-help}`). Empty later arguments are handled as before (Q08, Q35, L15, L31).

## Documented differences (not counted)

I31 quoted words in `RAVEN_ODIN_FLAGS`; I32 one `-collection` for repeated `--fragment=advanced`;
I24 a failed worker build publishes nothing; L12 no doubled slash for a trailing slash in
`RAVEN_LEAN_SRC`; I34 `raven-ir check` without operands, where the legacy wrapper itself fails
under bash 3.2 (`args[@]: unbound variable`) and the native CLI forwards to the worker.

## Checked and found sound

- Argument arrays: every argv matches the legacy script byte for byte with spaces in the root,
  specs, packages, manifests, traces, invariants, seeds, `RAVEN_RUNNER`, `RAVEN_SPEC_ROOT`,
  `RAVEN_LEAN_SRC/OLEAN/OUT/BIN` and the Lean prefix; `-x`, `--` and empty strings are forwarded
  unchanged.
- Malformed arguments: wrong arity for `shrink`/`replay`/`codegen`, counts `0`, `01`, ` 3`,
  `-3`, `3\n`, non-numeric steps, option values at the end of `check-quint`/`check-lean`,
  dangling `-o`, `--seed --count`, non-`.lean` and ill-formed module paths, `proofs//X.lean`,
  `../` paths, a directory as Lean file.
- Tool errors: exit codes from every stage of `verify`, `test`, `shrink`, `replay`, `codegen`,
  the compiler gate, the worker, each of the eight `raven-lean build` steps and the built app
  are propagated and stop the sequence at the same call as the scripts.
- `raven verify` end to end against fakes: 14 calls in the legacy order (the `tlc` step never
  reaches a model checker).
- Lean imports: order, de-duplication, cycles, self-import, CRLF, tabs, indented and `importX`
  lines, `import .a.B`, `import a..B`; stale and missing bindings; zero, two, indented and
  extended-signature initializers.
- Trace sets: too few and too many traces fail; 12 traces reach the runner in the same order.
- Worker: rebuild on edit; eight concurrent first builds all succeed, leave no temporary file
  and do not rebuild afterwards (F13, F14).
- Wrong root: `raven-ir` outside the repository or in a subdirectory fails with a root
  diagnostic and creates nothing; `raven-lean` exits 2 before creating anything; help works
  anywhere without side effects and equals `--help` and the no-argument form (W01–W07).
- self-link: creates nested spaced directories, replaces stale files and dangling links, fails
  with a diagnostic below a regular file, default links are relative and survive moving `bin/`
  (S01–S06).
- Clean bootstrap with the real compiler: `build:cli`, `build:ir`, real worker checks a package,
  rejects a missing source and invalid Odin under a spaced path, deleted worker is restored,
  edited `cli/` source is rebuilt (B01–B06, B10). `cli/*.odin` names no shell (T01).

## Not covered

- Real `quint`, `lean`, `node`, `cc` behaviour and the `tlc` step (fakes only here; the
  implementer's `tests/cli` runs the real ones).
- The symlink-unavailable copy fallback of `self-link`, Windows paths, Linux (`-Wl,-Bsymbolic`).
- stdin pass-through to children and stdout/stderr interleaving.
- The migration itself: `mise.toml` still puts `./scripts` on `PATH` and the existing tasks
  still call the Bash scripts.
