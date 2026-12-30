# Raven self-review

The review started at `ebbf1cc` and assigned the fixes below to eight packages.
All 56 original reports have a decision. A report with separate scopes can
occur in multiple rows. The deferred and rejected sections preserve the triage
decisions.

The package changes and both sets of final-review fixes are integrated.
The verification records below distinguish native macOS arm64 execution
from Linux amd64 and arm64 compilation.

## Evidence and execution

The accepted review covered 17 downstream setups read-only. Compared with 45aa371, only three tracked test files changed outside the workflow. The concurrent init expectations in `tests/init_run.py:810-815,924-931` and the scratch layout in `tests/native_helpers/cases.py:790` and its real-Lean golden do not change the findings. Keep those fixes.

The baseline measurements are from the earlier macOS arm64 review. The complete foreground log is `.raven/self-review/perf-45aa371/complete.log` and the per-command records are in `.raven/self-review/perf-45aa371/metrics.jsonl`. The measurement driver exited 0. Individual failures matter. Both IR argument runs exited 1 at line 153 (`args.log` and `argslinked.log` beside the complete log). The seed probe exited 2 (`seed.log`). Timings below describe that baseline, never predicted savings. Process counts are observed lower bounds and RSS is peak individual process memory. All other findings rely on the cited code unless stated. Triage ran no product suites.

Package work used the write paths below. The package instructions kept changes
small, required failing regressions and recorded intended behavior changes.
Integration rebuilt this checkout's CLI and used private tool homes under
`.raven`. Native checks ran on macOS arm64. Linux amd64 and arm64 are
compilation targets for this review.

Integration owns README, this ledger, the task wiring, and the shared CLI
expectations and audit mutation anchors. The legacy downstream command
`raven lean bindings FILE ODIN_PACKAGE` now reports the migration and exits 2.
Use `raven lean bindings FILE` for regeneration and provide the package
operand to `raven lean build FILE ODIN_PACKAGE` or
`raven lean run FILE ODIN_PACKAGE` for native builds.

## Triage verification

Complete log in `impl-plans/raven-self-review.md` under this heading. The foreground ledger check (`mise exec -- python -B -`) exited 0 with empty stderr. Complete stdout follows.

```text
ebbf1cc | 56/56 reports | 8 ready packages | 46 exclusive paths | 94 source references in range | no listed project names or paths | only plan added to existing workflow edits
```

## Package review measurements

| Check | Before | After | Complete review logs |
| --- | --- | --- | --- |
| Paired Lean bindings checks, median | 8.058 s and two audits | 3.943 s and one audit | `.raven/self-review/p3-fix-review-revision/benchmark.log`, exit 0 |
| Ready Veil install with a 1.5 s reader, median | 1.5402 s | 0.0331 s | `.raven/self-review/p1-fix.f5Zfyj3B/ready-benchmark.log`, exit 0 |
| IR worker rebuilds after test-only edits | 5 | 0 | `.raven/self-review/p4-revision/perf-baseline.log` and `perf-fixed.log`, exit 0 for both |
| Replaced decoders on repeated bulk generation | 12 of 12 | 0 of 12 | `.raven/self-review/p4-revision/perf-baseline.log` and `perf-fixed.log`, exit 0 for both |

## Integration verification

The foreground command logs are under
`.raven/self-review/integration-eylegf8g/`. The Veil, Quint and Elan fixtures
used private tool homes. The private Veil cache used a 50 GB cap during the
combined run. The Veil CLI suite exercised cache limits and cleanup with
its own fixtures. The final worktree and skill checks are in
`final-worktree.log`.

The initial adversarial CLI run exited 1 at Q07 because its expectation
still accepted a second `quint check` operand. The corrected fixture requires
exit 2 with zero Quint calls. The Lean fixtures preserve exact calls and
failure statuses. They also require both generated ABI artifacts to be
absent after failed C generation or audit. The M15 and M16 edits target
the current theorem-count and audit-problem checks.

The initial direct-output run exited 1 at D7 because the historical fixture
expected an old worker to survive a change to its embedded IR sources. D7
keeps the inode and timestamp assertion with identical archived sources,
checks that updated sources rebuild the worker, verifies the new source
label and checks reuse afterward. The rerun passed all 15 direct-output
cases and rejected all seven source mutants.

The integrated seed probe used the pinned Rust simulator through
`raven verify` in a private project. With no configured seed, simulation
used 12345 and refutation used 42. With seed 777, both used 777. Both
verification commands exited 0.

The completed checks below ran in the foreground. The CLI, IR worker and
replay consumers compiled for Darwin arm64, Linux amd64 and Linux arm64.
Linux coverage is compilation only. Both extraction freshness gates passed
before any scratch regeneration.

