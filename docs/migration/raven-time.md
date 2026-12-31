# Verification time

This plan does three things: it removes work from Raven's own test, makes `raven verify` report
parts that take too long, and stops three refusals of reuse that have no cause. Parts 1 and 2 are
the core and are implemented first, in that order.

Line numbers refer to base `c854bac`. "Task seconds" are the run time of one mise task inside a whole
run with four jobs. "CPU s" is processor time of all children, sampled four times a second, so it is a
lower bound. The measuring machine has 10 cores and was never idle (load 9 to 35).

## 1. Present state

### 1.1 The whole test

`[tasks.test]` (`mise.toml:45`) took 2003 s and 1887 s in two earlier whole runs with four jobs.

| Task | Task seconds | What the time is |
| --- | ---: | --- |
| test:veil | 1357 | about 68 of its checkers are compiled for one definedness question each |
| test:native-helpers | 486 | 4540 fixed comparisons start Python and Raven each; 19 builds of the command for mutants |
| test:examples | 445 | eight independent phases run one after the other; mutants in three of them |
| test:parity | 411 | ten packages one after the other; repeats `test:native`; mutants and tampering |
| test:adversarial-quint | 375 | not split further by measurement |
| test:adversarial-backends | 358 | not split further by measurement |
| test:extract | 315 | six Veil checkers, of which four are for source mutants |
| test:project-verify | 303 | P cases and M0 to M8 |
| test:lean-audit | 268 | L and S cases and M1 to M10 |
| test:adversarial-lean | 265 | not split further by measurement |
| test:extract-lean | 254 | about 85 s when little else runs: most of its time is waiting for a processor |
| test:build-reuse | 249 | cases b1 to b18 and n1 to n8 |
| test:advanced-quint | 192 | not measured |
| test:direct-output | 188 | cases, then `--mutants` |
| test:cli | 187 | not measured |
| verify:init | 171 | cases, then M1 to M7 |

Measured pieces. All passed unless stated.

| Piece | Wall s | CPU s | Note |
| --- | ---: | ---: | --- |
| `tests/veil_cli.py` | 44 | | |
| veil_real `java-free` | 110 | 184 | 13 models, 11 to 25 s per checker that is not cached |
| veil_real `reviewed-definedness` | 113 | 78 | 9 checkers |
| partial cases, one sixth | 128 | 106 | 12 checkers; all of them are about 700 s |
| native-helpers, golden | 145 | 240 | 163 CPU s are 93 interpreted Lean audits |
| native-helpers, live | over 200 | | **stopped at 200 s, not finished** |
| examples check + verify | 134 | 152 | |
| examples prove + mutants | 26 | 62 | |
| examples replay | 49 | 55 | |
| examples diff + negative + skills | 138 | 141 | two `quint test` runs are 81 s |
| parity, `02_slices` alone | 45 | 41 | about 10 s repeat `tests/parity_native/run.py` |
| extract, verify phase | 217 | | 23 s for the clean model, the rest mostly mutants |
| extract, diff + replay | 73 | | |
| extract-lean, all phases in two halves | 35 and 50 | | |
| project-verify P1 | 98 | 107 | |
| project-verify P4 to P22 without P14 | 157 | | in three parts |
| lean-audit M6 to M10 | 92 | | |

Not measured to the end: native-helpers live cases, its remaining fault cases and `--mutants`; the
large Veil models, cache cases and explicit isolation; adversarial backends (stopped at 95 s);
lean-audit L cases and M1, M2, M5; build-reuse; init mutants. The implementer measures them (step 1).

Four causes explain most of this:

1. **One checker per question.** `partial_operator` and `partial_position`
   (`tests/veil_real.py:269`, `:297`) compile a Veil program for each of 34 expressions, twice.
   The Veil cache keeps 48 checkers of about 95 MB each. One run makes more than that, so the next run
   finds few of its own.
2. **One model checked by two tasks.** Section 4.3 lists them.
3. **Deliberate faults in the ordinary run.** `ODIN_CHECK_CONTROLS` is not known here:
   `scripts/check_modes.py` reads only `ODIN_CHECK_RELEASE`.
4. **Fixed answers computed again.** The live comparison has a fixed seed
   (`tests/native_helpers/run.py:42`) and a fixed reference commit (`:35`). Its Python half gives the same
   4540 answers each time.

### 1.2 `raven verify` does not judge time

`finish_part` stores and prints seconds (`cli/verify_run_posix.odin:233`, `:241`); `run_project`
(`cli/verify.odin:260`) never looks at them. The clock starts after the slot was granted (`:258`), so
waiting for a slot is not in it already. `read_verify_config` (`cli/verify_config.odin:217`) has no key
for time and refuses unknown keys.

### 1.3 Refusals without a cause

