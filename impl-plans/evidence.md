# Integration evidence

Measured on macOS arm64, 2026-12-14. These are separate runs during
integration. They do not establish a clean final CI run. All commands
listed in the tables exited 0. Re-run the relevant gates after edits.

## Generated projects

From the sibling ign-template repository, `ign template update odin-v1`
and `ign template check odin-v1` succeeded. The local template with
hash prefix `ebfea7daad62` was checked out into an empty temporary project
with PROJECT_NAME, GITHUB_REPOSITORY and HOMEBREW_TAP specified. After
`mise trust` and `mise install`, `mise run test` completed in 184.42 s.

* TLC generated 421 states, found 42 distinct states and emptied the queue.
  Quint replayed 10 ITF traces. The deliberate legacy counter failure was detected.
* Verified.lean passed the audit for 41 declarations including 35 theorems.
  The native executable passed 1,234 edge-value checks.
* The gate controller and the checked grid updates both extracted to
  typechecked Quint and compiled Lean. The Lean definition audits covered
  135 and 99 declarations respectively.
* Confirmed external storage for the executable, trace files, Quint models
  and both compiled Lean modules via the .raven symlink. The separate
  _apalache-out link resolved to the same checkout's output tree.
  In a separate migration exercise, two same-name projects retained
  distinct outputs across a move from the internal disk to the external SSD.

Use `mise run test:template` for the repeatable isolated version.

## Targeted gates

| Command | Result |
|---|---|
| `mise run test:cli` in a checkout with spaces and external storage | 10 unit tests plus 189 checks, 113 s |
| `RAVEN_CLI_TEST_SLOW=1 mise run test:cli` before the storage change | 194 checks including native Lean build, 264.25 s |
| `mise run test:helpers` | 426 Python helper regressions, 161.04 s |
| `mise exec -- python tests/stage3_quint_connect.py` | TLC found 42 counter states and 4,938 lease states. Replayed 30 counter traces and 60 lease traces |
| `mise exec -- python tests/stage4_lean_abi.py` | 1,234 native edge checks plus invalid ABI cases |
| `mise exec -- python tests/stage5_contract.py` | Three-way contract, TLC found 1,156 distinct states |
| `mise exec -- python tests/stage7_extract_quint.py` | 1,840 vector checks across 11 packages, 306 native gate traces |
| `mise exec -- python tests/stage8_extract_lean.py` | 1,840 Lean vectors. GateControllerProofs audit covered 129 declarations including 103 theorem declarations |
| `mise run test:self` | 48 commands, 553.63 s. See [kernel verification](self-kernel.md) |

The full-width gate uses bounded Apalache. TLC rejected its integer width.
Apalache detected the three re-extracted changes to opening thresholds,
fault latching and arming overflow. Native replay detected the same changes.
Their shortest failing prefixes remained 5, 7 and 7 states. The narrow lamp
model used TLC, which generated 105 states and exhausted 52 distinct states.
TLC also detected its re-extracted mutant.

The generated models share an IR evaluator. Independent properties, real
native execution and mutation tests provide separate checks. None of
these results imply unrestricted Odin support or compiler correctness.

## Additional regression checks

* `mise run test:advanced` finished in 296.11 seconds with all five stages
  passing. The external checkout's contract test passed in 209.94 seconds
  after setting Lean's compilation root for C output under .raven.
* The external path includes spaces. The ITF suite had split diagnostics
  at the first space. After matching the entire trace filename,
  `tests/adversarial/itf/run.py` passed 72 checks with zero defects and zero
  broken controls. The bridge suite passed including 65,628 ABI comparisons.
* `tests/advanced_quint/cases/assignment_order` exercises simultaneous
  bounds and arithmetic faults. Before the fix all three Quint groups
  failed. After evaluating the destination first all three passed.
  Lean also passed 24 vectors including 18 faults.
* The independent IR model, name allocator and linkage modules compiled
  with warnings as errors. Lean reported allowed axioms for all 38, 9 and
  40 explicit theorems respectively.

## Safety and fault behavior

For package 09, `fault_mid_borrow_safe_iff` states the exact domain of the
generated `fault_mid_borrow_no_fault` predicate. The index must be below 4,
the intermediate increment must fit UInt32, and the divisor must be
nonzero. The Lean proof compiled with warnings as errors and its axiom
report contained only propext and Quot.sound. Changing the divisor to
`d - 1` in the Odin package and re-extracting broke that theorem.