| Check | Exit | Complete log in the directory above |
| --- | ---: | --- |
| `mise run build:cli` | 0 | `build-cli.log` |
| `bin/raven veil install --check with private tool homes` | 0 | `private-tools.log` |
| `bin/raven quint --help and bin/raven-quint --help` | 0 | `quint-usage.log` |
| `Compare mirrored and embedded skill bytes` | 0 | `skill-parity.log` |
| `Verify 30 historical snapshot links` | 0 | `historical-links.log` |
| `Inspect generated object formats with file` | 0 | `target-objects.log` |
| `mise run verify:packages` | 0 | `verify-packages.log` |
| `bin/raven-ir check examples/gate_controller` | 0 | `gate-check.log` |
| `bin/raven-ir obligations examples/gate_controller` | 0 | `gate-obligations.log` |
| `bin/raven-ir check-quint examples/gate_controller specs/extracted/gate_controller.qnt` | 0 | `gate-check-quint.log` |
| `bin/raven-ir check-lean examples/gate_controller proofs/extracted/GateController.lean` | 0 | `gate-check-lean.log` |
| `python -B tests/adversarial/cli/run.py (initial attempt)` | 1 | `adversarial-cli.log` |
| `python -B tests/test_phase_selection.py` | 0 | `phase-selection.log` |
| `RAVEN_CLI_TEST_SLOW=1 mise run test:cli` | 0 | `test-cli.log` |
| `mise run test:ir` | 0 | `test-ir.log` |
| `mise run test:ir-allocation` | 0 | `test-ir-allocation.log` |
| `python -B tests/adv_stage11.py` | 0 | `advanced-stage11.log` |
| `mise run test:native-helpers` | 0 | `test-native-helpers.log` |
| `python -I -B tests/native_helpers/run.py --only '^paths/' (umask 022)` | 0 | `paths-022.log` |
| `python -I -B tests/native_helpers/run.py --only '^paths/' (umask 077)` | 0 | `paths-077.log` |
| `mise run test:direct-output (initial attempt)` | 1 | `test-direct-output.log` |
| `python -B tests/adversarial/advanced/run.py` | 0 | `test-layout-induction.log` |
| `python -B tests/adversarial/itf/run.py` | 0 | `adversarial-itf.log` |
| `python -B tests/adversarial/lean/run.py` | 0 | `adversarial-lean.log` |
| `mise run test:veil` | 0 | `test-veil.log` |
| `mise run test:project-verify` | 0 | `test-project-verify.log` |
| `mise run test:itf` | 0 | `test-itf.log` |
| `mise run test:quint` | 0 | `test-quint.log` |
| `mise run test:lean` | 0 | `test-lean.log` |
| `mise run test:contract` | 0 | `test-contract.log` |
| `mise run test:extract` | 0 | `test-extract.log` |
| `mise run test:extract-lean` | 0 | `test-extract-lean.log` |
| `mise run test:examples` | 0 | `test-examples.log` |
| `mise run test:advanced-quint` | 0 | `test-advanced-quint.log` |
| `mise run test:direct-output` | 0 | `test-direct-output-integrated.log` |
| `bin/raven builds run -- python -B .raven/self-review/integration-eylegf8g/seed.py` | 0 | `real-project-seeds.log` |
| `python -B tests/adversarial/cli/run.py` | 0 | `adversarial-cli-integrated.log` |
| `STAGE7_PHASES=unit python -B tests/stage7_extract_quint.py` | 0 | `stage7-selected-unit.log` |
| `python -B tests/stage8_extract_lean.py unit` | 0 | `stage8-selected-unit.log` |
| `python -B tests/stage9_examples.py skills` | 0 | `stage9-selected-skills.log` |
| `mise run verify:layout-induction` | 0 | `verify-layout-induction.log` |
| `python -B tests/adversarial/bridge/run.py` | 0 | `adversarial-bridge.log` |
| `python -B .raven/self-review/integration-eylegf8g/targets.py darwin_arm64 .raven/self-review/integration-eylegf8g -o:none` | 0 | `darwin_arm64.log` |
| `python -B .raven/self-review/integration-eylegf8g/targets.py linux_amd64 .raven/self-review/integration-eylegf8g -o:none` | 0 | `linux_amd64.log` |
| `python -B .raven/self-review/integration-eylegf8g/targets.py linux_arm64 .raven/self-review/integration-eylegf8g -o:none` | 0 | `linux_arm64.log` |
| `bin/raven builds run -- python -B .raven/self-review/integration-eylegf8g/local_ir.py (initial attempt)` | 1 | `local-ir-and-seed-mutant.log` |
| `mise run test:advanced-lean` | 0 | `test-advanced-lean.log` |
| `bin/raven builds run -- python -B .raven/self-review/integration-eylegf8g/local_ir.py` | 0 | `local-ir-and-seed-mutant-isolated.log` |
| `mise run verify:init` | 0 | `verify-init.log` |

