# Raven: start Quint once for several properties, and Quint 0.35.1
Base 96ce0d3. "Run" means tried for this design on macOS arm64, "read" means taken from a source. Every path is in Raven.
The 0.35.1 binary was run from a private directory; nothing was installed. Veil itself was **not** run under 0.35.1.
## 1. Gap
| | Gap | Where | Evidence |
| --- | --- | --- | --- |
| G1 | Each name in `refute` is a part of its own and starts Quint again | `formal/discover.odin:504`, `cli/verify_steps.odin:147`, `cli/check.odin:270` | run: one search 2.38 CPU s, one launch that looks for 3 names 2.68 |
| G2 | Each simulated model starts `quint typecheck`, then `quint run`, then `quint test`. The last two type check again | `cli/verify_steps.odin:111` | read in both versions: the handlers are `load, parse, typecheck, runSimulator` and `load, parse, typecheck, runTests`. Run: a type, an effect and a mode error each end all three commands with exit 1 |
| G3 | Several configurations of one file with equal settings simulate once each | `formal/discover.odin:466` | read, see below |
| G4 | 0.35.1 changes `quint compile --out`: it writes only the flattened main module. Raven's Veil wrapper reads every module | `cli/check.odin:87`, `formal/ir.odin:105`, `formal/defined.odin:804,895` | run on the 16 of our 17 specs that compile: 5 (those that import) get "no verdict", 4 more get a wrapper with other parameter names |

Times above: `tab_focus_spec.qnt`, 0.35.1, median of 3, load 32, `slots/count` 2. Also `--version` 0.26, `typecheck` 2.30, `compile` 4.62, `run` with one sample 2.36 CPU s.

**How often.** `raven.json` of 14 projects, read: 290 configurations, 302 refute names in 51 of them. Bukko alone has 228 names in 35 configurations. No two configurations differ only in `invariant`; 4, all in Emaki, have equal settings and differ only in `runs` (two models).

**Already grouped, not built again:** `raven quint verify --invariants A B` and the `verify` list use one Veil checker (`cli/check.odin:136`). All directed runs of one configuration are one `quint test --match` (`cli/verify_steps.odin:128`). `raven quint simulate` and `test` take one invariant.
## 2. Journey
- Nobody changes `raven.json`. `raven verify` prints the same parts and verdicts with fewer starts of Quint.
- `raven quint refute model.qnt neverFull neverEmpty` accepts several names. One name behaves as today, byte for byte.
- After the update, Veil checks say `Veil is not installed; run: raven veil install (about 5 GB)` until that command ran once. The 0.35.0 installation stays usable for projects that still pin it.
## 3. Invariants
- I1 A common launch can only give the answer that the single check would give. Everything else (an error, a signal, an unreadable line, a name that was not reached) decides nothing, and the member runs exactly today's steps.
- I2 A common launch never fails or blocks a part.
- I3 What must hold and what must be violated never share a launch.
- I4 Keys, records and labels are those of the single check. Each member stores its own pass; the group stores none. Only members that have to run take part. A group that appears or disappears (1 name to 2, or back) changes no member's key.
- I5 No budget gets smaller. A name that the common launch does not reach gets its full 20,000 samples, then Veil.
- I6 For Veil, Raven reads the same model as with 0.35.0, or gives no verdict.

**Why I1 holds for refute.** `--invariants A B` stops at the first violation, so it cannot serve names that should all be violated. `--witnesses` does not stop. Run, 4 threads: the smallest sample budget in which a name is reached is the same for a common and a single launch (233, 31 and 141 samples in two models), and one and four threads return the same first event. So if the first 1,000 samples contain no error and reach `not(P)`, the single search meets the same violation before any error. An error in any member ends the common launch with exit 1 (run), and then nobody uses it.
One exception was found: a state that holds `Int` or `Nat` cannot be printed by Raven, so a single refute ends with "malformed trace" (`formal/verdict.odin:39`). Files with one of these words are not grouped.

