# Raven verification time evidence

Follow-up implementation for [the verification time design](../docs/migration/raven-time.md).

## Baseline and measurements

The baseline whole runs at four jobs took 2,003 and 1,887 seconds. The measured hot
tasks were Veil at 1,357 seconds, native helpers at 486, examples at 445, and parity
at 411. The workflow notes retain child-process samples for the baseline and the
focused comparisons. The sampler runs four times per second, so its processor
totals are lower bounds and very short children can be absent. Baseline runs
and implementation checks shared a loaded ten-core machine. The implementation
samples reached load averages above 30.

| Completed check | Evidence |
| --- | --- |
| `mise run --jobs 2 test:verify-budget` | Exit 0. The task took 85.64 seconds and the command took 90.59 seconds with dependencies. All 13 integration cases and the formal package tests passed. |
| Budget source controls | Exit 0. B3, B5, B7, B11, B4 and B9 rejected K1 through K6 respectively. |
| Shared definedness | Exit 0. Three Veil checkers evaluated 68 invariants covering all 34 cases. The shared portion took 273.7 seconds at the observed load. End-to-end diagnostic and partial-domain checks also passed. |
| Shared checker mutation | Exit 0 for the control driver. The checker returned exit 1 and named only the mutated undefinedness invariant. The 12-case baseline and mutation together took 124.9 seconds. |
| Retained Veil model checks and V3 | Exit 0. All nine model checks retained their explored state counts. The 3-state bounded-layout gap check also passed. Flipping each retained `safe` property was rejected with a counterexample. |
| Ordinary parity driver | Exit 0 in 140 seconds with 159 processor seconds sampled at load 37 to 31. The three backends checked 2,574 vectors. Five tampered-vector cases and eight source anchors passed. |
| Independent native parity | Exit 0 with controls enabled. The comparison rejected a changed independent expectation. Both source controls also detected their defects. |
| `mise run --jobs 2 test:examples` | Exit 0 in 276.82 seconds. The per-child logs report check 42.9 seconds, differential 210.3, verify and replay 157.3, proof and proof anchors 33.5, negatives 65.2, and skills 0.1. The phases overlapped. |
| `mise run --jobs 2 test:native-helpers` | Exit 0. The task took 285.32 seconds and the command took 287.76 seconds with dependencies. All 865 golden cases and 4,540 live cases passed, with zero Python fallback in the ordinary live comparison. Fault injection passed. |
| Native helper recording | Exit 0. The Python reference and Raven agreed on all 4,540 seeded cases before the digests were written. H1 and H3 each made exactly one Python fallback. H2 rejected the codegen source mutant and used the digest for the unaffected case. |
| Reuse compiler witnesses | Exit 0. Odin accepted each form with its test declaration present. Removing that declaration preserved the accepted cases' behavior and made the blocked cases fail compilation. |
| Reuse integration | Exit 0. The test declaration and live source edits both invalidated stored replay passes. The Lean source, its imported file and the binding file each triggered a rerun. A compile-time evaluation was refused. The printed replay JSON retained its options, handled a quoted path and supported input invalidation after pasting. |
| Strict vectors and reuse source controls | Exit 0. Vectors refused a runtime-dependent Lean input. The six source mutants were rejected, including the mutant that applied compilation-only reuse to vectors. |
| Control-mode and anchor checks | Exit 0. Combined environment values, invalid modes, anchor counts and actual source anchors passed. |
| Compiler and Odin safety checks | The prebuild check passed for `cli`, `formal`, `reuse` and six callers. The repository's CLI check passed for macOS, Linux and Windows. An extra Windows `-vet` run reported pre-existing unused `core:os` imports in unrelated files. The Odin safety checker reported zero findings. |

Complete logs for the focused implementation checks are under `.raven/raven-time`.
Sampled child durations and complete logs from the timed runs are in the workflow
notes' `times` directory.

Gate attempt 1 passed type checking, package and tidy verification, the CLI
suite, verify reuse, Veil and self-verification. It reported three failures
on this slice.

| Task | Exit | Wall time | Correction |
| --- | ---: | ---: | --- |
| `test:reuse-inputs` | 1 | 98 s | Include `cli/verify_budget.odin` in the embedded source identity and test that editing it invalidates a pass. |
| `test:project-verify` | 1 | 311 s | Require the initialized `"time": {}` field in P5's exact configuration comparison. |
| `test:verify-budget` | 1 | 7 s | Build the B9 compatibility CLI from a source copy outside the checkout's mise configuration, with the isolated HOME intact. |