The local IR probe initially inherited the user's output policy. Its
rerun used a private configuration directory, passed with unmodified
sources and rejected the seed-independent source mutant. Both permission
mask runs matched all 478 path cases. The native-helper suite rejected
all 18 source mutants and project verification rejected all eight.
All skills agreed byte for byte and all 30 historical links resolved.

## Final review revisions

| Finding | Implemented change | Regression |
| --- | --- | --- |
| final-01 | The CLI matches direct Quint imports to discovered files by device and inode. The plan includes the matching freshness part or unresolved finding. | P20 selects only the consumer, exercises a directory symlink and alternate casing on the case-insensitive checkout, and checks clean, stale, missing and renewed sources with the real Rust simulator. |
| final-02 | The IR worker resolves and compares all output destinations before staging native vectors. | Both backends and entry points reject direct overlaps, file and directory aliases, and alternate casing where applicable. The test checks existing bytes and verifies that missing outputs stay absent. |
| final-03 | The worker cancels parent traversals through ordinary directories. IR loading follows the filesystem when a traversal depends on a symlink. | Relative and absolute traversal operands produce the same label as the direct path. Both backends pass discovery and renewal, and an explicit check detects retargeting when the traversal depends on a link. Older affected headers can be renewed by explicit extraction from the root. |
| final-04 | Shared managed-simulation assertions run with and without a consumer. | Both forms cover success, failure retention, `RAVEN_KEEP_TEST_SCRATCH` and `RAVEN_QUINT_KEEP_ALL`. |

The revision logs are in `.raven/self-review/integration-revision-bgx_weg4/`.
The baseline consumer completed stale simulation with exit 0, which made the
new P20 driver exit 1. The revised CLI passed P20, including the invariant
violation after renewal. The baseline extraction driver exited 1 against
the traversal and overlapping-output tests. The revised wrapper and worker
passed all ten extraction I/O tests. A private mutant returned 77 after a
successful plain managed simulation. The restored driver exited 1 against
that mutant and passed with the integrated CLI.

The CLI, IR worker and replay consumers compiled for Darwin arm64,
Linux amd64 and Linux arm64 with `-o:none`. The artifact check verified
380 Mach-O arm64, 376 ELF amd64 and 373 ELF arm64 objects. Native
execution took place on macOS arm64.

The rerun index `completed-checks.json` records the commands, terminal exit
statuses and paths to all 51 complete logs. The CLI, IR, package boundaries,
project verification, Veil, replay, Lean ABI, both extraction backends,
examples and initialization suites all exited 0. Project verification
rejected all eight source mutants. The native-helper suite rejected all
18 source mutants, and the direct-output suite rejected all seven.
The three expected exit-1 results are recorded in `baseline-extraction.log`,
`stale-import-baseline.log` and `plain-managed-mutant.log`.
`artifact-review.log` records the target formats, byte-identical skill
mirrors and 30 verified historical links.

### Follow-up review

| Finding | Implemented change | Regression |
| --- | --- | --- |
| final-05 | The CLI normalizes direct imports using Quint's path rules, matches by filesystem identity, and gives formal discovery the resolved inputs (`cli/verify_sources.odin:214`, `formal/discover.odin:368`). | P20 covers a leading slash and a parent traversal through a directory symlink. The original binary simulated stale code. The revised CLI blocks it and the Rust simulator rejects the changed behavior after renewal. |
| final-06 | A decoder manifest resolves its spec and direct imports by filesystem identity using the same lexical paths Quint opens. Codegen still receives the manifest's original spec operand (`cli/verify_sources.odin:223`, `formal/discover.odin:661`). | P21 selects only the manifest or a dependent checked-in trace. A directory alias, alternate casing and a traversal through a symlink all retain stale and unresolved prerequisites. |
| final-07 | Proofs and definitions require freshness for the Lean extractions they import directly (`formal/discover.odin:529`). | P22 covers clean, stale, missing and renewed inputs. An unrelated proof passes while the stale consumers are blocked. Lean rejects the original theorem after renewal. |
| final-08 | The worker compares missing destination names in a private directory on the destination filesystem before publishing vectors (`ir/cmd/main.odin:465`). | Both backends and entry points reject equivalent composed and decomposed names and publish all three artifacts for distinct names. |
| final-09 | Ordinary in-tree sources load through their resolved checkout-relative spelling. Symlink provenance still follows the chosen link after retargeting (`ir/cmd/main.odin:301`). | Both backends and entry points cover checkout re-entry and alternate directory and file casing, check freshness, and exercise discovery and renewal. |

