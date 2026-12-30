# Pin Lean and Lake without changing the native linker

Design for `raven-lean-drivers` at `9631b24b8aa3c69105b44d4e47dd87b5b5578c8e`.

## Failure reproduction

The slice reports that the suite gets through advanced Quint and fails in
`mise run test:advanced-lean`. That task starts `python -I -u tests/advanced_lean/run.py`
after building the CLI. In `build_env()`, the driver merges `mise env --json`
and then prefixes the entire `mise where github:leanprover/lean4` distribution's
`bin`. This undoes the `filter_bins = ["lean", "lake"]` setting in `mise.toml`.
The first build of `ir/cmd` inherits that PATH before the Lean version check.
A failed build reports `FAIL: raven-ir does not build` with the compiler stderr.

To reproduce the lookup error without a build, run the first regression case
below against the base driver. Capture the environment at that first build.
Compare it with the merged environment just before pinning. Both resolve
Lean, but the base selects the distribution's `clang` and exposes `ld64.lld`.
Checking only `ld` or running `odin check` misses this failure. The earlier
[Stage 8 investigation](lean-path.md) records the SDK error for that driver.
The advanced failure is reported by the slice. No new gate run or SDK
diagnostic is claimed here. No slice-specific review findings were present.

## Invariant and ownership

Apply the [Stage 8 rule](lean-path.md) to each driver's effective child
environment. At the same working directory every executable except `lean`
and `lake` must retain exactly its previous lookup, including absence. For
each available executable regular file of those two names in the selected
pin, lookup must return the same file as the pin, even over an older shim.
Keep the lookup of an unavailable name. Never prepend or append the whole
distribution, hardcode a compiler, or remove an existing caller override.

Factor only the path selection and alias lifetime from
`tests/_port_extract_common.py` into a standard-library-only
`tests/_lean_path.py`. Keep `ensure_lean_on_path()` as the existing
zero-argument discovery wrapper, passing its current `ROOT` explicitly.
Each driver owns discovery and the environment it updates. The shared
function takes that mapping, the stripped distribution root and the
checkout root. It changes only the mapping's PATH. Resolve against that
mapping, including when its PATH differs from the process PATH. Treat an
unset PATH like the platform default and an empty PATH as empty.

Reuse the file-identity fast path. Leave PATH byte-identical if all
available names already match or none are available. Otherwise create a
unique temporary directory under ignored checkout `bin/`, link only the
available names to absolute targets and prepend its absolute path once
using `os.pathsep`. Preserve the original entries and order. Publish after
all links succeed. On failure remove partial aliases, leave PATH unchanged
and propagate the setup error outside discovery exception handlers.
Retain the temporary directory owner in the loaded module through the last
child, including worker threads. Clean up at process exit. Never share a
writable alias directory across runs.

Load the helper by absolute path derived from `__file__` as for
`tests/scratch.py`. Retain the module, restore the bytecode flag in
`finally` and require no working-directory import, `PYTHONPATH` or global
search-path change. In self-verification load it inside `main()` only.
`shadow_gate.py` imports the copied `tests/self/run.py` without the parent
helper and obtains PATH from the adversarial parent. For isolated self
execution resolve the late sibling `semantics` import from that same
`tests/self` directory, keeping the existing call and arguments.

## Driver boundaries and compatibility

Paths below are relative to `tests/`. Keep the existing mise argument
arrays, working directories, error handling and timeouts.

| Driver | Environment and discovery contract |
| --- | --- |
| `advanced_lean/run.py`, `parity_corpus/run_parity.py`, `adversarial/backends/run.py` | Pin the local copy after the checked JSON merge. Keep both checked calls at `ROOT`, remove `LEAN_PATH` and leave the process environment alone. |
| `self/run.py` | Keep checked `check_output` in main and update the process before any child or worker. Preserve `tool_prefix()`, version check, lock guards and per-command overrides. |
| `adversarial/bridge/run.py` | Update the process for inherited and explicitly merged child environments. Keep the launch `OSError` fallback. |
| `adversarial/lean/run.py` | Update only `ENV`. Keep the 60-second discovery timeout and the `OSError` and timeout fallbacks. |
| `adversarial/lean/probe.py` | Update only `env`. Keep unchecked discovery and propagate launch errors. |
| `adversarial/self/run.py` | Discover once at `ROOT` with 120 seconds, retaining its existing Lean existence guard and launch/timeout fallbacks. Prepare the effective PATH once before workers. Apply it to fresh child copies before `env_extra` and shadow sanitation. Leave the parent untouched. |