**Why I1 holds for simulation.** `quint run --invariants A B` checks their conjunction over the same full budget. Exit 0 means that each held in each sample.
## 4. Common launch for refute
`formal/discover.odin` has 968 lines, so new code goes to **`formal/together.odin`**:
```odin
TOGETHER_SAMPLES :: 1000
// Tool gains Witnesses and Simulations. Both are parts of kind .Tool: not listed, counted, budgeted or stored.
together_parts  :: proc(w: ^Work, quint: int) -> mem.Allocator_Error          // @(private), last call of setup_and_tool_parts
together_of     :: proc(plan: Plan, part: int) -> (group: int, found: bool)    // the group in part.after
together_names  :: proc(plan: Plan, runs: []bool, group: int, allocator: mem.Allocator) -> (names: []string, members: int, err: mem.Allocator_Error)
witness_names   :: proc(sources: []string, main_source, main: string, names: []string, allocator: mem.Allocator) -> (out: []string, err: mem.Allocator_Error)
witness_report  :: proc(text: string, names: []string, samples: int, allocator: mem.Allocator) -> (seen: []int, ok: bool)
```
- `together_parts`: members of `.Witnesses` are `.Refute` parts with equal path, module, init, step and seed. At least two are needed. The group's `path`, `module` and `config` are those of a member. It needs the tool part Quint; each member gets the group added to `after`. Tools sort before every other kind, so indexes stay smaller than those of their dependants and the schedule does not change. `Order` ends with `local`, which keeps several groups of one path apart.
- `witness_names`: the names that are in `values` of the module `main` in the main file (`scan_quint`), or none if any source has the word `Int` or `Nat`. `main` is the option or the file name without `.qnt`. This replaces the definition check of a single refute for these names; imported names go the single way.
- `witness_report`: for each name exactly one line `not(NAME) was observed in N trace(s) out of S explored (` with `S == samples` and `0 <= N <= S`. Anything else: `ok = false`.

**`cli/refute_together.odin`** (add it to the list in `cli/reuse_identity.odin`):
```odin
Witnessed :: struct {name: string, traces: int}
refute_together :: proc(request: formal.Request, settings: Veil_Settings) -> (seen: []Witnessed, samples: int) // command arena; empty when undecided
```
It takes its own `veil_run_directory` and `veil_snapshot`, resolves Quint with `veil_quint`, and starts through a variant of `refute_run` whose stdout is a file in that directory:
`quint run SPEC --backend rust --no-invariant --max-samples min(samples,1000) --max-steps N --seed N --n-threads 4 --verbosity 2 --witnesses "not(A)" "not(B)" ...`, then the selectors. Fewer than two usable names: no launch. Exit code not 0: empty. A problem prints one line `raven: the common search decided nothing: REASON` and is no error.

`refute_request` (`formal/engine.odin:113`) takes names up to the first option and `--witnessed FILE`. Invalid or repeated names and a second `.qnt` stay usage errors (exit 2). `cmd_refute`:
1. One name, no `--witnessed`: today's code, moved unchanged into `refute_one`.
2. `--witnessed FILE` (for `raven verify`): run `refute_together`, write one reached name per line, exit 0.
3. Several names: `refute_together`, then in the order given `violated A: simulator, reached in 9 of 1000 traces, seed 42`, or `refute_one` with a fresh directory. All names are handled; the exit code is the first one that is not 0.
## 5. Model parts

Simulated models now type check before running so Raven can check their choice product. See the [slow model migration](raven-slow-models.md).

**Typecheck.** A model part with a simulation or directed runs first tries its steps without `raven quint check`. If any step fails, including an incomplete trace set, Raven empties the log, removes `D/random` and `D/runs`, and runs today's steps from the start. The log, the exit code and the failing step are then those of today. Parts that only type check are unchanged. `verify_starter` is unchanged.

**Several configurations.** A `.Simulations` group has `.Model` parts that simulate, have no `traces` (a replay needs the trace files of its own model) and have equal path, module, init, step, samples, steps and seed. Its launch is today's `quint run` step with `--invariants` and the distinct invariants. After exit 0 a member skips its simulation and runs only its directed runs.

Runner, in `cli/verify_steps.odin` and `cli/verify_run_posix.odin`:
```odin
Together :: struct {names: []string}  // by part: what a finished group decided; command arena
short_steps :: proc(part: formal.Part, plan: formal.Plan, dirs: []string, index: int, raven: string, odin_env: []string, decided: Together) -> (steps: []Step, short: bool)
```
- `part_steps` stays the definition of a check and the input of the key (`step_inputs`). `short = false` returns `part_steps`. For a decided refute the list is empty and the log says `violated NAME: simulator, reached in the common search of PATH`.
- `Running` gets `short: bool`. Both places that learn a failure (`after_step` and `advance`) go through one procedure that repeats once when `short` is set.
- At the start of a group the runner calls `together_names` with `run_parts`. Fewer than two members: no steps. The steps are `raven quint refute PATH NAMES... --main --init --step [--seed] --witnessed D/witnessed`, or the `quint run` above.
- At its end: exit 0 and, for witnesses, a file whose lines are all requested names, else nothing. `finish_part` always reports a group as passed.
- `part_env_policy` (`cli/verify_environment.odin:36`) gives both group tools the policy of `.Refute`, so the launch sees the environment that is in the keys. `verify_after_part` still captures the inputs again after each member.