The follow-up logs are in `.raven/self-review/integration-final.pZtESIMt/`.
The previous binary reproduced the stale passes for P20, P21 and P22
(`previous-reviews.log`, exit 1 for the regression driver). It also overwrote
expectations for Unicode-equivalent names and retained noncanonical source
labels (`extraction-previous.log`, exit 1). A probe with pinned Quint confirmed
lexical joining of imports and normalization of the entry spec
(`quint-entry-semantics.log`, exit 0).

The revised CLI passed P20–P22 (`candidate-reviews.log`, exit 0). P21
also passed on the final build with an operand whose raw filesystem path
and Quint-normalized path reach different specifications
(`manifest-final.log`, exit 0). The IR suite passed all eleven extraction I/O
tests, including the native source mutant and both symlink retargeting
checks (`test-ir.log`, exit 0). The project suite rejected all eight
mutants and the serial rerun on the final build did so again
(`test-project-verify.log`, `project-final.log`, both exit 0).
The final schedule check covered 212 reachable states, and its native
replay checked 200 Rust traces (`schedule-final.log`, `schedule-replay-final.log`,
both exit 0). The CLI and direct-output suites
passed, including managed simulation and all seven direct-output mutants
(`test-cli.log`, `test-direct-output.log`, both exit 0).

The native-helper suite passed 857 golden cases and 4,540 live comparisons
and rejected all 18 mutants (`test-native-helpers.log`, exit 0).
Both permission masks passed all 478 path goldens (`paths-022.log`,
`paths-077.log`, both exit 0).

Veil passed the 38 CLI cases and the real-engine controls, including a
damaged checker and cache recovery (`test-veil.log`, exit 0). The Quint and
Lean extraction suites and the examples kept their native replay and
named-theorem rejections (`test-extract.log`, `test-extract-lean.log`, and
`test-examples.log`, each exit 0). The CLI build, package-boundary checks,
and final Quint and Lean freshness gates each exited 0
(`build-cli-final.log`, `verify-packages-final.log`,
`gate-check-quint-final.log`, and `gate-check-lean-final.log`).

The target builds produced 381 Darwin arm64 Mach-O, 376 Linux amd64 ELF
and 373 Linux arm64 ELF objects. The target logs are `darwin_arm64.log`,
`linux_amd64.log` and `linux_arm64.log`, each exit 0.
`compiled-artifacts-and-skills.log` confirms the object formats and
byte-identical skill mirrors (exit 0). Native execution was on macOS arm64.
`historical-links-verified.log` confirms all 30 source references and their
snapshot link (exit 0).

`completed-checks.json` records the foreground commands, terminal exit
statuses and full log paths, including the baseline reproductions and
corrected check attempts.

## Reviewed packages

### P6 · Simulation consumers and Quint arguments

Status — integrated. Simulation uses the synchronous trace consumer and checks
ownership and inventory in verified managed runs. Quint check rejects surplus
operands before invoking Quint.

Write paths — `cli/quint.odin`, `tests/trace_consumer.py`, `tests/simulate_managed.py`, `docs/migration/custom-replay.md`.

| Reports | Evidence | Decision |
| --- | --- | --- |
| callers-06 | `cli/quint.odin:123-138,228-251,288-312,330-351`. Simulation returns before consumer execution. Six caller setups parse the announcement. Owner checks require an immediate output child. | Add `simulate --after-simulate PROGRAM [ARG...]` with the existing positional operands. Validate owner and exact inventory in direct, linked and managed runs. Pass absolute RAVEN_TRACE_DIR, preserve the announcement, propagate failure and retain evidence. |
| quality-04 (Quint) | `cli/quint.odin:139-150,210-218`. Check ignores extra specs. | Reject surplus check operands before execution. Keep test consumer arguments and the existing simulation compatibility control. |

Checks — Check direct, linked and managed runs, spaced arguments, missing program, replaced or incomplete inventory, child failure and retained evidence. A second check operand must exit 2 before Quint starts.

- `mise exec -- python -B tests/trace_consumer.py`
- `mise exec -- python -B tests/simulate_managed.py`
- `mise exec -- python -B tests/retention_faults.py`

### P7 · Direct replay ownership

Status — integrated. Both direct replay APIs use private callback scratch and
preserve caller rows, paths and returned diagnostics.

Write paths — `quint-odin/driver.odin`, `quint-odin/contract.odin`, `quint-odin/driver_test.odin`, `docs/migration/replay-ownership.md`.

| Reports | Evidence | Decision |
| --- | --- | --- |
| quality-02 | `quint-odin/driver.odin:200-205,244-256,281-290`, `quint-odin/contract.odin:52-59,125-155`. Both direct APIs free caller scratch before later rows or failure path copying. | Install private step scratch, release only owned allocations and keep failure details valid after return. |

Checks — Stage 2 runs the Odin tests with bad memory fatal. Exercise both direct APIs with multiple rows and callback failure, caller sentinels and copied failure details. Preserve all three contract mutant pair sets.

