# Explicit custom Odin replays

Proposed change to [project discovery](raven-verify.md) §3.2 at
`356d69768163ee829fc7b6b396110836709fbbfa`. The invariant is that every
newly runnable directory has both a project source identifying a main
package and explicit authorization to replay specific machines. Trace
routing alone can never supply that authorization.

## Reproduce the failure

Use a synthetic project under the test driver's scratch directory. Put
the driver's `model("receipt")` in `specs/receipt.qnt` (integer x starts
at zero and stays zero). Put the standalone Odin program described below
in `tests/web_editor/receipt_replay/main.odin`. Write this ITF to
`cases/a.itf.json` and a second copy to `cases/b.itf.json`.

```json
{"vars":["x"],"states":[{"x":{"#bigint":"0"}}]}
```

Use this root `raven.json`.

```json
{
  "version": 1,
  "odin_flags": ["-define:PROJECT=true"],
  "models": {"specs/receipt.qnt": {"samples": 2, "traces": 1, "steps": 2}},
  "replays": {
    "tests/web_editor/receipt_replay": {
      "models": ["specs/receipt.qnt"],
      "flags": ["-define:RECEIPT=true"]
    }
  },
  "traces": {"cases": "tests/web_editor/receipt_replay"}
}
```

After `mise run build:cli` in Raven, invoke that binary as
`raven verify --list` from the fixture root. Expected on the base from
source inspection, exit 2 with `replays names no replay program` for the
directory and `traces names no replay program: tests/web_editor/receipt_replay`
for each trace. In `formal/replay.odin`, both the candidate loop and the
program check require an import. The config lookup comes too late to
register this decoder. Removing the trace mapping still leaves the
registration error. This reproduction is a test prescription, not a run result.

## Discovery and ownership

1. Keep the existing import-driven directory order and deduplication.
   For an import candidate, look up its exact replay config before deciding
   whether it is a program. In that directory inspect only unskipped
   `.Odin` sources directly in it, excluding `*_test.odin`. Use the scanned
   `package_name == "main"`. Implicit discovery still requires
   `imports_quint` on that same eligible file. An exact config with a
   nonempty `models` list permits a main file without that import, including
   when only a test imports the runtime. Keep the old non-program skip
   finding when neither condition holds.
2. In the final config pass, consider as yet unseen directories with
   nonempty models using the same main-file check. Share one private
   registration procedure for both paths. Retain the existing config
   lookup precedence and one `Replay_Info` per directory. Report
   `replays names no replay program` for unmatched entries. Never scan
   the filesystem again or enroll a directory from a trace, a JSON
   import, a model hint, a manifest or proximity to a machine.
3. Call `replay_models` once per program. Its explicit branch requires
   every path to pass `is_machine` against the discovered first model
   configuration. Preserve `replays names no state machine: PATH` on
   failure, with no inference or partial acceptance. Retain the program
   record for trace lookup during error collection. Any problem discards
   the whole plan before selection. Empty or omitted models retain the
   current inference rules only for implicit programs.
4. Leave `checked_traces`, `replay_parts`, selection and execution intact.
   Longest explicit trace match, deepest containing replay and unique
   model owner still apply in order. A build serves separate generated
   groups per model and one sorted checked group per runner. Generated
   groups need the build and their model, checked groups only the build.
   Preserve run filtering, argument arrays, `-o:none`, Raven attributes,
   environment flags, project flags then replay flags, failure logs and
   blocked dependencies.

The CLI supplies the existing regular-file inventory, path validation,
source text and config. Discovery trusts that inventory, including current
link handling. It cannot inspect file modes or guarantee that a main
package compiles. Odin checks the entry point at build time. This is a
trusted project program with its own ITF semantics. No new command field,
shell evaluation, runner override or CLI option is involved.

Keep helpers private in `formal/replay.odin` or `formal/custom_replay*.odin`.
`formal` remains pure and core-only. Borrow paths and scanned strings for
the caller's arena lifetime. Allocate lists with `w.allocator`, propagate
errors with `or_return`, and publish no plan on failure. The caller releases
the arena. The CLI retains all process and log ownership. No scheduler,
proof, translator, gate, workflow or invariant-diagnostic changes.
The implementation also adds the cases below to `tests/project_verify.py`
and a bounded README example showing the config, `raven verify --list`,
`raven verify tests/web_editor/receipt_replay` and `raven verify cases`.

## Acceptance cases

Add P16 and P17 to the existing `CASES` table. Use fresh Lab projects,
argument arrays and the existing timeouts. Below, R denotes
`tests/web_editor/receipt_replay` and M denotes `specs/receipt.qnt`.

### P16 · Real decoder and failure propagation

* Use real Odin and Quint through `Lab.run`. The fixture contains no
  quint-odin package. Its `package main` program requires both defines
  via `#config` and compile-time assertions. Record the complete argument
  list once per invocation in a scratch marker before validation. Run with
  `--jobs 1` and reset markers between commands. Read every argument with
  `core:os`, decode using `core:encoding/json`, require vars equal to
  `["x"]`, nonempty states and every x encoded as bigint string "0".
  Reject empty argv after the executable, unreadable or malformed inputs
  and wrong values. Print a distinct reason and offending path on failure.
