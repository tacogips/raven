# Veil backend implementation evidence

## Lean recursion on large models

The review invariant for this change is that Lean may spend more work elaborating
the same checker. Raven still requires the matching Quint exit status and complete
verdict before it reports a result.

Lean 4.35.0 reported the depth failure at the generated `quint_module` command
for both inputs. A stack-only control used a 32 MiB Lean thread stack and still
failed. Lean emitted a checker binary and exited with an error, so Quint
discarded it. The workspace depth option succeeded on one of the
two inputs and moved the failure mode into unbounded exploration. Its checker
rose to about 343 MiB RSS in six seconds before the experiment stopped it. A
separate three-second sample of the same checker reported over 1.3 million
distinct states on its native progress stream. Raven's automatic command showed
only its engine selection line during that search. Cancelling just the native
checker in a separate run gave Raven exit 3 and a signal diagnostic. The other
model still failed with `-DmaxRecDepth=16384`. An option probe read 1,024 inside
Veil's module scope while Lean's command state retained the 4,096 workspace depth.

The Lake package option applies to generated sources via `lake lean`. The
installation records the policy and invalidates the existing checker and proof
caches under the existing lock. The [migration guide](../docs/migration/raven-veil.md)
records the synthetic build results and the open search limit and progress work.

The reviewed invariant is that a check emits a verdict only when the selected
engine reports a complete result consistent with the child exit status. In
automatic mode, the wrapper checks the definedness of every supported use
reached from init, step or the selected properties. An undefined use, an
unsupported IR form and a model with zero initial states each produce exit 3.

## Implementation details established during verification

- Quint 0.35.0 records `--invariant safe,other` as one metadata string.
  The generated `q::inv` expression has a separate argument for each name.
  Raven checks both representations. The two-invariant regression requires the
  second property to be reported by name.
- A child running Quint inherits the installation lock. The next install or
  cleanup still waits if Raven is killed while Quint is operating on the
  workspace.
- A model declared in `raven.json` can simulate with an imported init, step
  or safety property. The imported queue regression checks the full graph
  through six additions and refutes the five-addition limit.
- Stage 7 and stage 9 use `refute` to establish reachability and obtain their
  native replay inputs separately from `quint run --out-itf`.
- `AGENTS.md` retains the owner's existing wording for future examples.
  The verified migration explicitly requires the owner's agreement to edit it.

## Measurements

Darwin arm64, Quint 0.35.0. The installed workspace was moved into private
storage under `.raven` and then passed Raven's positive and negative install
self-checks. A separate cold install completed in 786 s while other
verification jobs were active. Its read-only readiness check reported
4.97 GB for the installation and 0.20 GB for the two warm checkers. Both
temporary installation tests used private directories. The default backend
produced these exhaustive counts.

| Model | Reachable states |
| --- | ---: |
| `counter` | 42 |
| `kv_lease` | 4,938 |
| `tab_focus` | 6,491 |
| `bounded_layout` | 608 |
| `bounded_layout` from `gapInit` | 3 |
| `gate_controller` | 7,255 |
| `lamp_timer` | 52 |
| `rate_limiter` | 1,156 |
| `init_publish` | 6,594 |
| `verify_schedule` | 212 |
| Operator comparison | 61 |

The pinned Rust evaluator agreed on the operator comparison. Running the
design's nested-position matrix through the production Odin wrapper yielded
74 matching outcomes and 20 deliberate refusals across 94 cases. The
recorded outcomes are in `form-matrix.log`. The negative
control for the closed IR refuses edited kinds, operators, argument counts,
qualifiers and fields. The real checker produced exit 3 for a reachable
undefined value, both zero-initial-state cases, syntax and type errors, and an
unresolved name. Traces preserve arbitrary-size integer literals.

The cache fixture confirmed a second timestamp hold while a child was still
running, eviction of an older checker under a 1 GB limit, preservation of a
recent checker, and removal of stale temporary builds. The concurrent install
fixture ran setup once for four callers. Its failed warm check left no ready
marker. Cleanup waited for a live verification without removing its marker.

The real cache regression ran in an APFS clone, reused the same checker
directory and binary, detected a truncated executable as exit 3, and passed
again after cleaning. The cached check took 6.05 s under concurrent
verification and a fresh Lean install. Its cache assertions compare the checker directory and binary. The test
records elapsed time. The caller's Lean version and the
workspace's library source digest matched before and after the regression.