- `mise exec -- python -B tests/stage2_itf.py`
- `mise exec -- python -B tests/java_free.py python -B tests/stage5_contract.py`

### P3 · Lean bindings and audit

Status — integrated. One audit validates theorems and export types against the
captured source used for C generation. Shared CLI fixtures check one audit and
keep the artifact-publication failure controls.

Write paths — `cli/lean.odin`, `cli/audit.odin`, `cli/bindings.odin`, `tests/stage4_lean_abi.py`, `tests/lean_run.py`, `docs/migration/lean-drivers.md`.

| Reports | Evidence | Decision |
| --- | --- | --- |
| quality-03, performance-01 | `cli/lean.odin:475-493,562-580`, `cli/audit.odin:32-82,126-170`, `lean-odin/Audit.lean:133-141`. Two audits reread the file before C generation rereads it. The pinned check took 13.48 s, exit 0. Both audits compute both result sets. | Capture one source for bindings, build and run with the original module identity. Validate both results from one isolated audit before generating C from the same bytes. Keep warnings fatal, kernel replay, theorem counts, axiom checks and independent C ABI comparison. |
| quality-04 (Lean) | `cli/lean.odin:298-326,496-514`. Trailing `--check` misses the guard and allows publication. | Reject misplaced switches and surplus operands before writes or tools. Preserve documented forms. |

Checks — Count one audit, compare bindings check times, interpose a same-signature edit and verify module identity, stale detection and negative ABI and axiom cases. Misplaced --check must exit 2 with no tools or writes.

- `mise exec -- python -B tests/stage4_lean_abi.py`
- `mise exec -- python -B tests/lean_run.py`

### P2 · Project prerequisites and seed forwarding

Status — integrated. Consumer selections follow discovered direct freshness
prerequisites. Java backend warm-ups run independently and an explicit model
seed flows to refutation.

Write paths — `formal/discover.odin`, `formal/replay.odin`, `formal/formal_test.odin`, `formal/veil_test.odin`, `cli/verify_steps.odin`, `tests/project_verify.py`, `docs/migration/raven-verify.md`.

| Reports | Evidence | Decision |
| --- | --- | --- |
| callers-13 (direct inputs) | `formal/discover.odin:645-652,706-720,837-855`, `formal/replay.odin:241-252`. Vectors depend on extraction. Replay builds have no decoder edge. | Use the existing selection closure for known local inputs. Connect replay builds to their own decoder manifests and local bindings, and model consumers to directly identified generated inputs. Keep unrelated siblings independent. |
| quality-14 | `formal/discover.odin:742-775`, `cli/verify_steps.odin:80-86`. Every Java backend requires a TLC warm-up. | Give each requested backend its own prerequisite and failure scope. |
| hardcode-05 (project) | `formal/discover.odin:342-351,467-470`, `cli/verify_steps.odin:114-117,146-149`. Completing simulation defaults loses seed presence. Refute omits it. | Preserve seed presence before filling defaults. Forward only an explicit project seed to refute. Omitted seeds must remain 42 for refute and 12345 for simulation. |

Checks — Extend these cases for consumer-only selections, stale and renewed inputs, independent siblings, mixed Java backends with one failing, and recorded refute and simulation argv with and without seed 777.

- `mise exec -- odin test formal -vet -o:none -out:.raven/p2-formal -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`
- `mise exec -- python -B tests/java_free.py python -B tests/project_verify.py cases P2 P6 P7 P18 P19 M4`

### P4 · IR worker placement and decoder generation

Status — integrated. Warm IR workers validate writer destinations and skip
advanced test sources in the worker fingerprint. Decoder generation honors
the configured Quint executable and preserves identical regular files.

Write paths — `cli/ir.odin`, `cli/ir_link_darwin.odin`, `cli/ir_link_posix.odin`, `cli/util.odin`, `cli/codegen.odin`, `cli/publish_posix.odin`, `tests/cli/main.odin`, `tests/ir_arguments.py`, `tests/placement_cli.py`, `docs/migration/raven-native.md`.

| Reports | Evidence | Decision |
| --- | --- | --- |
| quality-09 | `cli/ir.odin:158-186,279-281`, `cli/output.odin:40-51,168-191`, `tests/ir_arguments.py:138-159`. Writer returned 0 in both failing fixtures. | Validate managed destinations including native prefixes before launch, even on a hit. Retain read-only conflict tolerance. |
| hardcode-04, performance-13 | `cli/ir.odin:58-94`, `cli/util.odin:286-306`. Only Darwin includes linked files. Editing only an advanced test changed 0.035 s to 0.725 s, exit 0. | Check linked regular files on both POSIX targets. Skip only ir/adv_tests in the worker fingerprint. Keep compiler, flags and production content invalidation. Linux execution remains unmeasured. |
| hardcode-07, performance-12 | `cli/codegen.odin:428-435,493-510`, `cli/spawn_posix.odin:11-20`, `cli/publish_posix.odin:123-169`. The literal Quint uses PATH. Two bulk runs reported 12 current files each, exit 0, yet replaced all 12. | Honor the configured tool. Avoid replacing identical regular files after destination validation. Keep staging, permissions, link handling and diagnostics. |
| quality-15 (vectors) | `tests/ir_arguments.py:64-87`, `ir/vectors_quint.odin:95-106,232-247`. The first integer sample is from the edge pool. | Keep the edge assertion and independently check an RNG-dependent value for repeated and distinct seeds. |