* Create b before a. Add a malformed Git-ignored `cases/ignored.itf.json`,
  a malformed explicitly skipped `cases/skip.itf.json` with a reason,
  and an unrelated unregistered main under `tools`. With recording fakes
  on PATH, `verify --list` exits 0, lists one build R, one model M and
  exactly two replay rows R (M) and R (2 checked-in traces), the named
  skip and zero unresolved. Require no tool calls, marker or build storage.
* Real `verify --jobs 1 R` exits 0. Check exactly two invocations of the
  same built runner, in either order. One gets only the single generated
  random ITF from M's output and one gets exactly
  `cases/a.itf.json`, `cases/b.itf.json` in order. Compare full argument
  lists against the fixture and retained part directories with
  `RAVEN_KEEP_TEST_SCRATCH=1`. No ignored, skipped or extra input may pass.
* Change only b's x to "9". Real `verify --jobs 1 cases` must call only
  the checked group, exit 1 and report `failed replay R: exit 7` with a
  readable log containing the decoder's wrong-value message and b's path.
  Restore b and repeat for exit 0. Separately make the runner exit 13
  after successfully decoding generated inputs. Real `verify M` must
  exit 1, name replay R and child exit 13, and retain its diagnostic.
  Neither failure may be satisfied by a compiler or model error.

### P17 · Registration boundaries and selection

Use recording tools for plan and argv assertions. Start with R and M
alone, omitting checked files, skip and trace mappings unless specified.
For each invalid config run both `verify --list` and `verify .` and require
exit 2, the indicated diagnostic and no tool or runner calls. Vary one
condition at a time.

| Fixture or command | Required observation |
| --- | --- |
| Remove replays, keep the original checked pair and traces mapping | `traces names no replay program: R` |
| Remove both mappings and checked files, put a machine beside the JSON main and mention it in a comment | List exits 0 with model only. Selecting R with the machine outside R exits 1 with nothing to verify. Adding an unmapped ITF under R yields an unresolved trace and exit 1, no build. |
| Register R with {}, flags only or models [] even with a nearby machine | `replays names no replay program` |
| Replace main with a library, comment/string lookalike, test-only main, ignored main, skipped main, skipped directory, nested-only main or empty directory | `replays names no replay program` for R |
| Missing directory or file as replay key, missing model or directory as model, absolute or parent path | Existing `no such directory`, `no such file` or `not a path below the root` respectively |
| Existing typecheck-only, skipped or ignored model, including a valid M followed by a bad model | `replays names no state machine: PATH` even selecting an unrelated valid file |
| Trace key matching no ITF, unknown replay field command, models as a string | `traces names no checked-in trace`, `unknown key`, `expected an array of strings` respectively |
| Only a test imports quint-odin beside the independent main | Without registration retain the non-program skip and no build. With valid registration get one build and no spurious skip. |
| Ordinary importing main with inferred machine, then also explicitly configured | One build and one generated group in each case. Preserve implicit flags-only inference and the existing library/test skip diagnostic. |

Finally give R two machines M and N and give a separate runner S its own
machine and explicitly routed foreign ITF outside R and cases. Check
`verify --list` and recorded execution for each operand. R selects one
build, both models, two distinct generated invocations and the checked
pair. M selects just its model, R build and M invocation. The cases
directory selects just R build and the checked pair. S selects only its
own groups. Compare exact trace arguments with each model's output and
checked paths, and verify global then local defines exactly once on R.
Keep existing selection granularity for individual checked files.

## Verification handoff

After implementation, build with `mise run build:cli` before the focused
`mise exec -- python -B tests/project_verify.py cases P16 P17`.
The sealed SHA gate is `mise run test:project-verify`. Keep complete
foreground logs under `.raven` and record the SHA, final exit status and
full log path for each check. An incomplete log cannot establish a pass.
The full suite runs centrally after merge.

## Consume a simulation directly

A custom decoder or test can consume a generated corpus without a Raven
replay build. Keep the existing simulation operands and append the consumer
program followed by its arguments.

```sh
raven quint simulate specs/receipt.qnt safe 10 30 42 \
  --after-simulate python3 'tools/check receipts.py' 'receipt fixture'
```

Raven prints the usual `ITF directory` announcement, verifies that the
directory and complete numbered ITF inventory belong to the run, and waits
for the consumer. The consumer receives the absolute path in
`RAVEN_TRACE_DIR`. An invalid inventory skips the consumer and fails the
simulation. A consumer failure returns its exit status.

Standalone simulations retain their traces. Inside `raven builds run`, both
forms of simulation use its run directory. The outer command retains that
directory on failure and removes it on success unless
`RAVEN_KEEP_TEST_SCRATCH=1`. Set `RAVEN_QUINT_KEEP_ALL=1` to put
simulation traces in the persistent output directory instead. Use
`--after-replay` on `raven quint test` when the consumer should follow a Raven
replay. `raven quint check` takes one specification or uses the default when
omitted.