- **Names.** `scan_program` puts each identifier that does not follow a dot in `plain`, and each one after
  an import alias in `selected`, without the alias (`formal/program.odin:127-188`). `names_test_file`
  (`:273`) compares both with the names of the test file. A consumer's `odin/rt/replay` is
  refused because `scheduler_test.odin` declares `ev` and `transport.odin` has the local `ev := …`. With
  that name changed it is refused again: `transport_test.odin` declares `Trace` and `replay/main.odin`
  says `q.Trace`, where `q` is another package. With both changed it is reusable. **Both rules must change.**
- **Bindings.** `.Bindings` calls `lean_part_inputs` without `compiled_only`
  (`cli/verify_reuse.odin:366`), so any `System` in the import closure refuses
  (`formal/lean_use.odin:54`, `reuse/capture.odin:337`). The word comes from
  `System.Platform.numBits` in `proofs/Verified.lean:204`, the word size of the target. It reads nothing.
- **Message.** The refusal of a replay names a key but not what to write (`cli/verify_reuse.odin:397`).

## 2. User journey

An ordinary developer runs `mise run test` and gets the same defects reported in less time. Where faults
were left out, a line says so and names the command that runs them. `mise run test:controls` and
`mise run test:release` run everything.

A project with a slow part and no `time` key sees this, and the exit code does not change:

```text
raven verify: 1 part above 300 s
slow model specs/queue.qnt: ran 412 s, processor 398 s, limit 300 s
  make it smaller or split it; if it must take this long, write in raven.json:
  {"version": 1, "time": {"parts": {"model specs/queue.qnt": {"limit": 600, "reason": "WHY"}}}}
```

With `"time": {}` in `raven.json` the same part makes the run fail with exit 1. After the developer
writes a limit and a reason it passes. When the part becomes fast, a line suggests removing the entry.
A part that only waited for a busy machine is named in a note and never fails:

```text
waited model specs/queue.qnt: ran 412 s but used 95 s of processor time; not judged as slow
```

A replay that cannot be reused prints the JSON to add, valid as printed:

```text
would run    replay ui/clock: cannot be reused: ui/clock.odin uses core:sys/posix; list what the replay reads under replays.ui/clock.inputs in raven.json
  if it reads only its traces, add (otherwise put its files and directories in the list):
  {"version": 1, "replays": {"ui/clock": {"inputs": []}}}
```

## 3. Invariants

- **T1** No assertion, invariant, bound or input test is weakened. Each piece of work that leaves the
  ordinary run has a row in 4.3 or 4.4 that names what still finds the defect.
- **T2** A control left out of an ordinary run still has its source anchor checked there. An anchor that
  no longer matches the required number of times fails the task.
- **T3** `ODIN_CHECK_CONTROLS=1` or `ODIN_CHECK_RELEASE=1` runs each control that ran at the base.
- **T4** No part fails for time unless both its wall time and its processor time are above its limit.
- **T5** Waiting for a slot, reused parts, blocked parts and tool setup are never judged.
- **T6** A `raven.json` without `time` has the same exit code as before for each run.
- **T7** A limit above the ordinary one exists only with a written reason that is not blank.
- **T8** A pass that broke an enforced limit is not kept, and an older pass with the same key is removed.
  Otherwise the second run would reuse it and hide the finding.
- **T9** A relaxed scanner drops an occurrence only if the compiler would resolve it to something other
  than the test file's declaration. Syntax it does not recognise still blocks.
- **T10** Test files remain in the key of an ordinary build, because Odin compiles them. Only the
  name rule changes.

## 4. Part 1: remove work

### 4.1 Switch for controls

`scripts/check_modes.py` remains the only reader of both variables:

```python
CONTROLS_VARIABLE = "ODIN_CHECK_CONTROLS"
def controls(env=None) -> bool   # asked for, or release; any value but "" and "1" is ValueError
```

Both variables are read before the result is formed, so a wrong value is reported even in a release run.
The command `check_modes.py controls` prints `1` or `0`.

New `scripts/fault_controls.py`:

```python
@dataclass(frozen=True)
class Anchor: control: str; path: str; text: str; count: int = 1
class AnchorError(Exception)                      # its message lists every wrong anchor
def check_anchors(anchors, root) -> int
def gate(task, real, anchors, body, *, root, env=None) -> bool
```

`gate` requires `real >= 1` (the number of ordinary checks that already ran), always checks the anchors,
then calls `body()` if controls are on. Otherwise it prints
`TASK: fault controls left out (N source anchors checked); run ODIN_CHECK_CONTROLS=1 mise run TASK`.
An empty anchor list is an error. The mutation tables already hold `(file, old, new)`, which gives the
anchors; use the table itself, not a copy.

New task `test:controls` has `env = { ODIN_CHECK_CONTROLS = "1" }` and `run = "mise run test"`.

A fault injected into a **source** is a control. A tampered trace, a stale generated file, a bad
argument, a killed process or a failing allocation is an **input test** and stays in the ordinary run.

### 4.2 Tasks