The stage 9 replay initially failed when prepending Lean's entire `bin`
directory selected its bundled Clang and LLD. LLD could not parse
the installed Xcode SDK's TAPI targets. The stage helper now exposes only
the pinned Lean and Lake commands. Leak checks, compiler flags, and the
Odin and Lean versions remain the configured ones.

The full test run reached the same SDK mismatch in the legacy advanced Lean
harness. For the rerun, a checkout-local `xcrun` shim under `.raven` selected
the installed macOS 26.5 SDK for Lean's bundled linker. Other Xcode commands
continued to use the configured Xcode installation. The advanced Lean gate
passed with that SDK.

The full `mise run test` rerun exited 0 after 3,699.95 s with the private
Veil installation and the SDK shim. The complete log is
`.raven/veil-implementation/logs/test-compatible-sdk.log`. It includes all
2,574 parity vectors, 397 helper checks, and 23 adversarial self checks.

The first full test run found two stale source-mutation patterns in the
native-helper gate. The base commit's audit already checked an integer theorem
count and the size of a typed problem list. The mutation driver now targets
those same checks in their current forms.

Logs for this run are under `.raven/veil-implementation/logs/`. All six new CLI
test groups independently exited 1 against the saved pre-change binary. Darwin
and Linux ARM64 type checks passed with `-vet`. The Windows AMD64
type check passed with the usual flags. The separate vet run diagnosed two
platform-conditional unused imports already present in the CLI.

The corpus counts and comparative timings in the design came from the design
review. The implementation runs used the repository models. Linux execution
and hosted CI performance remain unmeasured.

## Implementation review follow-up

The formal tests check each of the 12 partial operator guards, conditions in
the supported nested positions, and five rejected operator forms against
recorded Quint IR. Independent real Veil checks report the operator by name
for each undefined case and hold for each defined counterpart. Removing
each guard individually failed the formal test. Removing the `set` guard
made Veil report a violation where Raven must report an undefined value.

The six-model cache regression starts with an empty cache in a private APFS
clone. In the first run, checker builds took 7.82–25.15 s and the repeated
checks took 1.14–1.65 s. All six directories survived and the six checker
binary modification times were identical on reuse. A truncated checker
produced exit 3 and was rebuilt successfully after `veil clean`.
With the hold disabled, Quint evicted a directory on the fifth model and the
retention assertion failed.

The CLI tests cover private install `PATH` construction, timestamp idempotence,
the age cutoff for all five leftover patterns, and two interrupted cleanup
states. They also inspect the lock file from inside the fake installer to
check that empty and dead-PID locks have been removed and a live PID remains.
The discovery tests assert simulation selection, engine details, and exact tool
dependency edges for local and imported names. Evidence for these runs is in
`.raven/veil-revision/`.

The four targeted mise gates exited 0. The first full run exited 1 when the
CLI's no-shell scan matched the name of a dummy executable in the PATH test.
The fixture now links `tar` and `cat`. The direct adversarial CLI rerun passed
all 222 checks. With the same private Veil installation and SDK shim, the final
`mise run test` exited 0 in 4,143.59 s. The complete log is
`.raven/veil-revision/mise-test-verified.log`. The Veil gate took 618.91 s in
that run. Its six checker builds took 11.43–23.30 s and reuse checks took
1.29–2.16 s.

## Installation lookup and lock follow-up

The previous CLI exited 0 without waiting while the first install held the
lock in `quint --version` and had yet to create its installation directory.
It also exited 3 without the `no verdict:` prefix when Quint reported version
0.34.0. Both new CLI cases failed against that binary. The original mise
probe reached an inactive npm shim and failed despite an executable later on
`PATH`. The new Odin unit test passed with the revised search and failed when
the search was changed to stop at the first executable candidate.
A private clone also passed `raven veil install` and `install --check` with
the real inactive npm shim first on `PATH`. The cloned installation linked
the later Homebrew node, npm and npx executables. The probe took 97.69 s,
including the clone and the installation self-checks.

The V18 acceptance test puts a recording Java trap first on `PATH` for the
repository models, the full starter command, and a scratch project containing
both `verify` and `refute`. It invokes the trap once to check the setup and
clears the marker before running the acceptance commands. All three paths
passed. A control that invoked the trap during the starter workflow and
ignored its exit status failed on the marker assertion.
Stages 3 and 5 and the stage 7 and 9 verification and replay phases also
passed with the trap in place. Their source mutants, witness searches, and
native replay completed without creating the marker.