**Keys do not count tools.** Today `verify_part_inputs` (`cli/verify_reuse.odin:324`) numbers `@need%d` and `need.%d` by the position in `part.after`, tools included, and `after` is sorted with tools first. A group would move the extraction of a member from `need.1` to `need.2`, and its stored pass would be lost. So:
- The loop skips tools first and numbers the other needs from 0 with a counter of its own. Tools get no entry in `dirs`: of the kinds that have a key, only `.Replay` reads `dirs[need]`, and only for `.Build` and `.Model` (`cli/verify_steps.odin:184`).
- Both numbers come from that counter, so the argv of a replay (`@needN/runner`) is as stable as the digest.
- `input_name` (`cli/verify_reuse_list.odin:109`) finds N by counting the needs that are not tools, in the same order. One small procedure `part_need(plan, part, n) -> (need: int, found: bool)` in `cli/verify_reuse_list.odin` does it; an N out of range still returns the tag.
- This renumbers every key once. No pass is lost by it, because Raven's changed sources already change every key.
## 6. Quint 0.35.1
Evaluator: v0.8.0, as before (run). Veil's Lean 4.35.0, elan 4.2.4 and the default `moreLeanArgs` line are unchanged (read). There is no mise lock file.

**Reading the model (G4).** `--flatten=false` also writes one module only. Run on all 16 specs: the modules of `quint typecheck SPEC --out T`, plus the `q::` definitions that `quint compile --out C` has in its main module, plus all other fields of `C`, are **equal as JSON** to the file that 0.35.0 wrote. So `cli/check.odin` starts both, in this order, and `formal` joins them:
```odin
joined_model      :: proc(compiled, typechecked: string) -> (model: Quint_Object, problem: string) // formal/together_model.odin
wrapper           :: proc(..., modules := "")   // the typecheck text; "" means that compiled already has every module
refute_definition :: proc(compiled, name: string, modules := "") -> bool
```
`joined_model` refuses errors in either file, a missing or repeated main module in `T`, a `q::` name in `T`, and anything but definitions named `q::` as additions. The caller reports `no verdict`. The cost is one more start for each Veil check, 2.3 CPU s here; section 9 names the cheaper form.

`quint_verdict` accepts the new fields `exploredTransitions` and `diameter` already. `QUINT_VEIL_CHECKERS` does not reach Veil (`veil_environment` passes a fixed list); Raven's own hold of the checkers stays.

**Old state.** The version is part of the Veil directory name, so a 0.35.0 installation is neither used nor changed: the existing hint and exit 3, until `raven veil install`. Quint 0.35.0 on PATH is refused with `Veil requires Quint 0.35.1 (found "0.35.0")`. Stored passes: the key has Raven's own sources, the version text and the content of the Quint binary and the evaluator, so no old pass matches.

**Places.** `mise.toml:7`, `cli/veil.odin:10`, `README.md:382,418,502`, `tests/veil_cli.py`, `tests/veil_fixture.py`, `tests/shared_passes.py:250`, `tests/lean_audit.py:765`, `tests/veil_real.py:442`, `tests/adversarial/cli/fake_tool.py:109`, `tests/cli/main.odin:53,657,676`. The extra `typecheck --out` also belongs in the recorded calls of `tests/adversarial/cli/expected.json` (R13, R16 to R22), which `test:adversarial-cli` and P11 of `test:project-verify` read. Measurements and recordings made with 0.35.0 keep that number (`impl-plans/`, `docs/migration/`, `formal/veil_testdata/README.md`). README line 418 is such a measurement: say so there. Add a dated line to `docs/migration/raven-veil.md`.
## 7. Boundaries, ownership, failure
`formal` stays free of IO and has the decisions; `cli` starts processes. No new import edge, no thread, no foreign code. All new memory belongs to the command arena or to the `allocator` argument; results are published only when complete.