**test:veil.** Split it into `test:veil` (veil_cli, java-free models, reviewed definedness, review cases,
bounded import, isolation, large models), `test:veil-cache` (`veil_real.py checker-cache`) and
`test:veil-partial` (`veil_real.py partial`). All three are in `[tasks.test] depends`. The cache case builds
its checkers one after the other in a private installation and depends on none of the others. With a warm
checker cache at load 12 to 14 it took 124 s; the other groups of `veil_real.py regular`, without the
bounded import, took 66 s together. Each group prints its name and seconds. Without arguments, `veil_real.py` still runs everything.

`partial` answers the 34 cases with three shared checkers instead of 68:

1. For each case and each initial value, run the real `raven quint verify` with `RAVEN_TOOL_QUINT` set to
   an interposer. It saves the generated `raven_check` module and answers the verdict: undefined for the
   first value, holds for the second. This checks Raven's exit 3, the text `undefined value (OP in safe)`,
   and exit 0. The interposer finds its own directory from `__file__`: Raven removes `RAVEN_*` from the
   child's environment.
2. Import the saved modules of at most 12 cases in one module. Its initial and step actions are the
   conjunction of theirs. Its invariants are `not(raven_defined)` for each first value and
   `raven_defined and raven_inv1` for each second value.
3. Check that module once with `--backend veil`, all invariants named. Exit 0 is required, and the count of
   invariants must equal twice the count of cases.

Two traps: Quint identifies variables by their last name, so `n` must have a different name in each case,
and `next` is a built-in name, so call the step `advance`. The prototype took 14 s for the wrappers and 42 s
for the checker with 12 cases. With one condition set to `true` it exited 1 and named exactly that case.
All 34 cases in one module did not finish in 145 s, so keep the groups. The rest of `partial_and_messages` stays unchanged. The separate end-to-end form
of all 34 cases runs with controls on. The ordinary run keeps real end-to-end undefined verdicts
in `duplicate-map-keys`, `nondet_domains` and `reviewed_definedness`.

**test:native-helpers.** Three changes:

- `--mutants` goes behind `gate`.
- `golden/live.json` records `{"base", "seed", "cases": {id: [input digest, result digest]}}`. The
  ordinary run executes Raven for all 4540 cases and compares digests. A missing entry or another input
  digest runs the Python side for that case. A wrong result digest also runs it, to print the real
  difference, and always fails. With controls on, both sides run as today. `--record-live` writes the file only if
  the full comparison has no failure, and stores the digest of the result on which both agreed. The input
  digest covers the whole case: script, arguments, setup, environment, rules and expectation.
- Real Lean cases get the toolchain's own `lean`, so that the compiled audit is used.
  `mise which lean` gives a link without `leanc` beside it, which selects the interpreted audit
  (about 1.8 CPU s for each of 93 cases). `tests/lean_audit.py` checks that both forms agree.

**test:examples.** Run the phases as separate child processes, at most two at a time. `run()` already takes
a selection (`STAGE9_PHASES`). Print each child's whole output in a fixed order, and fail if any child
fails or if the union of phases is not the full list. Native, model, layout-path and proof mutants go
behind `gate`. A phase that needs a prepared input prepares its own.

**test:parity.** Do not start `tests/parity_native/run.py` when no package was selected: `test:native`
runs that program in the same whole test. Run packages two at a time, with one directory and one
log each. The eight source mutants go behind `gate`. The five `tamper_*` controls edit generated vectors, not
sources, and show that the comparison can fail. The ordinary run keeps each of the five on one package
(`02_slices`, or the first package that has the needed kind of vector). With controls on they run on all.

**test:extract.** The four Veil checkers of source mutants (three gate mutants and the lamp mutant) and
the three native mutants go behind `gate`. The regression traces are still replayed on the
correct program in the ordinary run. This leaves about 60 s of the 217 s verify phase.

**The other tasks.** These go behind `gate`: project-verify M0 to M8, lean-audit M1 to M10, verify-reuse
`NATIVE_MUTANTS` with M5, M7 and M8, build-reuse n1 to n8, `direct_output.py --mutants`, reuse-inputs
M1 to M9, init M1 to M7 and the theorem mutants of extract-lean. `REACHABLE` in init_run is a witness and
stays. Naming a mutant on the command line always runs it.

**Parallel work.** Only after these cuts. A task uses at most
`max(1, min(2, MISE_JOBS))` workers, as `veil_real.py:21` does. No task takes more, because four tasks run
at once and Lean and Quint use several threads each.

### 4.3 Models that are checked twice

`test:veil` drops a model only if another task in `[tasks.test] depends` checks the same file with the same
invariant by the same default engine. Before each removal, read the other task's command and confirm that. The
expected number of states moves with it: the remaining check must also compare the state count, or the
model stays.