On this macOS arm64 host, a standalone integer division probe returned 500
for 1000 divided by 2 and terminated with SIGTRAP for division by zero.
The same outcomes occurred in package 09 with index 2 and the state
from vector 111. A passing negative test checks that a predicted fault
is observed. It does not establish that the fault is unreachable.
The native signal alone cannot identify the cause. Lean and Quint check
the precise fault constructor.

## Stateful replay

`RAVEN_UPDATE=1 mise exec -- python -u tests/stage9_examples.py replay`
exited 0. Both runners reported zero leaks and zero invalid frees.

| Package | Random traces | Reachability traces | Mutation and minimized state counts |
|---|---:|---:|---|
| tab_focus | 300 | 6 | Missing request epoch check 5 to 3, lost focus 5 to 5 |
| bounded_layout | 500 | 6 | Missing gaps 3 to 3 |

The witness checker reads the actual ITF states for six deliberately
violated properties. The native replay and independent invariants have
different purposes. The run above covers replay and reachability.

`mise run test:advanced-quint` passed 1,656 vectors including 556 expected
faults and detected six mutated implementations in 1,212.61 seconds.

## Integration follow-up

* A later `mise run test:template` completed the starter suite in 278.23
  seconds with external Raven and Apalache storage. The template comparison
  includes the production CLI, IR and bridge sources.
* `mise exec -- python tests/self/run.py --update-lock` passed 70 commands
  with the original 87 semantic theorems. All five kernel mutants and eight
  semantic mutants were detected. See [the model](self-semantics.md) for
  the subsequent strengthening of the naming proof.
* `mise exec -- python tests/stage9_examples.py mutants skills` passed.
  The three re-extractions broke stale_completion_is_noop,
  close_updates_focus_safely and need_toNat respectively. The two directories
  of agent skills matched byte for byte.

## Review regressions

* The strengthened self suite ran 72 commands. Lean evaluated 2,304
  kernel guards and checked 90 model theorems. Five changed production
  kernels and nine changed Lean models each failed at the expected proof.
  All 23 checks in `tests/adversarial/self/run.py --jobs 2` passed. The
  rollback and short-circuit implementation mutations require the Odin
  tests alongside the semantic correspondence checks.
* The parity run checked 1,305 Lean and 1,269 Quint vectors. For each
  backend, 254 calls trapped and 121 faults were model-only. Native
  in-domain values matched 930 Lean and 894 Quint calls. All eight source
  mutants were detected. This run predates the stricter tamper diagnostics
  and the later slice writeback fix. The [verification time follow-up](raven-time.md)
  checked the same 2,574 vectors in the ordinary runner, rejected five tampered
  expectations and verified all eight source anchors. The standalone parity
  driver took 140 seconds on the loaded measurement machine.
* The isolated `borrow_effects` regression compared 312 vectors including
  28 faults per backend. Reading the old parameter after a slice update
  failed six Quint groups before the frame lookup fix. Both backends now
  pass this fixture. The native review fixtures ran at both optimization
  levels.
* The starter generated after the frame fix passed with external output,
  ten replays and definition audits. The comparison now includes Lean
  sources as well as the Odin and Python tools.

## Integrated verification

* `mise run test:self` passed all 72 commands in 299.70 seconds with the
  production source and proof lock checked in read-only mode. The
  [adversarial report](fable-self.md) maps the seven original findings
  to their regression tests.
* `mise run test:backends` matched all 40 core outputs and exercised
  three native regressions at each of two optimization levels.
  `mise run test:advanced` passed stages 10 through 14 with 85 Odin
  tests at each stage.
* The independent backend audit compared 207 calls with native Odin.
  Both generated targets caught a seeded result mutation and rejected
  four unsupported packages with the expected diagnostics. The extra
  slice and pointer fixture passed 20 calls including four bounds faults.
* Quint enumerated 3,200 layout paths and their prefixes. Apalache
  checked tab focus through four actions and the gap regression through
  two. It rejected the three re-extracted mutants on
  `stale_completion_ignored`, `focus_total` and `no_underflow`.
