# Explain a missing default Quint invariant

Design for `356d69768163ee829fc7b6b396110836709fbbfa`. The discovery and failure
rules in [raven-verify](raven-verify.md) §§2–4 remain in force.

## Reproduction

Give `formal.discover` one `.Quint` source at `specs/door.qnt`, empty config,
selection `{"specs/door.qnt"}` and a test arena.

```quint
module door {
  action init = true
  action step = true
  val inv = true
}
```

At the base revision, `complete` fills in `safe`. Both actions exist, but
`model_parts` cannot find that value. The expected inventory line from
`raven verify --list specs/door.qnt` is

```text
unresolved   specs/door.qnt: has init and step but no invariant safe
```

This source-level reproduction explains why the project remains unresolved
(exit 1). The line omits the setting and gives no clue that `inv` exists.
The slice reports 32 fixtures with `val inv` and five with `val invariant`.
Those names alone establish nothing about safety.

## Decision and invariants

Change only the reason passed to the existing `unresolved` call inside
`has_init && has_step && !simulate`, and only when the original
`c.invariant == ""`. Keep the current prefix including `cfg.invariant`.
For the fixture the four exact reasons are

```text
has init and step but no invariant safe. Set models.specs/door.qnt.invariant in raven.json
has init and step but no invariant safe. Set models.specs/door.qnt.invariant in raven.json. Candidate to review: inv
has init and step but no invariant safe. Set models.specs/door.qnt.invariant in raven.json. Candidate to review: invariant
has init and step but no invariant safe. Set models.specs/door.qnt.invariant in raven.json. Candidates to review: inv, invariant
```

Interpolate the entire root-relative `s.path` verbatim between `models.` and
`.invariant`. This denotes a single path key. For example, if the author
reviews and chooses `inv`, the corresponding configuration is

```json
{"version":1,"models":{"specs/door.qnt":{"invariant":"inv"}}}
```

For a list of configurations the field belongs on the affected entry.
Compute the hint independently for each chosen module and configuration.
Use two exact, case-sensitive `has(m.values, ...)` checks in fixed order
(`inv`, then `invariant`). Each name appears at most once in the candidate
list. Use the same module-level `val` and `def` names the existing scanner
records for selector validation. Do no text search, type inference or ranking.

Keep the original finding path, kind, count and `continue`. A candidate
never enables simulation, checks, runs or replay. Preserve the existing
module and action selection, defaults, `simulate` expression, machine
eligibility, skip and selection filters, sorting and exit codes. A valid
explicit selector still wins. An invalid one, including an explicit missing
`safe`, still yields a configuration problem and an empty plan (exit 2).
Preserve its original reason even on the intermediate unresolved branch.
All successful inventories and unrelated diagnostics stay byte-identical.

## Ownership and scope

Keep the call site in `formal/discover.odin`. A private Odin formatter in
`formal/invariant_hint.odin` may select a literal suffix and join the pieces
once with `cat(w.allocator, ...)`. Borrow path, config and scanned names
without mutation. The caller's arena owns the result until destruction.
Propagate allocation errors with `or_return` through discovery, returning
an empty result on failure. No global storage, temporary string escape,
new package, non-core dependency or I/O. The CLI already prints the reason.
Leave the scanner, replay, CLI, project driver, proofs and gates untouched.

## Native regression tests

Add `@(test)` cases in `formal/invariant_hint_test.odin`. Call `discover`
with the fixture above, replacing its value declaration as specified below.
Use the test arena and defer its destruction. Assert literal full reasons
independently of the formatter. The existing inventory test helper alone
omits reasons. Expect nil allocator error, no skips and no problems unless
specified. Each unresolved single-source case must have zero parts and one
finding at exactly `specs/door.qnt`. Reason numbers refer to the lines above.

| Input change | Expected result |
| --- | --- |
| Keep `val inv = true` | Reason 2 |
| Replace with `val invariant = true` | Reason 3 |
| Declare both values in each order | Reason 4 in both cases |
| Remove the value, then separately use `val inv_all = true`, `val Inv = true`, `action inv = true`, `val label = "val invariant"` and `/* val inv = true */` together | Reason 1 in both cases |
| Add `run smoke = assert(true)` to the original | Reason 2, still no model part |
| Append `module other { action init = true action step = true val invariant = true }` | Reason 2 by stem, reason 3 with `main = "other"` |
| Use that two-module source with configs `[{}, {"main":"other","invariant":"invariant"}]` | One reason 2 and only the Quint tool and simulated `other` model, detail `simulate 1000x60, main other` |
| Move the original to `my specs/v1/door.qnt` and select that path | Reason 2 with exactly `models.my specs/v1/door.qnt.invariant` and the new finding path |
| Select only `elsewhere` against the original | Empty plan, no finding |

For the following successful single-model cases assert exactly the Quint
tool and one `.Model` at the fixture path with module `door`, no unresolved
findings and no problems.

* Add `val safe = true` and `val invariant = true` to the original. Expect
  `simulate = true`, `config.invariant = "safe"`, detail `simulate 1000x60`.
* With both candidates, test explicit `"inv"` and `"invariant"` separately,
  with and without `safe`. Expect the selected string verbatim, simulation
  enabled and the same detail.
* Remove `step` from the original. Expect simulation disabled and
  `typecheck only`. Add `run smoke = assert(true)` to this variant and
  expect simulation disabled, runs `["smoke"]` and detail `1 run`.

Finally set the original fixture's selector to `"typo"` and then `"safe"`.
Assert empty plans and one problem at the fixture path with exact reason
`no value typo` and `no value safe` respectively. Repeat the typo with a
declared `safe` to rule out fallback.

## Verification after implementation

Run the focused foreground command
`mise exec -- odin test formal -vet -o:none -out:.raven/formal-unit -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
The sealed SHA gate runs `mise run test:project-verify`. Record each final
exit status and complete log path under `.raven/`. The full suite runs
centrally after merge. This design records expected results only.