| Model | Remains in |
| --- | --- |
| `counter`, `kv_lease` | `test:quint` (`tests/stage3_quint_connect.py:70`) |
| `rate_limiter` | `test:contract` |
| `gate_controller_spec`, `lamp_timer_spec` | `test:extract` (`tests/stage7_extract_quint.py:236`, `:250`) |
| `tab_focus_spec`, `bounded_layout_spec` | `test:examples` (`tests/stage9_examples.py:394`) |
| `init_publish` | `verify:init` |
| `verify_schedule` | `test:project-verify` (`mise.toml:380`) |

`tests/veil/total.qnt` and the first `counter` run stay in `java_free_checks`: that function shows
that no Java program is started, and one real model with the traps is enough for it.

### 4.4 What still finds each defect

| Left out of an ordinary run | Still found there by | Control run that shows it |
| --- | --- | --- |
| 68 separate checkers | the shared checker evaluates the same generated conditions | V1, V2 |
| Python half of the live cases | recorded digests of the same results | H1, H2 |
| second check of nine models | the task in 4.3, with the state count | V3 |
| repeated native parity program | `test:native` | change one expected value; `test:native` fails |
| seeded source mismatches in `test:adversarial-backends` | the ordinary task compares the same calls against the unmodified native results in both backends | each altered extraction must still produce its intended mismatch with controls on |
| source mutants | the unchanged check each mutant was made to fail | the same mutant with controls on |

A mutant shows that a check can fail. It never examines the present source, so leaving it out cannot hide a
defect in that source. It can hide a check that became blind. T2, the release check and
`test:controls` cover that.

### 4.5 Target

No task above 300 s, and the whole test below 15 min on an idle machine. Four jobs give 3600 task seconds
in 15 min; the base used about 8000. The table is an **estimate**, not a measurement.

| Task | Base | Expected |
| --- | ---: | ---: |
| test:veil + test:veil-cache + test:veil-partial | 1357 | 180 + 130 + 170 |
| test:native-helpers | 486 | 170 |
| test:examples | 445 | 200 |
| test:parity | 411 | 170 |
| test:extract | 315 | 130 |
| test:project-verify | 303 | 220 |
| test:lean-audit | 268 | 150 |
| test:build-reuse | 249 | 130 |
| test:direct-output | 188 | 90 |
| verify:init | 171 | 100 |
| adversarial quint, backends, lean | 998 | 700 |
| all others | about 2800 | about 2000, because less work competes for the cores |

That sums to about 4600, or 19 min. The estimate therefore **does not show** that 15 min is
reached. The largest uncertainty is competition: `test:extract-lean` took 254 s in the whole run and about
85 s nearly alone, so removing work elsewhere may save much more than assumed. Measure after step 8. If the
whole run is still above 15 min, continue with the adversarial tasks (step 9), and record the final number
with the reason if the target is missed. Do not weaken a check to reach it.

## 5. Part 2: time budget

### 5.1 Rule

For each part that ran, with integer milliseconds:

- `wall` runs from the slot grant to the end of the last step, as today.
- `cpu` is the user and system time of the part's children, including the descendants they waited for.
- `used = min(wall, cpu)`.

| Condition, first match | Verdict | `time` present | `time` absent |
| --- | --- | --- | --- |
| `used > limit` of the part | Slow | fails the run | listed |
| `wall > limit` | Waited | listed | listed |
| `used > ordinary limit` | Allowed | listed with its reason | cannot occur |
| part has an entry and `2 * used < ordinary limit` | Stale | listed | cannot occur |
| otherwise | Within | silent | silent |

The ordinary limit is the project's `limit`, or 300 s. Exactly the limit is within it.

Why the smaller of the two: a busy machine stretches wall time and hardly changes processor time. A
part that uses eight cores for a minute has 480 s of processor time but does not make anybody wait. Only a part
with both above the limit is slow on any machine. The cost is that a part which sleeps for ten minutes is
listed as `waited` and does not fail. That is deliberate: Raven cannot distinguish it from a busy machine.

Why `time` switches failure on: processor time also grows on a busy machine (shared caches, slow
cores), so a part near the limit could fail in a project that never asked for a limit. Existing files keep
their exit codes, but show the finding. `raven init --verify` writes `"time": {}`, so a new project
starts with the limit enforced.

`--list` runs nothing and judges nothing. The four starter steps without `raven.json` are not judged.

### 5.2 raven.json

```json
{
  "version": 1,
  "time": {
    "limit": 240,
    "parts": {
      "model specs/queue.qnt": {"limit": 900, "reason": "All 5 slots are needed for the overtaking case."}
    }
  }
}
```

- `limit` is optional, whole seconds from 1 to 300. The project can be stricter. Only a part with a reason
  can be higher.
- A key in `parts` is the label printed by the run: `KIND PATH`, or `KIND PATH (DETAIL)`. Without the
  detail it applies to each part of that kind and path. An exact label wins.
- `limit` and `reason` are both required. The limit must be above the project's limit and the reason not
  blank.
- An unknown key, wrong type, value out of range or blank reason is exit 2, as for the other keys.
- A label that matches no part is exit 2 when the whole project is selected. With a path selection it is
  ignored, because the part may lie outside the selection.