This follow-up records complete command logs and exit codes under
`.raven/veil-lock-tool-revision/`. The four targeted mise gates passed. The
final `mise run test` exited 0 in 3,290.56 s with the private Veil installation
and the existing checkout-local SDK shim. The Veil gate took 548.91 s. Its
six new checker builds took 8.58–19.69 s, and reuse took 0.63–0.80 s with each
checker binary's modification time preserved. The full log is `test.log`,
and `results.jsonl` lists the commands and their terminal exit codes.

## Adversarial review, session 5

The pre-revision binary reported one state and `holds` for the missing
backslash key and two states and `holds` for the unassigned initial
variable. The revised Veil checks reported exit 3 for the missing key
and the four action-effect cases. The same test preserved the key in
the trace, accepted present backslash and tab keys, accepted nested
higher-order calls, and reported the genuine violation at a state
with an undefined outgoing step. The named action with an opaque guard
gave a conservative refusal and both inline predicate guards held in
six states.

The recorded IR tests rejected all 14 dropped-condition mutants from
the review. The CLI regressions rejected 11 mutants across readiness,
installation self-checks, marker and deletion order, PATH isolation,
pruning locks, both explicit engine options, the Veil tool step and
the second project invariant. The cleanup test stopped an actual clean
while two checker trees remained and verified it could finish on retry.

On macOS, the worker build failed with Lean's entire bin directory on PATH
and succeeded with mise's filtered directory. Both runs used the system
`xcrun`. The advanced Lean, parity and adversarial backend harnesses now
take those tools from mise without prepending the bundled native linker.

Logs for this revision are in `.raven/veil-review-fix/`, including
`baseline-string.log`, `baseline-real.log`, `real-focused.log`,
`guard-mutants-verified.log`, `cli-mutants-verified.log`, and
`sdk-probe.log`. The writable checker cache remains within Quint's
toolchain trust boundary. Quint's JSON interface cannot distinguish a real
full search from a substituted executable that reports success.

A reinstall and readiness check passed in a private clone. Replacing the
checker binary for a violated model with a checker for a holding model
changed its exit from 1 to 0. Cleaning the cache and rebuilding restored the
violation. The clone was removed after the probe. The commands and exits
are recorded in `installed-cache-boundary.log`.

The read-only rerun over the 738 recorded sibling paths produced 702
compiled models with a selected invariant. The wrapper accepted 692 and
refused 10. Three refusals involved constants and seven involved action
effects. Four of the seven declared unused state in a module imported
for its types and definitions. The Rust simulator accepted a short run
of the two-pool model in that group. The wrapper conservatively requires
assignments for the imported module's state as well. The remaining paths
had missing selectors (24), had no selected invariant (9), or timed out
at compilation (3). Per-project counts are in `read-only-survey.log`.
The survey stopped after compilation and wrapper generation.

The targeted CLI, project verification, init and package gates exited 0.
The real Veil gate in the full run finished in 1,439.30 s. Its six private
checker builds took 10.87–24.11 s and reuse took 1.03–2.52 s with unchanged
checker modification times. The cache repair check returned an error for
the truncated checker and held after cleanup and recompilation.

The first full run exited 1 in `test:self` after 4,287.25 s. Its native
IR test picked Lean's bundled linker and failed to load the macOS SDK.
The self, adversarial bridge, Lean and self-audit harnesses now select
mise's filtered Lean path. Their standalone self and adversarial gates
passed. The complete `mise run test` retry exited 0 in 5,624.33 s with the
system SDK. The final Veil gate took 1,550.66 s. The two aggregate logs
are `full.log` and `full-retry.log` in the same evidence directory.
Runtime checks ran on Darwin arm64. Linux and Windows were typechecked.

## Refute settings validation

The recording Quint reproduced exit 3 for a relative `RAVEN_VEIL_HOME`,
a zero `RAVEN_VEIL_CACHE_GB`, and a relative `home` in the `[veil]`
table. Each pre-fix call ran `quint --version` and left a prepared
`.raven` directory. With validation at the command boundary, each call
returned exit 2 with its settings diagnostic, empty stdout, and no
output setup or Quint invocation. The live counter check exercised the
simulator miss and Veil fallback. It returned exit 1 with `holds safe:
veil, 42 states`.