| Failure | Result |
| --- | --- |
| Common launch: error, signal, no output directory, changed output text, colour codes | undecided; each member as today |
| Raven is interrupted during a group | as for any tool part; no pass was stored |
| The model changes after the common launch | the second capture differs from the key: no pass is stored (`cli/verify_reuse.odin:533`) |
| `typecheck` fails after `compile` passed | `report_quint_error("typecheck", ...)`, exit 3 |

Lean and Quint: nothing new. The schedule model (`specs/verify_schedule.qnt`) covers a group as one more part that always passes. The new decision has no state and no arithmetic: a member is decided iff exit is 0, its line is valid and N > 0. A table test covers it.
## 8. Tests: `tests/quint_once.py` (new)
A scripted `quint` logs each start and answers by rules from a control file. Expected starts come from sections 3 to 6, never from Raven's output. `--version` is counted apart. Each test has its own HOME, build root and `RAVEN_VEIL_HOME`.

| | Test | Expectation |
| --- | --- | --- |
| T1 | model with 4 refute names, all reached | 1 `run` for the model, 1 with `--witnesses`, 0 `typecheck`, 0 single searches; 4 refute passes stored. Second run: 0 starts. Fifth name added: 1 single search, 4 reused |
| T2 | one of 4 names reached in 0 traces | 1 single search for it with 20000 samples, then Veil; the others none |
| T3 | common launch: exit 1, signal, missing line, line twice, other total, N above total, colour codes | 4 single searches; exit, printed result and log of each part equal those of a run with one name per configuration |
| T4 | a name from an import; `Int` in an imported file; another `init`; `verify` beside `refute` | not in any `--witnesses`; a `verify` name never is |
| T5 | model part: passes; simulation fails; type error; too few traces | 1 start; then `run, typecheck, run`; `run, typecheck` with the exit code of typecheck; repeated. Logs equal today's steps |
| T6 | three configurations, two invariants, equal settings; then one violated; then one with a replay | 1 `--invariants a b`; then each alone and only the violated one fails; the one with traces runs alone |
| T7 | CLI: several names; `a a`; `a 1b`; `a other.qnt`; one name | results in order and first bad exit; exit 2 without a start for the three bad forms; one name: starts and output as in `veil_cli.py` `refute` |
| T8 | installed 0.35.0 home only; Quint 0.35.0; version text changed after a pass | hint, exit 3, home unchanged byte for byte; refused; model and refute parts run again |
| T9 | **real Quint**: models with a rare violation and with an error, found names against single searches; a type, effect and mode error | each name that the common launch reaches is violated alone; `quint run` and `quint test` refuse all three |
| T10 | model that imports an extracted model (fixture shape of `u15` in `tests/verify_reuse.py`): refute names 1, 2, 1; then model configurations with equal settings 1, 2, 1; then a changed Odin source with `--list` | each step to 2 runs only the new member, by its single way, and reuses the old one and the extraction; each step back to 1 starts nothing; `--list` names `part extraction specs/e.qnt` as the change for the refute and the model part |

Unit tests in `formal/together_test.odin`: a table for `witness_report` and `witness_names`; groups of `discover` with unequal seed, init and module; `joined_model` on a small recorded model with an import: wrapper text from the two 0.35.1 files equals the one from the file that 0.35.0 wrote; each refusal of section 6.

Controls through `fault_controls.gate` (anchors always, run with `ODIN_CHECK_CONTROLS=1`): C1 `N > 0` becomes `N >= 0` → T2. C2 the exit code of the common launch is ignored → T3. C3 a short failure is not repeated → T5. C4 `Int` is not looked for → T4. C5 `joined_model` returns `compiled` → unit test. C6 the seed is left out of the group → unit test. C7 the counter of section 5 counts tools again → T10.
```toml
[tasks."test:quint-once"]
depends = ["test:prepare", "test:formal-unit"]
description = "One start of Quint for several properties: launches, repeats, stored passes, version change and mutants"
run = "python -B tests/java_free.py python -B tests/quint_once.py"
```
and `"test:quint-once"` after `"test:one-owner"` in `[tasks.test] depends`. The gate of this slice also names a mise task `typecheck`, which Raven does not have: add it as real `odin check` runs without code generation.
## 9. Measure only: a stored type check
Do not build it. `quint_evaluator simulate-from-stdin` takes one JSON object `{parsed, source, nruns, nsteps, ntraces, nthreads, stopping_observations, seed, mbt, verbosity}` (read). Upper limit from section 1: `run` with one sample costs 2.36 CPU s, `typecheck` 2.30.
Method: a private `QUINT_HOME` whose `rust-evaluator-v0.8.0/quint_evaluator` is a small script that saves stdin and starts the real program. Run each of Raven's models that simulates once through Quint, then give the saved input to the real evaluator. Record for each model CPU and wall time of both, the size of the input, and whether status, seed and trace agree.
Risks to judge: the interface is internal and has no version number; Raven would have to build `parsed` itself, with the added definitions; Quint's own checks of the result would be lost. Expected recommendation: no, and ask Quint for a command that takes a type-checked file. The numbers decide.