Checks — Run IR arguments with local and linked output. Check conflicting output and native prefixes, read-only hits, changed link targets, test-only edits, compiler invalidation and seed-sensitive vectors. Compare worker build counts and decoder inode changes on two identical bulk runs. Test conflicting PATH and configured Quint.

- `mise exec -- python -B tests/ir_arguments.py`
- `mise exec -- odin run tests/cli -out:.raven/p4-cli`
- `mise exec -- python -B tests/placement_cli.py`
- `mise exec -- python -I -B tests/native_helpers/run.py --only '^codegen/'`
- `mise exec -- python -I -B tests/native_helpers/run.py --mutants`

### P1 · Refute controls and Veil maintenance

Status — integrated. Refutation accepts three simulator controls. Veil ready
installs share the existing lock, and cache inspection errors surface during
maintenance.

Write paths — `cli/check.odin`, `formal/engine.odin`, `cli/veil.odin`, `cli/veil_cache.odin`, `tests/veil_cli.py`, `docs/migration/raven-veil.md`.

| Reports | Evidence | Decision |
| --- | --- | --- |
| callers-05, hardcode-05 (CLI) | `formal/engine.odin:108-138`, `cli/check.odin:9-13,297-316`. Seed 777 was rejected. Callers vary seed and search depth. | Accept validated `--seed`, `--sim-samples` and `--sim-steps`. Keep defaults 42, 20000 and 60 and exhaustive fallback. Keep `--max-steps` reserved for verification. |
| callers-12, performance-15 (ready install) | `cli/veil.odin:377-381,416-449,510-534`, `cli/veil_posix.odin:35-44`. Ready install took 1.83 s with a 1.5 s reader versus 0.40–0.54 s alone, exit 0. Blocking flock and child waits have no deadline. | Check readiness under the existing shared lock. If repair is needed, release it and repeat the check under the exclusive lock before changing anything. Keep cleanup exclusive and preserve inheritance and marker checks. |
| quality-11 | `cli/veil_cache.odin:32-35,139-182`, `cli/veil.odin:465-478`. An unreadable directory looks empty to prune. | Fail explicit cleanup with path and OS error. Warn on automatic maintenance failures. Preserve absent optional directories and link safety. |
| quality-15 (Veil) | `tests/veil_cli.py:1033-1047` accepts unmatched names. | Validate the entire selection before setup and require execution. |

Checks — Check defaults, seed 777, custom counts, invalid options, simulator and exhaustive outcomes, missing verdicts and mixed invalid selectors. Time a ready install with and without a 1.5 s reader. Verify exclusive repair rechecks, cleanup exclusion and unreadable nested caches.

- `mise exec -- python -B tests/veil_cli.py`
- `mise exec -- odin test formal -vet -o:none -out:.raven/p1-formal -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`

### P5 · Extraction metadata and writes

Status — integrated. The shared parser normalizes bounds, and the worker
records portable source labels and checks output publication. The extraction
I/O regression runs in the aggregate and IR tasks.

Write paths — `ir/args/args.odin`, `ir/cmd/main.odin`, `tests/ir_extraction_io.py`, `docs/migration/ir-extraction.md`.

| Reports | Evidence | Decision |
| --- | --- | --- |
| quality-01 | `formal/scan.odin:413-420`, `formal/discover.odin:702-704`, `ir/args/args.odin:28-35`, `ir/emit_quint.odin:41-58,2111-2116,2244`. All occurrences are printed but only the first fills an unset bound. | Normalize in the shared parser. Collapse equal values and reject conflicts naming the procedure and both limits. |
| hardcode-06 | `ir/cmd/main.odin:250,273-302,315`, `formal/discover.odin:678-686`. Absolute labels survive and fail relative discovery. | Emit checkout-relative labels for in-tree sources on both backends. Preserve external provenance. |
| quality-13 | `ir/cmd/main.odin:93,330-338,395-401`, `cli/renew.odin:55-59`. Stdout results are ignored and destinations overwritten directly. | Check output counts, errors and closes. Stage regular files beside their targets, including both native outputs before either rename. Preserve existing bytes on staging failure. Do not introduce a multi-file recovery protocol. |