### 5.3 Packages and API

The judgement is pure and lives in `formal/budget.odin`. It has no clock, file or allocation of its own.

```odin
TIME_LIMIT_SECONDS :: 300

Part_Budget :: struct {
	label:  string,
	limit:  int, // seconds
	reason: string,
}

Budget :: struct {
	enforced: bool, // the time key is present
	limit:    int,  // seconds; zero means TIME_LIMIT_SECONDS
	parts:    []Part_Budget,
}

Time_Verdict :: enum {Within, Waited, Slow, Allowed, Stale}

part_budget     :: proc(b: Budget, label, short_label: string) -> (entry: Part_Budget, found: bool)
time_verdict    :: proc(b: Budget, entry: Part_Budget, found: bool, wall_ms, cpu_ms: i64) -> Time_Verdict
suggested_limit :: proc(used_ms: i64) -> int // seconds: 1.5 times, rounded up to a whole minute
```

`formal.Config` gains `time: Budget`. In `cli`, `Project` gains `config: formal.Config`, and
`Part_Result` gains `cpu_ms: i64` and `verdict: formal.Time_Verdict`. `Running` gains `cpu_ms: i64`.
`run_plan` gains a `budget: formal.Budget` parameter, also in the stub `cli/verify_run_windows.odin:7`. `verify_after_part` gains `slow: bool`. The CLI owns
measuring and printing. `reuse` does not change for this part.

**Processor time.** `posix.getrusage(.CHILDREN, &usage)` immediately before and after each `waitpid(-1)`
(`cli/verify_run_posix.odin:328`). That call reaps at most one child, so the difference belongs to it. Add it
to that part's `Running` before `after_step`. `core:sys/posix` already has the binding. If `getrusage`
fails, `cpu_ms` becomes -1 for the part. It then counts as `Waited` if its wall time is above the limit, and
never as `Slow`, `Allowed` or `Stale`: `time_verdict` tests `cpu_ms < 0` first and returns `Waited` or
`Within`, so that `min(wall, -1)` never enters the table. A later step does not turn -1 back into a time.

**Not kept.** `finish_part` forms the verdict before it calls `verify_after_part`. For an enforced `Slow`,
`verify_after_part` removes the record with that key and returns without storing.

**Ownership.** Labels and reasons borrow the parsed JSON and live in the command arena, like the rest of
`Config`. `budget.odin` keeps nothing.

**Failure paths.** A failed part prints its failure. Its time is listed but adds no second failure. A signal or an internal error leaves the run as today. An enforced `Slow` makes `run_project` return
`EXIT_FAILURE` after the listing, and the count line is `raven verify: N parts above their limit`.

No Lean or Quint model is needed: the judgement is a comparison of four integers without state, and a table
test covers each boundary. The scheduling model does not change, because the verdict does not decide
which part starts. A slow part counts as passed for the parts that need it.

## 6. Part 3: reuse

### 6.1 Names (formal/program.odin, reuse/odin_walk.odin)

**Local names.** `plain` records an occurrence only if it is not bound locally. Each procedure body has its
own stack of blocks, and each block holds the names bound directly in it. Three forms bind:

1. `X := …` and `X, Y := …` at the start of a statement inside a procedure. The binding begins after the
   whole statement, whose end is found at the bracket depth where it began, and ends with its block.
   `ev := ev(1)` therefore still counts as a use of the package's `ev`, as the compiler has it.
2. The parameters and named results of a procedure literal, inside its body. Bind them only if the token before
   `proc` (and before directives such as `#force_inline`) is `:`, `=`, `(`, `,` or `return`, and the header has
   no `{` outside its parentheses before the body. `[]proc(ev: int){ev}` is an array literal, whose `ev` is the
   package's. The names in an inner procedure type (`cb: proc(ev: int)` or `-> proc(ev: int)`) are not
   parameters of the outer body.
3. `for X in …{` and `for X, Y in …{`, inside the body, which is the first `{` outside brackets. Bind nothing if a
   `do` comes before it, or if another `{` follows the matching `}` (the braces were a literal).

A binding ends at the first of these:

- the `}` that closes its block;
- the next `case` in the same block, for names bound directly in that block. Each clause is a scope without
  braces. Drop them at the `case` token, so that `case ev():` is already a use. Names bound outside the
  `switch` stay active;
- for the time of a nested procedure literal, its body. Odin procedures do not capture the locals, parameters or
  loop variables of the procedure around them. The body starts with an empty stack, whether it follows
  `:=`, `::` or stands in a call, and the outer stack returns after its `}`. Any `{` outside brackets in the
  rest of a `proc` expression starts with an empty stack, even where form 2 binds nothing: this can only
  block more.

A statement starts after `{`, `}` or `;`, or at the first token of a line when the previous token can end a
statement. Field names inside `struct {…}` (before the `:`) are not uses; field types are. All else blocks as
before: headers of `if`, `switch` and `for` with `;`, typed locals, `@(static)` locals inside a nested procedure,
labels, `case ev:`, named arguments. A `when` body inside a procedure does not open a scope: its names
remain visible after it. Do not bind them.

