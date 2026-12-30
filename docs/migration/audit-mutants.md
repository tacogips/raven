# Restore the two native audit controls

## Failure reproduction

At `8d4aa88ec70a1338ae42e069729fad239a1d1de7`, run the following read-only
probe from the checkout root with `mise exec -- python -I -B -` on stdin.
It reproduces the occurrence check in `mutants.apply` before any write.

```python
import sys, pathlib
sys.path.insert(0, "tests/native_helpers")
import mutants
for name, _, edits, check in mutants.MUTANTS[14:16]:
    path, old, new = edits[0]
    s = pathlib.Path(path).read_text()
    print(name, check, repr(old), s.count(old))
for anchor in ['if text == "0" {return audit_fail(', 'return audit_fail(failure, joined)']:
    print(repr(anchor), s.count(anchor))
```

Complete design probe log in `docs/migration/audit-mutants.md#failure-reproduction`
(exit 0, empty stderr). The first two counts reproduce the failure.

```text
M15 audit/no-theorems 'if zero {return audit_fail(' 0
M16 audit/problems 'if json_truthy(problems) {' 0
'if text == "0" {return audit_fail(' 1
'return audit_fail(failure, joined)' 1
```

Since `356d697`, neither old condition exists. Each causes a separate
`ValueError` with `occurs 0 times`. The runner reports `FAIL … not built`
before invoking Odin. A missing target gives no evidence about the oracle.

## Invariants and ownership

The reference helper at `32b596f` checks problems before theorem count,
requires theorems only for axioms and writes exports only after a successful
audit. Preserve the stricter native schema introduced by `356d697`.
`lean-odin/Audit.lean` produces counts and an array of diagnostic strings.
`cli/lean.odin` dispatches to `cli/audit.odin`, which owns result validation,
diagnostics, scratch cleanup and publication. The command arena and all
package imports stay unchanged.

* Require an object and a present list of problems. For a nonempty list,
  `join_problems` validates every element as a string before the shared
  failure return. Even a list containing one empty string is nonempty.
* Axioms require a nonnegative integer theorem count and reject zero.
  Floating zero has its own no-theorems diagnostic before integer validation.
  Definitions ignore theorem count. Both successes require a nonnegative
  integer declaration count. Exports require a list and use neither count.
  Keep the existing order of checks and error precedence.

Only the two replacement pairs in `tests/native_helpers/mutants.py` change
after design review. Each targets the scratch copy of `cli/audit.odin`.

| Control | Replace exactly once | With | Existing oracle |
| --- | --- | --- | --- |
| M15 | `if text == "0" {return audit_fail(` | `if false && text == "0" {return audit_fail(` | `audit/no-theorems` |
| M16 | `return audit_fail(failure, joined)` | `if false {return audit_fail(failure, joined)}` | `audit/problems` |

M15 allows validated integer zero to reach normal success formatting.
M16 falls through to the selected mode after validating the list. Disabling
the length check would also skip validation of mixed lists. Returning success
early would skip count checks and export publication. Neither is acceptable.

The Python driver owns independent source copies and binaries for the
lifetime of its temporary directory. Preserve all 18 entries, identifiers,
descriptions, named checks, partial-write handling, unchanged baseline,
exactly-once enforcement and build, survivor and comparison diagnostics.
Keep production sources, proofs, fixtures, golden records, overrides,
runner options and gates untouched. This design adds no exemption.

## Focused acceptance probes for implementation

Use mise Python 3.13 with isolated imports as above and import the sibling
`run` driver. Use a fresh temporary directory under `.raven` and the same
private default HOME as configured storage. Run in the foreground.

1. Before editing, call `mutants.context_for(run, scratch, name, edits)`
   separately for the two original entries. Require the two specific
   occurrence errors above. After editing, repeat the count probe (all
   four counts must be one). In fresh copies ensure a missing or duplicated
   target still raises `ValueError` with count 0 or 2.
2. Build unchanged first with an empty edit list, then each mutant alone
   via `context_for`. Require one changed site per mutant and exit 0 from
   each `build_raven` invocation (`odin build` with `-o:none` for execution).
   Use `run.all_golden_cases()` indexed by ID, `run.load_golden()`,
   `run.run_one(context, item, True)` and `run.compare`. Require all
   unchanged audit records to match, including file effects and existing
   N2 expectations. Inspect actual records for these two cases.

| Case | Unchanged exit 1, empty stdout, exact stderr | M15 | M16 |
| --- | --- | --- | --- |
| `audit/no-theorems` | `audit: Input.lean declares no theorems; nothing is proved\n` | success with 0 | unchanged |
| `audit/problems` | `audit: axiom audit failed:\n  t depends on sorryAx\n  x is a custom axiom é\n` | unchanged | success with 2 |

   Success with N requires exit 0, empty stderr, unchanged file effects
   and stdout `axiom audit ok: Input.lean (3 declarations, N theorems, only propext/Classical.choice/Quot.sound)\n`.
   Require `mutants.problem` to return a mismatch for each assigned case
   and `None` for the opposite case. A crash or incidental mismatch fails.

3. On all three binaries require golden matches for `audit/clean`, `defs`,
   `exports`, `float-theorems`, `unknown-mode`, `unparseable-result`,
   `missing-problems`, `missing-theorems` and `null-result` (all under
   `audit/`). For `defs-problems` and `exports-problems`, unchanged and M15
   retain their failures with no output file. M16 must match the successful
   `defs` and `exports` records respectively, including `p/out.json` for exports.
4. Use transient `cases.audit_case` inputs derived from `cases.CLEAN`.
   Test `problems=null`, `problems="bad"` and `problems=["valid",1]` in
   each mode, theorem counts `false`, `-1`, `1.5` and `"0"` in axioms,
   missing declarations in axioms and defs, and `exports={}` in exports.
   All three binaries must exit 1 with empty stdout, exact stderr
   `audit: the audit result is malformed\n` and no export. Also combine
   `problems=["p"]` with integer zero in axioms. Unchanged and M15 report
   `audit: axiom audit failed:\n  p\n`. M16 still rejects zero.

The verification stage runs `mise run test:native-helpers` on the sealed SHA
with the matched private HOME. Require exit 0, each named rejection and
`source mutants: 18 of 18 rejected`. Keep complete foreground logs under
`.raven` with paths and final exit statuses for the implementation probes
and gate. An incomplete log cannot establish a pass. The design probe above
only measured source occurrences. Compilation, semantic checks and the
sealed gate remain pending. Central verification runs the full suite after merge.