The gate's Veil task passed in 761 seconds. The cache, eviction, damage and
isolation checks now run in `test:veil-cache`, which remains a dependency of
the whole suite alongside the regular and partial-operation checks. The
Veil real-model groups and project verification cases report wall time.

| Check after the gate corrections | Exit | Wall time |
| --- | ---: | ---: |
| P5 in isolation, including command setup | 0 | 2.8 s |
| `test:reuse-inputs` | 0 | 90.9 s |
| `test:verify-budget`, including dependencies | 0 | 87.8 s |
| `test:verify-budget` with mise shims first on PATH, including dependencies | 0 | 81.4 s |
| `test:verify-budget` with controls, including dependencies | 0 | 158.4 s |
| `test:project-verify` | 0 | 270.3 s |
| `test:veil` | 0 | 142.6 s |
| `test:veil-cache` | 0 | 145.5 s |
| `test:veil-partial` | 0 | 301.1 s |

The reuse audit covered all 773 compiler-exported inputs. Editing the budget
source changed the identity in the compiler-built probe. All 13 budget cases
passed with each PATH, and the controls again rejected K1 through K6. Project
verification spent 153.3 s in P1 and 134.9 s in P2, which overlapped. The next
longest cases were P15 at 51.8 s, P21 at 36.7 s and P20 at 29.3 s. The observed
one-minute load at the boundaries of the focused runs ranged from 10.9 to 37.1
on ten cores.

The split Veil logs match all 136 recorded commands, outcomes and case markers
from the first gate. Within the regular task, the real-model groups accounted
for 86.6 s, including 25.4 s for reviewed definedness and 24.4 s for Java-free
checks. The private cache group took 141.1 s. The partial task spent 206.3 s on
the three shared checkers and their 68 wrapper cases, then about 94.6 s on the
separate end-to-end diagnostics. The focused partial task exceeded the
300-second target by about one second at the measured load.

The first whole run exited 1 at 166.0 s when the isolated tool-path harness
could not import the parity driver's new control modules. The fixture now
copies the two modules and expects the shared IR worker command. The driver
restores the import search path after loading its helpers. All eleven harness
tests then passed, along with the phase-selection and source-anchor tests.

The measurement retry used four jobs and continued through failures to record
the rest of the task timings. It exited 1 after 2,093.8 s. The only failing
task was Veil's fake CLI inventory case, which reached its 40-second timeout
while using the shared machine slot pool. With the only slot held in a
private HOME, the old fixture waited and passed after release. The corrected
fixture passed while that slot was still held, using its own pool. Its
timeout and inventory assertions are unchanged.

The machine's one-minute load was 34.7 at the start of the retry and 25.2 at
the end, with an observed reading of 48.8 on ten cores. The following tasks
exceeded 300 s in that run.

| Task | Wall time | Observed work |
| --- | ---: | --- |
| `test:adversarial-backends` | 699.9 s | 1,115 source calls across both backends and 23 deliberate mismatches. Sampled mutant commands alone spanned 95.8 s in `flows` and 79.5 s in `zoo`. |
| `test:adversarial-quint` | 519.0 s | 223 s in comparisons of alternate valid Odin programs and about 246 s in the initial native, IR and Quint comparisons. Those alternate inputs stay in the ordinary run. |
| `test:project-verify` | 507.8 s | P1, P2 and P15 took 291.4, 232.5 and 123.8 s respectively, with two cases overlapping. P1 and P2 each took about half as long in the focused run. |
| `test:advanced-quint` | 502.0 s | 2,448 generated vectors and 650 expected faults. Its sampling and bounds differ from parity, including slice bounds of 4 instead of 16. |
| `test:lean-audit` | 481.2 s | 11 parallel Lean cases, nine serial cases, native replay on 160 traces and the ordinary L7 input-key check. All ten gated source anchors were checked. |
| `test:native-helpers` | 371.7 s | 865 golden and 4,540 generated cases, with zero Python reference fallbacks for the generated cases. The focused task took 285.3 s. |
| `test:cli` | 324.4 s | The same task finished in 180.3 s in the focused gate checks. |
| `test:examples` | 312.5 s | Separate replay of 306 tab-focus and 506 layout traces, plus the remaining extraction, verification and proof checks. The focused task took 276.8 s. |