These scopes were checked with `odin check` on small packages, once with and once without a test file that declares
`ev`. A call of `ev` in a nested procedure after an outer local, parameter or loop variable, in a later `case`
(also of a type switch, and in the `case` expression), after `for ev in xs do …`, beside an inner procedure
type and in `[]proc(ev: int){ev}` compiles only with the test file. Each is therefore a real use.

**Selected names.** Replace `selected: map[string]bool` with a list of `(import path, member)`, each once.
`check_program_names` resolves the import path through `odin_operand` and compares only if it is the
directory of the test file. A path that does not resolve blocks as before. Paths of `core:` and `base:`
packages never match.

`names_test_file` is replaced by two procedures, one for each case:

```odin
names_test_file    :: proc(live, test: Program_File) -> string              // same directory
selects_test_file  :: proc(live, test: Program_File, path: string) -> string // members of one import
```

### 6.2 Bindings (cli/verify_reuse.odin:366)

Pass `compiled_only = true`. A bindings part compiles the file, emits C and audits it. It never runs the
program, so what a compiled `IO` action would read cannot change the verdict. What runs while compiling still refuses:
`#eval`, macros and elaborators, `import Lean`, `initialize`, `include_str`, `extern` and the others in
`lean_use`. **Vectors stay strict**, because they run the compiled Lean code. Change the sentence in
`README.md:221` accordingly.

### 6.3 Message (cli/verify_reuse.odin:397)

Keep the first line. Add the second and third as in section 2. The JSON is a complete object that contains
the existing `models` and `flags` of that replay, so that pasting it over the entry loses nothing. Strings go through
the existing `json_dumps`. Print it once per replay path, in `--list` and in a run. `inputs: []` is
offered with the condition in words, because Raven cannot know it.

The refusals themselves for unlisted foreign imports, `core:sys/posix` and `core:net` do not change.

## 7. Files

| File | Change |
| --- | --- |
| `scripts/check_modes.py`, new `scripts/fault_controls.py` | 4.1 |
| `tests/veil_real.py`, new `tests/veil_shared.py` | shared checker, dropped duplicates, `partial` |
| `tests/native_helpers/{run,mutants}.py`, new `golden/live.json` | digests, compiled audit, gate |
| `tests/stage9_examples.py`, `tests/stage7_extract_quint.py`, `tests/stage8_extract_lean.py` | phases, gate |
| `tests/parity_corpus/run_parity.py` | no repeat, workers, gate |
| `tests/{project_verify,lean_audit,verify_reuse,build_reuse,direct_output,reuse_inputs,init_run}.py` | gate |
| new `formal/budget.odin`, `formal/budget_test.odin`; `formal/discover.odin` | 5.3 |
| `cli/verify.odin`, `cli/verify_config.odin`, `cli/verify_run_posix.odin`, `cli/verify_run_windows.odin` (signature), `cli/verify_reuse.odin` | 5.2, 5.3, 6.2, 6.3 |
| `cli/init.odin` | `"time": {}` in `init_verify` |
| `cli/reuse_identity.odin`, `tests/reuse_identity.py` | new `cli/verify_budget.odin` in the source identity and in the one-byte edits |
| `formal/program.odin` with its test, `reuse/odin_walk.odin` | 6.1 |
| new `tests/verify_budget.py`; `tests/reuse_inputs.py` | acceptance |
| `mise.toml`, `AGENTS.md`, `README.md` | tasks, control rule, `time`, bindings, message |
| new `impl-plans/raven-time.md` | measured results and gaps |

`load_golden` reads every `golden/*.json` (`tests/native_helpers/run.py:287`); it must skip `live.json`.
`record` deletes each `golden/*.json` whose name is not an area (`:324`); it must keep `live.json`.

## 8. Acceptance tests

Expectations come from the rules above, from the compiler, or from a tool other than the changed code.

### 8.1 Part 1

- **C1** `check_modes`: unset, empty, `1` and `yes` for both variables, in all pairs. `yes` is exit 2 even with
  release on.
- **C2** `gate`: controls off with good anchors does not call the body; a missing anchor and one that
  occurs twice are both listed; `real = 0` and an empty anchor list are errors.
- **V1** The 34 cases pass with three shared checkers. Their number is compared with
  `len(PARTIAL) + len(PARTIAL_POSITIONS)`.
- **V2** Control: replace one saved `raven_defined` by `true`. The checker must exit 1 and name that case only.
- **V3** Control: make `safe` of one model from 4.3 false in a copy. The remaining task's command must fail.
- **H1** Change one result digest in a copy of `live.json`: that case must be reported.
- **H2** Control: one source mutant of the codegen or path code must fail the digest comparison without
  starting Python for the other cases.
