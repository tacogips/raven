# Raven verification reuse measurements

The five changes follow the [reviewed design](../docs/migration/raven-cut.md).
The existing `test:verify-reuse` task and its dependency from `test` already
matched the design. The reuse decision rules, generated models and Lean
theorems are unchanged.

## Measurements

| Command or operation | Wall time | CPU time | One-minute load |
| --- | ---: | ---: | ---: |
| Bukko `tags.qnt`, `w_centered_members`, base binary | 3.03 s | 2.97 s | 24.43 |
| Bukko `tags.qnt`, same refutation, new binary | 1.71 s | 1.59 s | 23.99 |
| Emaki `pdf.qnt`, pack 100 ITF traces | 75 ms | Included below | 19.83 at start of the measurement |
| Emaki `pdf.qnt`, read, verify, unpack and decode the stored bundle | 20 ms | Included below | 19.83 at start of the measurement |
| Complete pack and restore probe including publication | 0.47 s | 0.09 s | 19.83 at start of the measurement |
| `mise run --jobs 2 test:verify-reuse`, including dependencies | 76.41 s | 145.17 s | 11.68 |

Both Bukko runs returned a 43-state simulator witness with seed 42. The Emaki
bundle went from 11,224,284 bytes to 301,529 bytes, a 37.2-fold reduction. The
restore interval covers reading and decoding the bundle in memory. The native
replay checks separately cover writing the files and running the replay.

Read-only `raven verify --list` showed that Emaki's `Keymap.lean` and
`Protocol.lean` and Gekko's `tests/file_sheet/Contract.lean` became eligible
for pass reuse. The base binary reported `Lean uses quoted identifier` for
all three, and the new binary reported `no stored pass for these inputs` in
the measurement store. This check did not create passes for those projects.

## Verification and remaining measurements

All 22 reuse acceptance cases passed. The fake mixed project retained two
products, restored both for its live replay, and ran no Quint model on either
unchanged run. Native replay and the Lean reuse proof passed, as did the focused
Odin build environment, refutation, job concurrency, and input identity checks.
The new or updated source controls M12–M16, project M9 and build N9 each
rejected their designated mutant. The source identity covered 809 exported
compiler inputs, including the compression and hash packages.

Whole-project wall times and unchanged-suite budgets remain open. The
independent gate owns the remaining repository tasks. Command logs with exit
statuses and load measurements are recorded in the workflow implementation
notes.