The adversarial backend suite now gates the 12 source edits that deliberately
compare altered extraction results against the original native outcomes.
The ordinary suite compares the original inputs, checks each edit's exact
source anchor and reports every case's wall time.

## Passing whole-suite runs

Both four-job runs exited 0. They used the existing caches and made no
source changes between runs. The first took 1,658.1 s at load 23.2 to
18.7. The unchanged run took 998.6 s at load 17.6 to 8.3 on the same
ten-core machine. They used 6,390.4 and 3,742.9 task seconds respectively.
The 30-minute ordinary limit was met in both runs. The unchanged run
exceeded ten minutes by 398.6 s. Neither run establishes the 15-minute
idle-machine target. Full output, exit status, load readings and sampled
child timings are in the workflow notes.

| Task | Base (s) | First pass (s) | Unchanged (s) |
| --- | ---: | ---: | ---: |
| `builds:prepare` | — | 0.02 | 0.01 |
| `check:cli` | — | 0.72 | 0.73 |
| `test:advanced` | — | 63.20 | 36.15 |
| `test:advanced-lean` | — | 116.85 | 60.95 |
| `test:advanced-quint` | 192 | 360.91 | 195.07 |
| `test:adversarial-advanced` | — | 12.45 | 10.92 |
| `test:adversarial-backends` | 358 | 418.37 | 246.76 |
| `test:adversarial-bridge` | — | 57.93 | 39.34 |
| `test:adversarial-cli` | — | 119.79 | 94.03 |
| `test:adversarial-frontend` | — | 39.37 | 26.75 |
| `test:adversarial-itf` | — | 6.52 | 5.13 |
| `test:adversarial-lean` | 265 | 321.92 | 228.54 |
| `test:adversarial-quint` | 375 | 547.29 | 346.07 |
| `test:adversarial-scratch` | — | 0.68 | 0.61 |
| `test:adversarial-self` | — | 104.90 | 63.89 |
| `test:backends` | — | 22.28 | 15.78 |
| `test:build-paths` | — | 0.79 | 0.81 |
| `test:build-reuse` | 249 | 99.54 | 76.33 |
| `test:cli` | 187 | 236.33 | 154.84 |
| `test:cli-unit` | — | 2.48 | 1.53 |
| `test:contract` | — | 24.14 | 15.23 |
| `test:direct-output` | 188 | 124.39 | 74.01 |
| `test:examples` | 445 | 260.65 | 155.28 |
| `test:extract` | 315 | 143.54 | 80.97 |
| `test:extract-lean` | 254 | 124.26 | 68.87 |
| `test:formal-unit` | — | 2.10 | 1.25 |
| `test:harness` | — | 15.44 | 9.76 |
| `test:helpers` | — | 45.51 | 27.45 |
| `test:ir` | — | 84.42 | 56.48 |
| `test:ir-allocation` | — | 171.71 | 38.41 |
| `test:itf` | — | 2.90 | 3.00 |
| `test:lean` | — | 241.53 | 145.91 |
| `test:lean-audit` | 268 | 261.03 | 178.34 |
| `test:native` | — | 9.55 | 8.95 |
| `test:native-helpers` | 486 | 287.73 | 196.49 |
| `test:negative` | — | 2.82 | 2.39 |
| `test:parity` | 411 | 144.38 | 83.93 |
| `test:prepare` | — | 0.93 | 0.27 |
| `test:project-verify` | 303 | 307.40 | 205.83 |
| `test:quint` | — | 20.91 | 12.19 |
| `test:reuse-inputs` | — | 100.57 | 75.43 |
| `test:reuse-proof` | — | 6.62 | 3.04 |
| `test:reuse-unit` | — | 1.57 | 1.12 |
| `test:self` | — | 166.97 | 85.34 |
| `test:starter` | — | 10.48 | 6.95 |
| `test:veil` | 1357 | 626.09 | 155.61 |
| `test:veil-cache` | — | 229.81 | 145.83 |
| `test:veil-partial` | — | 126.50 | 72.80 |
| `test:verify-budget` | — | 81.33 | 59.54 |
| `test:verify-reuse` | — | 62.40 | 56.14 |
| `verify:init` | 171 | 166.49 | 109.33 |
| `verify:packages` | — | 2.51 | 1.76 |
| `verify:tidy` | — | 1.41 | 0.73 |