Checks — Use private fixtures for equal and conflicting bounds through both entry points, absolute and external paths, relocation, two renewals, freshness, failed sinks and a failed second stage of a native pair. Compare a source mutant against native behavior.

- `mise exec -- raven-ir check examples/gate_controller`
- `mise exec -- raven-ir obligations examples/gate_controller`
- `mise exec -- raven-ir check-quint examples/gate_controller specs/extracted/gate_controller.qnt`
- `mise exec -- raven-ir check-lean examples/gate_controller proofs/extracted/GateController.lean`
- `mise exec -- python -B tests/ir_extraction_io.py`
- `mise exec -- python -B tests/adv_stage11.py bounds mutants native`

### P8 · Test selection and portable fixtures

Status — integrated. Invalid phase selections fail before setup, native helper
goldens use a deterministic umask, and historical review links resolve to the
pinned snapshot. The phase-selection regression runs in the aggregate task.

Write paths — `tests/_port_extract_common.py`, `tests/test_phase_selection.py`, `tests/native_helpers/run.py`, `impl-plans/review.md`, `docs/migration/test-gates.md`.

| Reports | Evidence | Decision |
| --- | --- | --- |
| quality-15 (phases) | `tests/_port_extract_common.py:51-55`, `tests/stage9_examples.py:220-223`. Unknown phases select nothing. | Reject empty, unknown and mixed invalid selections in the shared stages 7–9 parser. Keep valid subsets and the full defaults. |
| hardcode-10 | `tests/native_helpers/run.py:94-146,191-193`, `tests/native_helpers/golden/paths.json:12-15`. Exact modes inherit the caller's mask. | Set a deterministic mask for fixture construction and subprocesses without racing threaded cases. Preserve exact comparisons. |
| hardcode-11 | `impl-plans/review.md:25-207`. Thirty local URLs include removed sources. | Replace local URLs with portable references to existing files or verified historical revisions. Preserve historical evidence. |

Checks — Exercise environment and argv errors including a valid name mixed with an unknown one, plus defaults. Launch the paths check with subprocess umask 0o022 and 0o077 and require identical nonzero case counts and passing comparisons. Resolve every replaced link locally or with git cat-file -e REV:PATH.

- `mise exec -- python -B tests/test_phase_selection.py`
- `mise exec -- env STAGE7_PHASES=unit python -B tests/stage7_extract_quint.py`
- `mise exec -- python -B tests/stage8_extract_lean.py unit`
- `mise exec -- python -B tests/stage9_examples.py skills`
- `mise exec -- python -I -B tests/native_helpers/run.py --only '^paths/'`

## Deferred from the original packages

Status — later. These items remain open. Keep them outside the current write scopes.