**Left open:** the cheaper reading of 0.35.1 (`compile --flatten=false` plus `typecheck` avoids the flattening, but lost parameter types in 2 of 16 wrappers); `--version` and `veil status` before each check (0.26 CPU s for the first); common launches for directed runs of several configurations (4 uses); removal of an old Veil directory, which the user does by hand.

Gekko gaps: none, this slice has no graphics. Nothing duplicated between Emaki and Bukko was seen here.
## 10. Implementation
Run the prebuild type check after each edit. Measure only while `notes/slots/count` is not 0, and write the load beside each number.
1. Before any edit: CPU and wall time and starts of `raven verify` in a scratch project with `specs/tab_focus_spec.qnt`, its extraction, and the refute names `never_ready`, `never_stale_dropped`, `never_refocused`; once with a fresh store and once with `RAVEN_VERIFY_FRESH=1`.
2. With 0.35.0, record the small import model for `joined_model` and, for each spec in `specs/`, the verdict and state count of `raven quint verify --invariant safe` and the result of `quint run --seed 42`.
3. `formal/together.odin`, the two tools in `formal/discover.odin`, `refute_request`; unit tests.
4. `cli/refute_together.odin`, `cmd_refute`, usage text in `cli/quint.odin`, list in `cli/reuse_identity.odin`.
5. Section 5: first the numbering of needs (`verify_part_inputs`, `part_need`, `input_name`), then the steps, the runner and the environment policy. `cli/verify_run_windows.odin` needs no change.
6. T1 to T7, T10 and the mise task. Existing tests that count or record starts change only in the `typecheck` starts; no refusal, exit code or other call is removed or changed. Measure step 1 again. This ends part 1.
7. Part 2: `joined_model`, `wrapper`, `refute_definition`, `check.odin`. The scripted tools (`veil_cli.py`, `fake_tool.py`, `tests/cli/main.odin`) must answer `typecheck --out` with the modules of the fixture without `q::`, and `compile` with the main module.
8. The places of section 6, then T8 and T9. Use `mise install` for 0.35.1.
9. Private Veil: `RAVEN_VEIL_HOME` in the Raven output directory. The path may not hold a space: use `/.vol/DEVICE/INODE` on macOS as `tests/shared_passes.py` does, or a link as `plain_link` in `veil_real.py`. To save the download, copy the 0.35.0 directory there with `cp -cR` under the new name without `.raven-ready`, then run `raven veil install`; if that fails, install from nothing. Never write to `~/.cache/raven/veil` or the directory named in `~/.config/raven/config.toml`.
   The gate's tasks `test:quint`, `test:project-verify` and `test:veil-cache` need this installation: put `RAVEN_VEIL_HOME` into the ignored `mise.local.toml` of the checkout and name the path in `implementation.md`. Do not put `RAVEN_TOOL_QUINT` there: it overrides the lookup on PATH that `test:cli` tests (`tests/cli/main.odin:448`). The `path:` tool entry already puts 0.35.1 on PATH.
10. Repeat step 2 with 0.35.1 and list every difference in verdict or state count. A difference stops the slice until it is explained.
11. Section 9. Then README (several names, versions), the skill `raven-quint` in both directories (identical bytes), and `implementation.md` with the numbers.
12. Run `check.py --base`, `verify:packages`, `verify:tidy`, `test:cli`, `test:verify-reuse`, `test:project-verify`, `test:quint`, `test:veil-cache`, `typecheck`, `test:quint-once`, `test:quint-once` with `ODIN_CHECK_CONTROLS=1`, and, outside the gate, `test:adversarial-cli`, `test:veil`, `test:shared-passes` and `test:one-owner`. Never start `mise run test`.