* `mise run verify:layout-induction` passed in 57.44 seconds. At
  width 700, height 600 and gap 300, the initial layout and each
  inspector toggle establish the same safe layout. The inductive check
  makes no claim about arbitrary sequences of other actions.
  Actionlint 1.7.12 accepted the workflow containing this gate.

## Final targeted runs

The [independent backend audit](backend-audit.md) ran in one invocation
with 16 packages and 1,115 calls. The cases comprised 933 native value
results, 105 native traps and 77 model-only expectations.
Lean handled all calls. Quint rejected the 55 unbounded calls as a package
and evaluated the remaining 1,060, including two required bound failures.
Four further packages were rejected by both targets before evaluation.
All 12 source mutations were detected, with 23 target-specific failures.
Returning zero for `div_i8(5, 0)` failed both comparisons. Swapping two
faulting operands changed the first fault from Index_OOB to Div_By_Zero,
and reordering the local assignment had the opposite effect.

The earlier `mise run test:adversarial` on an external checkout passed
in 2,352.99 seconds. Its backend suite had 859 calls at that point.
The CLI, ITF, bridge, frontend, core Quint and core Lean suites reported
220, 72, 29, 45, 70 and 71 passes respectively. The self suite reported
23 successful probes and controls. The additional backend cases above
were checked after this snapshot.

The path-with-spaces regression initially rejected a valid diagnostic
because the filename pattern stopped at whitespace. After the correction,
`mise run test:advanced-lean` completed 3,084 vectors (896 expected
faults) and killed six mutants. `mise run test:helpers` passed 427
checks. The extended Quint suite ran 2,448 vectors (650 expected faults).
A parity rerun passed all 2,574 vectors and detected 26 tampered Lean
or native expectations and 16 tampered Quint expectations.

## External output migration and Quint runtime comparison

On the original checkout, a second `mise run builds:migrate` succeeded.
After migration `mise run verify` finished in 92.22 s and
`mise run verify:layout-induction` finished in 190.66 s. The latter
checked initialization and preservation of `gapStable` under `repeatToggle`.
Both `.raven` and `_apalache-out` resolved under the same per-checkout
directory in `~/.builds/raven`.

Quint 0.35.0 ran with Node 24.22.1 and Bun 1.4.4 on this Mac. Each
measurement used a single invocation of the same CLI entry point under
`/usr/bin/time -l`, while the integration suite was running. These are
compatibility checks with noisy timing data. The simulation used separate
random seeds. RSS is the maximum resident set size in MiB.

| Command after quint | Node user CPU s / RSS | Bun user CPU s / RSS |
| --- | ---: | ---: |
| typecheck specs/gate_controller_spec.qnt | 3.05 / 146 | 4.21 / 171 |
| test specs/bounded_layout_spec.qnt --match layoutExhaustiveTest | 4.56 / 165 | 6.02 / 182 |
| run specs/counter.qnt --invariant safe --max-steps 4 --max-samples 5 | 1.00 / 113 | 1.11 / 109 |

All six invocations succeeded. With Bun already installed,
`mise exec -- bun run --bun quint typecheck specs/counter.qnt` also passed.
Node remains the default. The Bun trial did not cover the full verification
pipeline or establish a consistent resource saving.

## Clean local integration run, 2026-12-14

On macOS arm64, a fresh checkout containing 877 input files in a path
with spaces passed `mise install` and `mise run test` (exit 0 in 5,557.4 s).
The run left every input hash unchanged. The only new file outside the
excluded build and cache directories was the ignored `cli/raven-boot`.
Both output symlinks resolved under the same checkout-specific build
directory. The local log and input hashes are in
`.raven/integrated-test.log` and `.raven/integrated-manifest.json`.

* Parity covered 2,574 vectors. Helper checks passed 427 of 427.
* Self-verification completed 72 commands. The kernel audit covered
  354 declarations including 313 theorems. All 23 adversarial self checks held.
* The snapshot included 10 backend cases with 859 calls. The expanded
  16-case suite passed separately with 1,115 calls, zero divergences
  and 23 mutant detections. See [backend audit](backend-audit.md).
* The production sources matched the snapshot after the run. Differences
  were confined to documentation, the expanded backend tests and a
  `/.ign/` ignore entry. These results describe local runs only.