Complete logs are in `.raven/refute-settings-review/`. The regression
exited 1 against the isolated pre-fix build
(`regression-exact-before-retry.log`) and 0 against the updated binary
(`regression-exact-after.log`). This local change uses the targeted
verification suites. The 15 Veil CLI groups, focused live Veil cases,
and `test:cli`, `test:project-verify`, `verify:init` and
`verify:packages` all exited 0. The CLI typechecked for Darwin arm64,
Linux amd64 and Windows amd64. Runtime verification ran on Darwin.

## Adversarial verdict and installation follow-up

The review's duplicate-key model returned `holds` with the prior binary.
With the key-cardinality check, the duplicate case returned 3 and the
distinct-key case held. The root-file interposer also reproduced a false
`holds`. After snapshotting, both root-file and import rewrites preserved
the original two-state counterexample. Rust witnesses naming an action or
a variable returned 3. A namespaced value definition still produced a Rust
witness. The neighboring duplicate `Map` literal gave the same result in
Veil and Rust for the tested input.

All 19 focused mutants built and were rejected by the revised tests. The
mutation log includes the test exits and per-mutant logs. The full-disk
probe used an HFS+ image with zero free bytes. The prior binary exited 1
and left all five checkers. The revised binary exited 0 and left none.
Both images were detached and the scratch copies removed.

Complete logs for this revision are in `.raven/veil-review-6/`, including
`mutants-retry.log`, `full-disk-final.log`, `real-regressions-first.log`,
and `neighboring-forms.log`. Snapshot, cache and installation tests ran
on Darwin arm64. The documented cache trust limitation remains upstream
in Quint 0.35.0. An order-dependent set fold has an engine-specific
result, which the automatic command now names on stderr.

The final targeted `test:cli`, `test:project-verify`, `verify:init` and
`verify:packages` runs exited 0. An installation from scratch and its
read-only readiness check both exited 0 in `real-install.log`. Readiness
reported 4.99 GB for the installation and 0.20 GB for the two warm
checkers. The fresh installation was removed. Darwin arm64, Linux amd64
and Windows amd64 passed the CLI compiler checks.

The full run's Veil dependency finished in 1,839.85 s. In its private
cache test, six cold checks took 17.66–32.83 s and their repeated checks
took 1.44–2.35 s. The six binaries retained their modification times.
The deliberately truncated checker produced no verdict, and cleanup
allowed the model to hold after recompilation.

The complete `mise run test` exited 0 in 7,869.76 s. The log is
`.raven/veil-review-6/mise-test.log`. Its adversarial backend comparison
reported 1,115 calls, zero divergences, and 23 mutant kills. The final
self-adversarial suite passed all 23 checks. `xcrun` resolved to
`/usr/bin/xcrun` in mise's environment.

## Final implementation review, session 6

With SIGHUP ignored, the old simulator fixture wrote a violation and exited
normally. The regression then observed exit 0 from `refute`. A control that
restored the old signal handling only in the Veil fixture observed exit 1 from
`verify`. Both controls failed their assertions. With the fixtures restoring
the default signal disposition, Raven detected child exit 129 and returned
exit 3 with empty stdout in both cases.

The diagnostic regression uses a project directory containing double quotes.
Before the fix, simulator errors and compile errors from both commands printed
snapshot paths. Removing the prefix from decoded diagnostics now preserves the
original file path, including in the top-level Quint message. Real Quint
returned exit 3 with the original file and location for a syntax error in the
root file and a type error in an import. Both commands produced those results.

Complete logs for these checks are under `.raven/veil-review-6-followup/`.
The expected failing controls are `signal-before.log`, `veil-signal-before.log`
and `diagnostics-before.log`. The fixed regressions and the real Quint probe
are in `regressions-after.log` and `live-diagnostics.log`.

The targeted CLI, project verification, init, package and adversarial CLI
checks all exited 0. The complete `test:veil` gate exited 0 in 1,694.37 s,
including the damaged-checker refusal and successful rebuild in a private
clone. The CLI typechecked for Darwin arm64, Linux amd64 and Windows amd64.
Runtime checks ran on Darwin arm64. This local follow-up used the targeted
gates and left the repository-wide `mise run test` to the final-tree check.

## Adversarial review, session 7

The explicit Veil regression checks the readiness call and the entire
installation PATH sent to both Quint children. The live companion checks that a
foreign Lake is never called and the caller's test QUINT_HOME stays empty.
The edited-IR tests exercise missing fields, duplicate modules, invalid
expression positions and both invariant-order checks. The CLI tests also
exercise stale output, named violations, snapshot boundaries, failed writes
and lock and run-directory handling.