- **H3** Change the input of one case: its Python side runs and nothing else does.
- **Whole** `mise run --jobs 4 test` before and after, with the list of task times in `impl-plans`, and one run
  of `test:controls`.

### 8.2 Part 2: `tests/verify_budget.py`

Fake Quint and Odin tools as in `tests/project_verify.py`, a small project with a budget of 2 s, and the
real `bin/raven`. A fake burns processor time until `time.process_time()` reaches its goal, so the
expectation does not depend on load. Run at most two cases at a time.

| Case | Set-up | Expected |
| --- | --- | --- |
| B1 | burns 5 s, `"limit": 2` | exit 1; label, time, limit and advice are printed |
| B2 | as B1; the printed JSON is parsed, its limit and reason are used | exit 0, listed as allowed |
| B3 | sleeps 5 s, `"limit": 2` | exit 0, listed as waited |
| B4 | `--jobs 2`, one slot, `"limit": 2`; the first part sleeps 5 s and has a limit of 60 with a reason, the second sleeps 0.1 s | exit 0; the second part is not listed |
| B5 | B1 twice | the second run runs the part again and fails again |
| B6 | burns 5 s under a limit of 60 with a reason, then only `"limit": 2` | reused, exit 0, not judged; `raven.json` itself is in no key |
| B7 | pass stored, then `--fresh` with `"limit": 2`, then an ordinary run | exit 1, then runs again and exits 1 |
| B8 | burns 0.2 s with an entry | exit 0, listed as stale |
| B9 | no `time` key; a test build with `-define:RAVEN_TEST_TIME_LIMIT=2`, burns 5 s | exit 0, listed |
| B10 | part burns 5 s and exits 1, `"limit": 2` | exit 1, one failure |
| B11 | blank reason, missing reason, limit 0, 301, "2", part limit not above project limit, unknown key, unknown label | exit 2 each, message names the place |
| B12 | unknown label with a path selection | not an error |
| B13 | a grandchild burns 5 s and is waited for | exit 1: descendants count |

The test build of B9 is made from a copy of the sources without `mise.toml`, as the mutants are. The test's
private `HOME` holds no mise trust, and `odin build` starts `clang`, which can be a mise shim. In the checkout
that shim refuses the untrusted configuration.

`formal/budget_test.odin` has the table: 299 999, 300 000 and 300 001 ms for each of wall and cpu, cpu -1
with and without an entry (`Waited` above the wall limit, otherwise `Within`, never `Stale`),
exact label against short label, the stale boundary at 149 999 and 150 000, and `suggested_limit` for 1,
300 001 and 600 000 ms (60, 480 and 900 s).

Mutation controls, each on a copy of the source, behind `gate`:

| Control | Change | Must fail |
| --- | --- | --- |
| K1 | `used` is `wall` alone | B3 |
| K2 | the enforced slow pass is stored | B5 |
| K3 | the older record is not removed | B7 |
| K4 | a blank reason is accepted | B11 |
| K5 | the clock starts with the run instead of after the slot grant | B4: the second part is listed as waited |
| K6 | the result ignores `enforced` | B9 |

### 8.3 Part 3: `tests/reuse_inputs.py`

The compiler is the independent reference. For each accepted and each refused form, a witness compiles two programs: one
with the test file's declaration and one without. If the program's output or acceptance differs, the
occurrence is a real use and the scanner must block it.

- **N1** Local, parameter, loop variable, struct field and `q.Trace` of another package: reusable. Then change the
  test file, and separately the live local: each reruns.
- **N2** Real uses must block: `ev(1)`; `ev := ev(1)`; a use before the local; a use after its block; a use after an
  `if ev := …` statement; `alias.Trace` where the alias is the tested package. The present X6 and X7 stay.
  Scopes, each a call of the test file's `ev`: in a nested `proc` literal after an outer `ev := 1`, an outer
  parameter `ev` and inside `for ev in …`; in `case 2:` and in the expression `case ev():` after `ev := 2` in
  `case 1:`, for a value switch and a type switch; after the whole `switch`; after `for ev in xs do …`; in the body
  of a procedure with a parameter `cb: proc(ev: int)` or a result `proc(ev: int)`; and `[]proc(ev: int){ev}`.
  Reusable counterparts: the outer local used again after the nested procedure's `}`; a local from before the
  `switch` used in `case 2:`; a local of a clause used after an inner `switch` in the same clause; the
  nested procedure's own parameter.
- **N3** Bindings of a file whose closure uses `System.Platform.numBits`: reusable. Then change that Lean file,
  an imported Lean file and the bindings file: each reruns. Add `#eval`: refused. Vectors of the same file: refused.
- **N4** The printed JSON parses, contains the existing `models` and `flags`, and when pasted makes the replay
  reusable. Then list a file, change it: the replay reruns. A path with a quote is escaped correctly.
- Mutation controls: bind from the start of the statement (fails N2); ignore the end of the block (fails N2);
  let a nested procedure inherit the outer names (fails N2); keep names across `case` (fails N2);
  drop `selected` entirely (fails N2); use `compiled_only` for vectors (fails N3).