| Reports | Evidence | Reason and next decision |
| --- | --- | --- |
| callers-03, quality-08, hardcode-01, performance-04 | `cli/check.odin:108-142`, `cli/util.odin:340-363`, `cli/verify_run_posix.odin:158-160,262-269`. The 460-line check took 35.84 s and 1222.81 MiB, exit 0, with just engine and verdict. The tick rescans cache entries. | A common deadline across standalone and project children, progress and cache polling needs a separate design for cancellation, child reaping and partial results. |
| callers-02, hardcode-03, performance-05 | `cli/verify.odin:287-315`, `cli/check.odin:13,199,297-303`. Each invocation admits up to four parts by default. Shared locks impose no count and each refutation requests four simulator threads. Multiple callers maintain slot files. | Cross-checkout slots need an agreed scope, limit and lock order across installation and fallback. No new scheduler in this round. |
| quality-07, hardcode-02, callers-12 (waits) | `cli/veil.odin:377-381,416-449,510-534`, `cli/veil_posix.odin:35-44`. Ready install took 1.83 s with a 1.5 s reader versus 0.40–0.54 s alone, exit 0. Blocking flock and child waits have no deadline. | The shared readiness change does not bound waits. Decide lock and tool deadlines separately with cancellation and no-verdict semantics. |
| callers-04 | `cli/check.odin:85-106,179-184,295-320`, `formal/verdict.odin:35-65`. The private directory is removed after a text verdict. Several callers rerun Quint for ITF. | Decide how to guarantee a replayable property-specific witness from both engines, including the missing-witness exit, before promising --out-itf. |
| quality-12 | `formal/quint_json.odin:37-38`, `formal/ir.odin:105-107`, `formal/defined.odin:806-808`. Depth over 256 and syntax errors collapse into the same failure. | Separating depth and syntax errors through both IR readers is independent of the simulator controls. Preserve the current depth limit. |
| callers-13 (indirect inputs) | `formal/discover.odin:645-652,706-720,837-855`, `formal/replay.odin:241-252`. Vectors depend on extraction. Replay builds have no decoder edge. | Defer transitive import and binding inference beyond existing direct relationships until dependency resolution and ambiguous ownership are specified. |
| performance-07 | `cli/verify_sources.odin:164-220`, `formal/discover.odin:880-905`, `formal/scan.odin:308-359`. Adding 396 files raised identical selected inventory from 0.011 s and 7.06 MiB to 0.513–0.517 s and 120.62 MiB, exit 0. | Treat scan allocation and parsing changes as a separate performance pass with matched inventories and whole-project validation. |
| hardcode-08, hardcode-09 | `tests/init_run.py:79-91`, `tests/project_verify.py:155-163`, `tests/_port_base_common.py:64-70`, `tests/veil_real.py:426-433,514-523`. Harnesses point back at the caller's Quint home or guess a single versioned child. | Separate evaluator home isolation and multi-platform installation discovery from the graph changes. Agree on exact-install versus parent callers and test private homes. |
| quality-06 | `cli/lean.odin:89-108,400-416` publishes only .olean. `lean-odin/Audit.lean:53-63` resolves split companions. | Split-module publication and removal of obsolete companions needs a separate ownership test across formats and processes. |
| quality-05 | `cli/ir.odin:185-210,279-305`. The stamp digests the shared path after rename. Another build can replace it before hashing or execution. | A staged digest alone leaves the launch race. Decide how to pin worker identity through launch without serializing all worker executions. |
| quality-10 | `cli/quint.odin:44-80`, `cli/shrink.odin:324,359-389`. Repeated probes launch a replaceable default path. | Choose a compatible default runner lifetime through all shrink probes. Protect the public path without broadening the consumer change. |
| performance-08, performance-09, performance-10, performance-14 | `mise.toml:46-69,193-215,260-268`, `tests/adv_stage14.py:105-136`, `tests/_port_advanced_common.py:186-225`, `tests/_port_extract_common.py:95-102`. Native parity took 6.33 s, one worker build 1.07 s and one compiler triplet 0.509 s, exit 0. The 46-test and 85-test groups repeat. | A separate aggregate design must prove identical coverage under phase filters, artifacts, modes and mutations before removing any launch. |

## Later decisions

| Reports | Status and decision needed |
| --- | --- |
| callers-01, callers-11, performance-02 | Deferred. `cli/verify.odin:207-282` removes successes and starts fresh. Two unchanged checks took 3.33 and 3.44 s with 22 observed processes each, exit 0. Decide retention, opt-in scope and trusted inputs for structured receipts. Require complete transitive inputs, tools, flags, revision and intact logs and artifacts. Missing or inconclusive evidence cannot pass. |
| performance-03, performance-06, callers-15 (preparation) | Deferred. `cli/verify_steps.odin:27-40,73-88,101-105` and `cli/lean.odin:157-200` isolate parts. Three audits of one import appeared in the five-part run, exit 0. Readiness also measures size before children revalidate. Decide immutable dependency ownership and installation lease duration before sharing across processes. |
| callers-07, callers-14 | Deferred. `formal/replay.odin:241-266` selects configuration zero and `cli/verify_run_posix.odin:174-193` fails nonzero exits. Decide stable corpus selectors and an explicit negative-case contract. Preserve existing defaults. A crash or unrelated failure must never satisfy a negative case. |
| callers-08, callers-09 | Deferred. `cli/run_dir_posix.odin:28-45`, `cli/build_paths.odin:66-108`, `cli/verify_steps.odin:73-79,111-135`. Decide which configuration and tool locations survive a private HOME, when downloads are allowed and how explicit evaluator overrides interact with shared storage. |
| callers-10 | Deferred. `mise.toml:146-153`, `cli/main.odin:125-156`. Installation already publishes a binary. Decide the supported pre-build entry point and source identity for vendored checkouts before promising a separate bootstrap interface. |

## Rejected scope

| Reports | Status and reason |
| --- | --- |
| callers-15 (one checker across models) | Rejected. `formal/engine.odin:117-138` and `cli/check.odin:132-140` already group properties of one model. There is no demonstrated way for one check to preserve different transitions and independent violation evidence. |
| performance-11 | Rejected for this round. `cli/renew.odin:119-140` is sequential. Separate command batches saved 0.57–1.09 s on six manifests. They did not test aliasing or ordered failures in bulk renewal. A second scheduler is disproportionate to the demonstrated benefit. |
| Duplicate proposals and resolved concerns | No extra local scheduler, cache exclusion rewrite or blanket recursion increase. `cli/verify.odin:287-315` already runs in parallel, `cli/check.odin:199-207` and `cli/veil.odin:513-548` exclude active readers from cleanup, and `cli/veil.odin:223-225` already sets 4096. The 460-line model completed with four states. Deeper inputs remain unproven. |