Unchecked nonzero results and blank output give no pin. Never interpret
blank output as a local `bin`. Preserve checked failures and downstream
missing-tool diagnostics. Keep scratch validation, logs, cancellation,
statuses, flags, proof and mutant expectations, skip options and all
existing checks. No changes to unrelated adversarial drivers, deliberate
fake PATHs, native commands, Odin dependencies, proofs, generated files,
mise tasks, workflows or Windows support. This changes test orchestration
only. The existing emitter and audit review findings are separate work.

## Focused acceptance tests

Add unskipped cases in `tests/test_harness_timeout.py` so the existing
test invocation runs them. Use mise Python 3.13, standard-library argument
arrays and bounded foreground children. Run each of the eight scripts in
a fresh `sys.executable -I -B` interpreter with a private fixture under
`.raven` containing a space. Use a minimal copy of the driver, helper
and needed siblings to isolate import-time scratch and logs. Stub mise
responses, supply valid driver arguments and intercept the first relevant
child launch before any build, proof or mutation. Capture the actual
`env` or inherited environment there. For adversarial self invoke its
`run` with a dummy argv. For bridge, which executes at module scope,
stop at the subprocess boundary with a test-only sentinel. Fail if the
expected boundary is never reached. Make assertions while aliases are live.

1. **Precedence and isolation.** Give the baseline distinct executable
   files for `lean`, `lake`, `clang`, `cc` and `ld` plus a second PATH entry.
   Give the mock pin all five plus `ld64.lld` and `raven-path-sentinel`.
   For JSON drivers supply a different process PATH and a marker in the
   JSON overlay. Require the marker and removal of inherited `LEAN_PATH`.
   Use real `shutil.which` on the captured PATH. Require both pins by
   `samefile`, exact baseline native paths, both extra names absent,
   the unchanged suffix and exactly two aliases. Assert parent isolation
   as specified above. The original prefix must fail native and absence
   checks. Omitting pinning or appending the pin must fail precedence.
2. **Already filtered and partial.** Repeat with links to both pins
   first and require byte-identical PATH. Repeat with only pinned Lean
   executable and Lake missing or non-executable. Require inherited Lake,
   pinned Lean and unchanged native lookups. Repeat setup and require no
   second prefix. Verify removal of private aliases after child exit.
3. **Discovery and setup failures.** Return exit 7 with a valid root.
   Require `CalledProcessError` with 7 for checked calls, unchanged PATH
   for unchecked calls. Fail the JSON call separately and require no
   subsequent discovery. Inject launch `OSError` and timeouts according
   to the table and assert propagation or fallback exactly there. Test
   blank output and missing bin for no new prefix. Retain Stage 8's unset
   PATH and second-link failure tests, including cleanup and propagation.
4. **Isolation and shadows.** In an isolated interpreter import copied
   self `run.py` without the helper and require no discovery. Exercise
   adversarial self with a shadow cwd and an explicit `LEAN_PATH`. Require
   the override, removal of `RAVEN_BUILD_ROOT` and `RAVEN_RUN_DIR`, private
   `XDG_CONFIG_HOME` and the same pinned and native lookups. Check the
   isolated sibling import resolves the checkout's `semantics.py`.

Run `mise exec -- python -B tests/test_harness_timeout.py` after
implementation. Require exit 0 including existing timeout and status
tests. The sealed-SHA gate owns `mise run test:advanced-lean`. Require
exit 0 with the real native comparisons, freshness refusals, axiom audit
and mutant rejections intact. Record the SHA, final exit status and
complete combined log path under `.raven` for each check. An incomplete
log cannot establish a pass. The coordinator runs remaining drivers and
the full `mise run test` after both reviewed changes merge. All execution
checks above are pending.

## Lean bindings and native builds

`raven lean bindings`, `build` and `run` capture the entry source in private
scratch with its original Lean module path. One isolated kernel audit checks
theorems and records elaborated export types. Lean generates C from the same
captured source. Raven compares the C prototypes with the elaborated exports
before publishing ABI artifacts and uses the private C file for native builds.

Native `build` and `run` reserve the library in `RAVEN_LEAN_OUT` and the
executable at `RAVEN_LEAN_BIN` before publishing artifacts. A concurrent
command targeting either of those files exits 1 while the reservation is
held, including while the first command runs the executable. Set separate
output paths for concurrent builds or runs.

Use `raven lean bindings --check [FILE]` to check the checked-in bindings in
place, or `raven lean bindings --all [PATH...]` to renew bindings discovered in
the project. Misplaced switches and surplus operands exit 2 before launching
tools or writing files. Replace `raven lean bindings FILE ODIN_PACKAGE` in
existing drivers with `raven lean bindings FILE`. Pass `ODIN_PACKAGE` to
`raven lean build FILE ODIN_PACKAGE` or `raven lean run FILE ODIN_PACKAGE`.

[Lean audit and shared slots](raven-lean-audit.md) documents the compiled audit,
the interpreted fallback, and `@[csimp]` rejection.