The base Veil task included work now measured in the cache and partial
tasks. The CLI bootstrap was already built and mise skipped it in both runs.

| Task above 300 s | Observed work in the passing runs |
| --- | --- |
| `test:veil` | 626.1 s in the first pass included 236.9 s for reviewed definedness and 108.2 s for the large-model group. Those groups took 21.2 and 14.6 s in the unchanged run. |
| `test:adversarial-quint` | The initial comparisons took 249 s in the first pass and 134 s in the unchanged run. The alternate valid programs used another 210 and 144 s respectively. These exercise additional source inputs. |
| `test:adversarial-backends` | The ordinary `zoo` and `flows` cases took 184.5 and 73.6 s in the first pass, compared with 118.9 and 30.6 s in the unchanged run. Both runs kept all 1,115 calls in the original comparison. |
| `test:advanced-quint` | The task ran all 2,448 generated vectors with its independent bounds and fault cases. It took 360.9 s in the first pass and 195.1 s in the unchanged run. |
| `test:adversarial-lean` | In the first pass, the initial native comparison used 99 s, detector sensitivity used 71 s and native agreement on alternate programs used 109 s. The unchanged run took 228.5 s overall. |
| `test:project-verify` | P1, P2 and P15 took 156.0, 132.0 and 98.3 s in the first pass, with cases overlapping. The unchanged run stayed below 300 s. |

## Coverage of removed work

| Work removed from an ordinary run | Defect detection that remains |
| --- | --- |
| Separate checkers for the partial operators and expression positions | Veil evaluates the actual Raven-generated guards together. The V2 mutation changed one guard and the matching invariant failed. Separate end-to-end verdicts also remain in the domain and reviewed definedness tests. |
| Recomputing the Python side of fixed live helper cases | Each case still runs Raven. A changed input runs the reference side. A changed result always fails even if the fallback reference agrees. H1, H2 and H3 exercised these branches. |
| Duplicate Veil model checks | The remaining commands compare explored state counts and continue checking the same safety properties. Gate controller verification includes its original seven named invariants and the combined `safe` invariant. |
| Repeating the native parity program and building an extra IR worker | `test:native` owns the independent native comparison. Parity uses the prepared IR worker and its existing native, Lean and Quint comparisons. |
| Repeating every tampered-vector input across packages | The ordinary parity run requires each of the five tampering checks across the two model backends and the native comparison. The control run exercises all applicable packages. |
| Source fault controls in ordinary tasks | Each original check still runs on current inputs. The ordinary task checks the exact source anchors. The controls and release runs activate the source mutants, while input tests and coverage witnesses remain ordinary checks. |
| Duplicate CLI compilation in native helpers | The mise task runs the CLI built by its existing dependency. The fault-injection binary and source-mutant binaries still use their own builds. |

## Open verification

A controlled idle-machine run remains open. The baseline survey did not
finish every old mutant group or the full sequence of 68 separate Veil
checks. Gate attempt 1 and its focused corrections are recorded above.

The first `mise run test:controls` exited 1 after 771.7 s. Adding a
prebuild `-vet` check had exposed an unused local in the close-focus mutant.
The fixture now removes the dead declaration as part of the same source
edit and passes `odin check -vet`. The two ordinary timings above precede
this fixture-only correction. The four-job retry with
`ODIN_CHECK_CONTROLS=1` and `--continue-on-error` exited 0 in 1,927.8 s
at one-minute loads of 22.4 at the start and 8.1 at exit. Stage 9's
close-focus control produced the required Veil counterexample and
native replay mismatch, and broke `close_updates_focus_safely`.

The first controls attempt completed the adversarial backend and Veil
definedness controls. All 23 backend rejections matched the base's 12
source edit definitions across the selected backends. All 68 separate Veil
case verdicts matched the base table, and the altered shared guard was
rejected. The retry passed those suites again. The outcome inventory
matched the source tables for the budget, project verification, Lean
audit, verify reuse, build reuse, init, direct output, reuse inputs,
native helpers, parity, extraction, examples and adversarial backends.
Complete command logs and the inventory are in the workflow notes.

The budget uses processor time from children and descendants that were waited
for. A part with high wall time and low measured processor time produces a
waiting notice. A new limit applies to subsequent runs and to a fresh run of a
stored pass. Scope forms outside the scanner's recognized Odin forms can still
require an input declaration.
