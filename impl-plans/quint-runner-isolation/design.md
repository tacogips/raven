# Isolate custom Quint runners

## Failure and scope

In Bukko, `odin/jobs/replay` and `odin/canvas/replay` both build to
`.raven/runner_replay`. Between one compiler's exit and its caller opening
that path, the other compiler can replace the executable. Implicit shrink
can reopen the path many times. Even a unique name per package would leave
two invocations of the same package racing.

The proposed change belongs in `cli/quint.odin`, with compatibility checks
in `tests/cli` and `tests/adversarial/cli`. The coordinator owns
`tests/runner_isolation.py`, mise integration and the full suite. This
design leaves the shrink algorithm, process helpers, models, translator,
generated sources and build configuration unchanged.

## Reviewed invariants and ownership

1. **Exclusive creation.** For every custom build, reserve a fresh directory
   before starting Odin. Overlapping owners must have different directories,
   even with identical arguments. Odin dev-2026-12's `os.make_directory_temp`
   creates the directory and retries on an existing name. Successful creation
   establishes ownership. No lock, shared publication path or package cache
   is needed.
2. **Containment.** Use `os.make_directory_temp(".raven", "runner.", context.allocator)`.
   The package is passed unchanged as one build argument. Only the leaf
   `runner_` plus `basename(pkg)` depends on it. Join that single component
   to the returned directory with `join_path`. The prefix makes even dot
   components ordinary names. Absolute paths, parent segments, trailing
   slashes and spaces cannot redirect output or cleanup. Respect the
   checkout's existing `.raven` link.
3. **Lifetime.** Replace the build-only helper with one synchronous helper
   that takes the consumer arguments and whether it is shrinking. It owns
   both build and consumption. Immediately after successful reservation,
   arrange `defer` for `os.remove_all` of exactly the returned directory.
   Keep the defer in the scope enclosing **both** calls to `run`. A defer
   inside a completed setup block or build-only helper would fire too early.
   The command arena keeps path strings alive independently of filesystem
   cleanup.
4. **Failure and release.** Preserve `mkdir_p(".raven")` and its existing
   diagnostic. On reservation error use `fail(EXIT_FAILURE, ...)` with the
   parent and OS error. Start no build and never fall back to shared output.
   On build failure return its code without launching a consumer. On every
   return after reservation, including start errors, partial builds and
   child failures, attempt cleanup without masking the original status or
   diagnostics. Never sweep siblings, old binaries, traces or the parent.
   Forced termination of the CLI can bypass defer. A later invocation has
   no authority to reclaim such leftovers.

Keep the existing `run` argument arrays and inherited streams. In
`cli/util.odin` and `cli/sys_posix.odin`, `run` waits for the child, retries
interrupted waits and propagates exit or signal status. In
`quint-odin/shrink.py`, each probe uses synchronous `subprocess.run`.
Waiting for Python therefore covers the last probe. The same reserved
path supplied in the single `-out:<bin>` argument must reach the consumer.

| Route | Behavior to preserve |
| --- | --- |
| Unset, empty or literal `replay` | Build package `replay` to persistent `.raven/replay`. No scratch ownership. Classify before taking the basename so `./replay` stays custom. |
| `replay` | Require traces. Execute the built path with all original trace arguments in order. |
| `test` | Build only after successful simulation and a complete trace count. Pass sorted ITF paths. Retain the reported trace directory. `simulate` never builds. |
| Implicit `shrink` | Require exactly two positional arguments. Run Python with the original script and arguments, overriding `RAVEN_RUNNER_BIN` only for that child. |
| Explicit `--runner` | Preserve existing validation and direct Python forwarding even with a custom environment. No build, scratch, environment override or deletion of the supplied binary. |

## Acceptance matrix

| Case | Required observation |
| --- | --- |
| Bukko pair and identical package pair, each on replay, test and implicit shrink | A bounded process barrier lets both builds publish before either consumer proceeds. Both directories already exist at compiler entry. Raw output parents differ. Each consumer reads its own invocation marker. A global lock would time out. |
| Staggered completion, including a failing peer | Finish one command while the other still needs its binary. Only the first directory disappears. The survivor can execute again, including a late shrink probe. Both directories disappear after exit. Preseeded sibling files, directories and Stage 1 binary survive. |
| Spaced, absolute, parent-relative and trailing-slash packages | Exact package argv, a single direct scratch child of `.raven`, unchanged executable leaf and identical build and consumption paths. Preserve empty, spaced and option-like trace arguments. |
| Default routes and explicit shrink | Exact Stage 1 output and environment, explicit runner untouched. Invalid usage, failed simulation and incomplete traces start no runner build. |
| Creation and build failures | Parent failure keeps `raven: cannot create .raven`. Reservation failure exits 1. A compiler writing partial output then exiting 3 leaves no owned scratch, exits 3 and starts no consumer. |
| Consumer and launch failures | Runner exit 4, Python failure, signal 2 (130), missing tool (127) and start failure (126) retain their respective statuses and diagnostics. Check cleanup after each. |

In `tests/cli/main.odin`, split the existing spaced-package assertion around
the variable directory and check the fixed build fields and leaf exactly.
In the adversarial log comparison, normalize only the random suffix of
`.raven/runner.<token>/runner_…` in the custom build output and matching
shrink environment field. Check raw equality first. Update only Q24, Q29
and Q49 in `expected.json` to use the placeholder. Preserve Q29's failing
tool name, all default paths and file snapshot checks. The fake tool records
the executable basename, so the coordinator's overlap test must check
identity before any normalization.

## Baseline verification

These checks exercise the existing CLI on macOS with Odin dev-2026-12.
They do not establish isolation. The coordinator's barrier test was absent
at review time. Implementation and full-suite integration remain pending.

The checkout denied writes to mise's task state and the external target
of `.raven`. The retry used an unmodified source copy under
`/private/tmp/.raven/quint-design.e9csvwjt/source`, local build storage,
isolated mise state, offline tools and mise Python 3.13. Each log includes
combined output and the command's final exit status.

| Command | Checkout exit and complete log | Scratch copy exit and complete log |
| --- | --- | --- |
| `mise run build:cli` | 1 · `/private/tmp/.raven/quint-design.e9csvwjt/build.log` | 0 · `/private/tmp/.raven/quint-design.e9csvwjt/copy-build.log` |
| `mise run test:cli` | 1 during build · `/private/tmp/.raven/quint-design.e9csvwjt/cli.log` | 0 · 10 unit tests and 189 integration checks passed, optional slow Lean build skipped · `/private/tmp/.raven/quint-design.e9csvwjt/copy-cli.log` |
| `python tests/adversarial/cli/run.py` | 1 during scratch creation · `/private/tmp/.raven/quint-design.e9csvwjt/adv.log` | 0 · 220 passed, none skipped · `/private/tmp/.raven/quint-design.e9csvwjt/copy-adv.log` |