With symlinked proof-cache parents, the old cleanup deleted all three foreign
sentinels. The regression preserves them and verifies that cleanup removes
the three caches when their parents are real directories. Test fixtures for
the native and adversarial CLI suites use plain aliases for Veil homes in
checkouts with spaces. The explicit TLC control starts the Java trap; the
migrated stage, init and project checks run with the trap and disable Java
in nested mise invocations.

The additional verify diagnostic regression failed on a source path with
double quotes before the change. Rendering decoded source locations now
removes the snapshot prefix from Veil errors too. The installer self-check
uses the shared verdict parser, which accepts a violation only for the single
requested invariant and rejects a repeated name. Dropping the duplicate
name guard in the parser failed the installer regression. The redundant
number check in the installer was removed.

All 25 focused controls failed their regression assertions. Their commands,
exit codes and per-control log paths are in
`.raven/veil-review-7-resume/mutations.log`. The corresponding passing
diagnostic and lock cases are in `diagnostics-and-locks.log`, with
`diagnostics-before.log` recording the earlier failure.

The spaced checkout passed 545 native CLI checks and 222 adversarial CLI
checks. The earlier fixture produced four native failures and eight
adversarial failures there. The main checkout passed the same 222
adversarial checks. The CLI, package boundaries, project verification and
all 28 init cases passed. The log directory also records an exit 1 from the
Java trap control, which detected a Java launch through nested mise.

The CLI passed vet on Darwin arm64 and Linux amd64 and typechecked on
Windows amd64. Windows vet reports the same two unused imports in the
prior and revised checkout copies. Runtime verification ran on Darwin
arm64.

Stages 3, 5, 7 and 9 passed under the Java trap in 114.66 s, 133.56 s,
242.42 s and 477.65 s, respectively. The logs are `test-quint.log`,
`test-contract.log`, `test-extract.log` and `test-examples.log`.
The examples stage verified the source mutants and witnesses, replayed
traces natively, audited the Lean proof axioms and confirmed that the
re-extracted source mutants break their named theorems.

The complete `test:veil` gate passed in 1,190.13 s. Its six cold cache
checks took 10.12–24.50 s and reuse took 1.01–1.26 s with the checker
modification times unchanged. The truncated checker returned exit 3.
The check held again after cleanup and recompilation. The private clone
was removed, leaving one real installation. The full log is
`test-veil.log` in the same evidence directory.

The repository-wide `mise run test` remains the operator's final-tree
check. This revision did not rerun the network installer or hosted CI.

## Explicit replay integration

Project verification cases P18 and P19 passed. P19 configured an imported
harness and a custom Odin runner in the same project. The runner accepted
the Rust-generated trace in all three runs. The automatic Veil check
reported a hold, a violation with part exit 1 and an undefined list lookup
with part exit 3. Rust found the named refutation witness. P18 checked
multiple named invariants, failed refutations and missing Veil readiness
with a recording Quint.

The CLI and adversarial CLI suites passed 553 and 222 checks respectively.
The managed Lean test also passed under the Java trap after it began
resolving the checkout's pinned executable before entering isolated
projects. The first CLI attempt failed at that test when the isolated
project found an unconfigured Lean toolchain.

The project scheduler check covered 212 reachable states and replayed 200
sampled traces. The initialization gate covered 6,594 reachable states,
replayed 200 traces and passed all 30 acceptance and mutation cases. The
native helpers passed 857 golden cases and 4,540 live comparisons, and
rejected all 18 source mutants, including M15 and M16. Package boundaries,
typed replay, the Quint–Lean–Odin contract and both extraction gates passed.
The real explicit Veil isolation check used the existing installation from
an isolated home and passed under the Java trap. The advanced Lean gate
used Lean 4.36.0 and checked 3,084 vectors with 896 expected faults and
six rejected source mutants.

The real Java-free gate passed all ten Veil model checks, plus the Rust,
starter and project checks. Its explicit TLC control reached the Java
trap. The examples gate covered 3,200 bounded-layout paths, checked the
three model machines in Veil and rejected each of the three example
mutants in Veil, native replay and the named Lean theorem. The explicit
Apalache layout induction gate checked the initial state and preservation
by `repeatToggle`.

Complete command logs for this integration are under
`.raven/merge-verification`.