### 8.4 Task

```toml
[tasks."test:verify-budget"]
depends = ["test:prepare", "test:formal-unit"]
description = "raven verify time limits: slow, waiting, reused and explained parts, configuration errors and mutants"
run = "python -B tests/java_free.py python -B tests/verify_budget.py"
```

Add `"test:verify-budget"` to `[tasks.test] depends`, after `"test:verify-reuse"`.

## 9. Gekko gaps

None. This slice has no window, drawing or input code.

## 10. Left open

- Whether 15 min is reached; see 4.5. The adversarial tasks, `test:cli` and `test:advanced-quint` have not been analysed.
- A part that sleeps or waits for a lock for a long time is only listed.
- Lowering a limit does not judge passes that are already stored. `--fresh` does.
- Local names in forms not listed in 6.1 still refuse reuse.
- Processor time of a descendant that nobody waits for is not counted. Such a part can be missed but not
  failed wrongly.

## 11. Implementation instructions

1. Read this plan, `docs/migration/raven-reuse-inputs.md`, the project skills and the Odin safety guide. Run
   `mise run --jobs 4 test` once at the base if the machine is quiet, and record task times. Measure the
   unfinished pieces in 1.1, each in parts of about a minute. Put results in `impl-plans/raven-time.md`.
2. Add `controls` to `check_modes.py`, and `fault_controls.py`, with C1 and C2 in `tests/test_phase_selection.py`
   (already run by `test:harness`). Add `test:controls`. State the rule in `AGENTS.md`: controls run on
   request and in the release check; an ordinary run checks their anchors.
3. Write `tests/veil_shared.py` (4.2) with V1 and V2. Run it and the 34 separate cases once side by side and
   record both results. Then make `partial` use it and keep the separate form behind controls. Add
   `test:veil-partial` to `mise.toml` and to the test's dependencies.
4. For each row of 4.3, open the remaining task, add the state count if it is missing, run V3 for that row, then
   drop the model from `test:veil`. If the engine or invariant differs, keep the model and record why.
5. native-helpers: `--record-live`, digests, H1 to H3, the real Lean path, `--mutants` behind `gate`. Keep the
   full comparison for `ODIN_CHECK_CONTROLS=1`. Commit no digest made by a run with a failure.
6. Examples, extract, extract-lean and parity as in 4.2. Compare the set of printed check lines before and
   after; only lines of controls may be missing.
7. Put the other mutation tables behind `gate`. For each task run it once with `ODIN_CHECK_CONTROLS=1` and
   require the same mutant names as at the base.
8. Run the whole test with four jobs and record each task. Every task above 300 s gets a reason with numbers.
9. If the whole run is above 15 min, measure the adversarial tasks per case and apply 4.1 to their source
   mutants, with a row in 4.4 for each cut. Leave the tasks alone otherwise.
10. Write `formal/budget.odin` and its table test. Run `test:formal-unit`.
11. Add the `time` key to `verify_config.odin`. Collect errors with `complain`, as the other keys do. Check labels
    against the plan in `load_project`, where the plan and the selection are both known.
12. Measure processor time in `verify_run_posix.odin`, form the verdict in `finish_part`, and pass `slow` to
    `verify_after_part`. Take both readings directly around `waitpid`; `fill` must not lie between them.
13. Print the listing in `run_project` after the reuse counts and before the failures, in plan order. Add
    `"time": {}` to `init_verify` and update the exact text expected at `tests/init_run.py:942`
    and in case P5 of `tests/project_verify.py`. Add the `RAVEN_TEST_TIME_LIMIT`
    define with default 300; no environment variable and no flag may change the limit.
14. Write `tests/verify_budget.py` with B1 to B13 and K1 to K6 and add the task. Run it, then
    `test:project-verify`, `test:verify-reuse`, `test:cli` and `verify:init`.
15. Change `scan_program` and `check_program_names` (6.1). Add unit cases for each form in the package's tests
    first, then N1 and N2 with the compiler witnesses. Check a temporary copy of the consumer's replay from 1.3.
    Do not work in its repository.
16. Pass `compiled_only = true` for bindings only (6.2) and add N3. Correct `README.md`.
17. Extend the message (6.3) and add N4. Update the tests that compare the present line
    (`tests/verify_reuse.py:297`).
18. Do not add a version to the store. The key already contains the sources embedded in Raven, so the new rules
    start without any matching pass.
19. Run the type check after each Odin edit, then `verify:packages`, `verify:tidy`, `test:cli`,
    `test:verify-reuse`, `test:reuse-inputs`, `test:project-verify`, `test:veil`, `test:veil-cache`, `test:veil-partial`,
    `test:self` and `test:verify-budget`, then the whole test and `test:controls`.
20. Record in `impl-plans/raven-time.md`: times before and after, each cut with its control run, what was
    not run, and the open points of section 10 that remain.
