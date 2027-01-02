# Slow Quint models: report, check before the run, and limit

Base 9c689bf. Scope: points 1 to 3 of Raven issue 2. Points 4 (a proposal to Quint) and 5 (an own
evaluator) are not part of this slice. "Run" means tried for this design on macOS arm64 with Quint
0.35.1, ten cores, load 43 to 50. "Read" means taken from a source.

## Owner correction

The primary limit is 1,000 retried combinations, independent of processor time.
Raven checks two cases in Quint's typechecked step. A bounded exhaustive probe
can confirm an early end over the limit. Independently, a guard below known
retried choices it does not read can exceed the structural limit even when
another action is enabled. The diagnostic gives the guard, the independent
factors, and how to move the guard above the choices. It states the cost
conditional on rejection. The guard check does not establish reachability,
guard frequency, or a whole-step deadlock. If the analysis cannot determine
the product, it reports it as unknown. The time limit is a safety net.

Set `time.combinations` for the project or `time.parts["model PATH"].combinations`
with a reason for one model. Positive values have no policy ceiling. The
analysis uses saturating 64-bit products, so values above the largest
representable product have the same effect as that maximum. The effective
combination limit participates in simulated models' pass keys. A common
simulation is used only when its active members have the same combination
limit. Rate, time limits, and reasons retain their existing reuse behavior.

The model template demonstrates a terminal idle operation recorded for replay, values
chosen after an action's guard, and a step bound derived from the longest useful run.
The focused check exercises that template. D6 through D10 remain open.

S1 fails before the full simulation. A common simulation propagates a confirmed excess
to its members as it does a timeout. Members with different combination limits run separately.

## 1. Verified gap

| | Gap | Where |
| --- | --- | --- |
| G1 | The simulation step is `quint run ... --verbosity 1`. Quint prints `[ok] No violation found (1918ms at 521 traces/second).` into the part's log and Raven never reads it | `cli/verify_steps.odin:204` |
| G2 | The time budget judges a part only after its last process ended. A model that needs hours holds its slot for hours | `cli/verify_run_posix.odin:304`, `formal/budget.odin:34` |
| G3 | The runner waits in a blocking `waitpid(-1)`. Children stay in Raven's process group, so there is no group to end | `cli/verify_run_posix.odin:224`, `:477` |
| G4 | Nothing looks at the step before the run. The short route leaves out `raven quint check`, and that command does not keep Quint's output | `cli/verify_steps.odin:234`, `cli/quint.odin:145` |
| G5 | `time.parts` takes only `limit` and `reason`, and requires `limit` | `cli/verify_config.odin:217` |

Cause (read, Quint's evaluator, `nondet.rs`): when the body of `nondet x = oneOf(S)` is false and S
has fewer than 100 elements, the other values of S are tried. Nested choices multiply.

**Measurements that decide the design (run)**

| Question | Result |
| --- | --- |
| Slow form, 442,368 combinations, 1, 2 and 4 samples | about 1.35 processor seconds for each ended run |
| Same form with `--n-threads 1` and `10`, 4 samples | 6.74 and 6.77 processor s, 16.9 and 17.1 s elapsed: it gets no faster with threads |
| Elapsed against processor time of one trace of the slow form under this load | 5.46 s against 1.35 s: elapsed time alone is wrong by a factor of 4 |
| Repaired form, 1000 samples of 60 steps | 1.9 s, 521 traces per second, with that load |
| `quint run --no-invariant --max-samples 1 --verbosity 2`, slow and repaired | `Trace length statistics: max=3, min=3` and `max=61, min=61`: the statistics tell them apart |
| Small form with four sets of 12 (20,736 combinations) | trace length 3, and 61 when repaired; about 0.6 processor s, nearly all of it start-up |
| Four sets of 20 (160,000 combinations) inside an action, guard before the choice and guard after it, 10 samples | 82 and 5 traces per second: a false guard in `all` keeps the choice from being tried |
| Five sets of 12 (248,832 combinations) | 0.12 processor s for each ended run |
| `quint run` on the JSON of `quint typecheck --out` | refused: it parses only Quint source |
| `quint typecheck --out` of the slow form | 1.3 to 1.5 processor s, 516 KB |
| Process limit `RLIMIT_CPU` of 3 s set before `exec` in a new process group | the evaluator ends with SIGXCPU, Quint reports it and exits 1, the group is gone |

`setpgid` by a parent is refused once the child has called `exec`, and `core:os` offers no hook
before it. A child therefore has to make its own group (section 5).

## 2. User journey

```text
$ raven verify
combination limit exceeded for model specs/quota.qnt: step chooses from 442368 combinations (…), above 1000; probe ended after 2 of 60 steps with no enabled action found
  add an idle step for an ended run, or choose values inside the action that uses them, after its guards
FAIL    model specs/quota.qnt (1.4 s)
raven verify: 0 passed, 1 failed, 0 blocked, 0 unresolved, 0 skipped
raven verify: 1 ran, 0 reused
combination limit exceeded for model specs/quota.qnt: step chooses from 442368 combinations (…)
failed model specs/quota.qnt: exit 1, log ...
```

A model that ends, but slowly:

```text
warning model specs/upload.qnt: 2.0 traces per second (1000 samples, 500.0 s), below 20
```

The author repairs the model, or records why it may stay slow:

```json
{"version": 1, "time": {"parts": {
  "model specs/upload.qnt": {"rate": 1, "stop": 1800, "combinations": 20000, "reason": "The larger product is intentional."}}}}
```

`time.parts` is the one place for exceptions. It already has labels, a required reason and a check
for labels that match nothing. As before, a `time` object also makes slow parts fail.

## 3. Invariants

- **I1** A rate warning needs measured processor time. Processor time unknown: no warning.
- **I2** An early-end combination failure needs a known product on the failing path and an exhaustive probe. A structural guard failure needs a known product of independent retried choices above a potentially rejecting guard.
- **I3** Warnings never change an exit code, a stored pass or a key.
- **I4** A stopped model fails, is never stored, and its process group is ended.
- **I5** When Raven ends by INT, TERM or HUP, the groups it made end too.
- **I6** Quint's retry limit is never set or changed. `QUINT_*` stays as the user gave it and stays in the key.
- **I7** Analysis that gives no answer leaves the simulation verdict to the ordinary run and the time safety net. Probe time does not spend the simulation limit.

### Reuse identity

`stop`, `rate`, `limit` and `reason` stay **out** of the key. The effective `combinations` value belongs in the key for a simulated model. A stored pass says that the property held
in a complete run. Rate and time settings leave that statement intact. A run that stops stores nothing. A raised `stop` runs a previously stopped model again because there is no pass.
This is today's rule for `limit` (B6 in `tests/verify_budget.py`). A reused part was not measured, so it
prints no warning; `--fresh` measures it. The new arguments of the check and probe steps are in the key
through `part_steps`, like all others. They depend on the model configuration and not on `time`.

## 4. The three decisions

### 4.1 Rate

`used = min(simulation time that Quint prints, processor time of that process tree)`; rate = samples / used.
Warn when `used >= 10 s` and the rate is below 20 (or the model's `rate`).

How false warnings are avoided:

- **Loaded machine.** Waiting for a processor adds elapsed time and no processor time, so the smaller
  value does not grow with the load. It is the rule `time_verdict` already uses.
- **Short runs.** Below 10 s used nothing is said. 1000 samples need 50 s at 20 per second, so a run of
  ordinary size is judged only when it matters.
- **Remaining error.** Processor time includes Quint's start, about 1.3 s. For a run just above 10 s on a
  loaded machine the rate reads up to 13 percent low; for 50 s it is under 3 percent.
- **Threads.** If a later Quint uses several processors, processor time exceeds elapsed time and the
  smaller value is elapsed time, as the user sees it.

Only a successful `quint run` of the model is judged. The probe, `quint test` and refutations are not.
A common launch for several configurations is judged once, as `model PATH`.

### 4.2 Check before the run

**Input.** `raven quint check` already starts `quint typecheck`. For a simulated model it now keeps the JSON
with `--out` and reads the step from it. Raven does not parse Quint source and searches no text in it.

**Cost, stated openly.** The short route of `raven-quint-once` left this step out, because `quint run` type
checks again. Quint offers no output before the run otherwise, and `quint run` does not accept the JSON. A
simulated model that really runs therefore costs one more start, 1.3 to 1.5 processor s here. Reused
models pay nothing and a common launch pays once. In return, a failing simulation is no longer repeated.

**Static part** (`formal/choices.odin`). Follow the configured step through definitions, in the order Quint
evaluates it:

| Form | Combinations |
| --- | --- |
| `nondet x = oneOf(S)`, then body | size of S times body; factor 1 when S has 100 or more elements (Quint tries one value) |
| other `let`, call of a named action | body |
| `any`, `if`, `match` | largest branch |
| `all` | arguments up to and including the first that can be false; after a false guard nothing is tried |
| everything else | 1 |

Sizes are known for bounded literal `Set(...)` (equal literals count once), `a.to(b)` with representable
integer constants, `Bool`, `tuples`, and a parameterless `pure val` or `val` that is one of these.
Any other set marks the product unknown. The product saturates at `max(u64)`. A report based on a
branch maximum alone is advisory. To reject the model, the same product must be reached on each
failing path considered by the analysis and no choice can skip alternatives under the effective
Quint retry threshold. For `all`, a later possible failure can make a prefix product inconclusive.

The step is *always enabled* when it only assigns, or when an `any` has such a branch, an `all` has only
such arguments, or both branches of an `if` are. Then no state lacks an enabled action.

**Large** is 1,000 combinations. Measured cost is 0.3 to 3 microseconds per combination, so 1,000 cost at
most about 3 ms per exhausted search. Several guards or expensive guard evaluation can still take longer, which the rate and time checks cover.

**What static reading cannot decide.** Whether a state without an enabled action can be *reached* is a question
about the transition system. Raven does not guess. When the product is large and the step is not always
enabled, a **probe** runs first: one sample, the configured steps, init, step and seed, no invariant, at most
10 s of processor time.

| Probe | Result |
| --- | --- |
| Ended after fewer steps than configured | fail before full simulation when the product is established on the failing path and the choices are exhaustive; otherwise report an inconclusive note |
| Reached all steps | the probe establishes no early end; independently apply the guard rule and report unknown products |
| Error, signal, unreadable statistics, or over its 10 s | note that an exhaustive end at that product was not established; run the simulation |

One sample can miss a rare end. That is a missed report, not a false one; rate and limit still apply. For each guard, follow references through the typecheck table, including
local aliases, and exclude choices read by the guard or by the enclosing
branch selector. With a known independent product above the limit, fail
before full simulation even if an `any` has an always-enabled branch or a
probe reaches its step bound. Choices below the guard do not contribute.
Unknown references and set sizes cannot establish a structural failure.

### 4.3 Limit

| Value | Default | With `"limit": 480` for the part | With `"stop": N` |
| --- | --- | --- | --- |
| stop, processor time | 3 x 300 = 900 s | 1440 s | N |
| elapsed time, for a process that hangs | 4 x stop | 4 x stop | 4 x N |

- Derived from the budget: `stop = 3 x effective limit`. Between 1 and 3 times the limit the part completes and
  Raven reports it as slow with a measured proposal, as today. Above that, waiting has no use.
- Processor time decides, so a loaded machine does not stop a healthy model. Elapsed time is only the net for
  a process that waits for ever.
- It applies to `.Model` parts and to a common simulation (`.Simulations`). Other kinds do not change.
- It applies without a `time` object too: a stopped run has no verdict, so the part cannot pass.
- The likely cause is one of three texts: a large possible product, an unknown product, or large sets and values in the invariant and actions when the probe found no large product.

## 5. Boundaries and exact API

`formal` keeps the decisions and does no IO; `cli` starts processes. No new import edge, no thread.

**`formal/choices.odin`** (new). All results use `context.allocator`, like the other IR readers.

```odin
LARGE_CHOICES :: u64(1_000)
RETRIED_BELOW :: 100

Choices :: struct {
	guard: Guard_Choices, // largest guard product, factors and location
	product: u64,    // 1 when nothing is chosen
	sizes:   string, // "6 x 6 x 4"; the factors of product in order
	open:    bool,   // a set of unknown size was left out
	enabled: bool,   // step is true in every state
	certain: bool,   // the product is reached on every failing path
	exhaustive: bool,// no encountered choice can omit alternatives
}
Probe_Answer :: enum {Undecided, Runs_On, Ended}

step_choices  :: proc(typechecked, main, step: string, retry_below := RETRIED_BELOW) -> (choices: Choices, problem: string)
choices_text  :: proc(choices: Choices) -> string                    // internal report for the runner
choices_parse :: proc(text: string) -> (choices: Choices, ok: bool)  // strict inverse
probe_answer  :: proc(text: string, steps: int) -> (answer: Probe_Answer, taken: int)
```

- `step_choices` uses `quint_json_parse`, `qobj`, `qarray`, `qstr` and `ir_id`. It cannot use `ir_read`, which
  requires `main` and `invariants`; typecheck output has neither. References resolve through `table`
  (node id to definition), never by name. The step is the definition of that name in module `main`, else
  the only one of that name in all modules, else a `problem`. Depth is at most 256 and a definition that
  is being visited gives a `problem`. Every `problem` means "no answer".
- `probe_answer` takes the last line that starts with `Trace length statistics: max=` and reads `min=`. `taken`
  is `min - 1`. `Ended` if `taken < steps`, `Runs_On` if equal, otherwise or with a second value `Undecided`.

**`formal/budget.odin`** (extended)

```odin
STOP_FACTOR :: 3
WALL_FACTOR :: 4
RATE_FLOOR  :: 20
RATE_MEASURED_MS :: 10_000

Part_Budget :: struct {
	label:  string,
	limit:  int,        // 0: not given
	stop:   int,        // 0: derived
	combinations: u64,  // 0: inherit the project policy
	rate:   Maybe(int), // nil: RATE_FLOOR; 0: no warning
	reason: string,
}
model_stop    :: proc(b: Budget, entry: Part_Budget, found: bool) -> int // seconds
combination_limit :: proc(b: Budget, entry: Part_Budget) -> u64
simulation_ms :: proc(text: string) -> (ms: i64, ok: bool)
slow_rate     :: proc(samples: int, wall_ms, cpu_ms: i64, floor: int) -> (tenths: i64, slow: bool)
```

- `time_verdict` treats an entry with `limit == 0` as not found, so an entry with only `rate` or `stop` is never
  `Stale` or `Allowed`. `print_verify_budget` uses the ordinary limit for it.
- `simulation_ms` takes the last line of the form `[ok] No violation found (Nms at R traces/second).` and
  requires all of it. Anything else: not ok.
- `slow_rate`: negative `cpu_ms`, `floor == 0` or `used < RATE_MEASURED_MS` gives false. Otherwise
  `samples * 1000 < floor * used`. Check each product before multiplying; an overflow gives false.

**`cli/process_limit_posix.odin`** (new, `#+build !windows`)

```odin
// argv that starts program in a group of its own; seconds bounds each process in it.
limited_command  :: proc(raven: string, seconds: int, argv: []string) -> []string
cmd_exec_limited :: proc(args: []string) -> int   // raven exec-limited SECONDS PROGRAM [ARG...]
group_signals    :: proc() -> bool                // install handlers; true when installed
group_signals_end :: proc()                       // end every recorded group, restore handlers
group_add        :: proc(pid: posix.pid_t) -> bool
group_end        :: proc(pid: posix.pid_t)        // SIGKILL to the group
group_remove     :: proc(pid: posix.pid_t)
```

- `cmd_exec_limited` is internal and not in the usage text. In this order: `setpgid(0, 0)`; `getrlimit(.CPU)`,
  then soft = `min(SECONDS, hard)` and hard = `min(SECONDS + 5, hard)`; unblock INT, TERM and HUP; `execve`. The
  process id stays the same, so `waitpid`, the slot lock and the log work unchanged. A failure before `execve`
  prints one line and ends with 126. Bad arguments end with 2. Dispatch it in `cli/main.odin` inside
  `when ODIN_OS != .Windows`.
- The group table is a fixed array of 64 process ids (`--jobs` allows at most 64), file private, read and written
  with atomics because the handler reads it. The handler is `proc "c"`, allocates nothing, sends SIGKILL to each
  recorded group and to its leader, restores the default action and raises the signal again. The handler stays
  out for a signal that was ignored at the start (`nohup`).
- `block_signals` and `restore_signals` (`cli/publish_posix.odin`) surround start and `group_add`, so no signal
  falls between them. The child unblocks them itself.

**`cli/verify_models.odin`** (new): the texts of sections 2 and 4, and the model's effective values.

```odin
Model_Limits :: struct {stop, rate: int, combinations: u64}
model_limits    :: proc(budget: formal.Budget, plan: formal.Plan, part: int) -> Model_Limits
model_name      :: proc(plan: formal.Plan, part: int) -> string
choices_warning :: proc(name: string, choices: formal.Choices, limit: u64, taken, steps: int) -> string
choices_note    :: proc(name: string, choices: formal.Choices) -> string
guard_warning   :: proc(name: string, guard: formal.Guard_Choices, limit: u64) -> string
rate_warning    :: proc(name: string, samples: int, used_ms, tenths: i64, floor: int, choices: formal.Choices, limit: u64) -> string
stop_message    :: proc(name: string, stop: int, hung: bool, choices: formal.Choices, limit: u64, budget: formal.Budget) -> string
```

For a common simulation `model_limits` takes the largest `stop` and the smallest `rate` of its members, and
`model_name` gives `model PATH`. `print_budget_suggestion` in `cli/verify_budget.odin` loses its file scope and
takes the key (`"limit"` or `"stop"`), so there is one writer of proposals.

**Changed**

- `Step` gains `probe: bool` and `simulates: bool`. Both stay out of `step_inputs`: the argv already differs.
- `Part_Result` gains `notes: []string` (printed again in the summary) and `stopped: string`.
- `raven quint check SPEC --main M --init I --step S --found FILE`: run `quint typecheck SPEC --out DIR/typecheck.json`
  with both streams on `/dev/null`, where DIR is the directory of FILE. On failure run today's command and return
  its exit code, so text and code stay those of today. On success write `choices_text` to FILE for a nontrivial product or when the product is unknown, remove the JSON and return 0. Without `--found`, the command is unchanged byte for byte. Running this in a
  child also returns the memory of the parsed JSON; Raven's command arena would keep it for every model.

### Ownership and failure

| Case | Result |
| --- | --- |
| JSON absent or unreadable | one line in the log, the run starts |
| JSON with an unrecognized form | mark the product unknown and run under the time limit |
| Report file malformed | as absent |
| Probe fails or is over its bound | note or nothing (4.2); the run starts |
| Limit reached in the common simulation | the group records the message. Each member **fails** with it and does not start: running each alone would repeat the cost |
| Limit reached on the short route | no repetition with the full steps |
| Raven ends by INT, TERM or HUP | handler ends the groups |
| Raven ends by SIGKILL | a group can survive until its processor limit. Before this change a child had no limit at all |
| `waitpid` fails or `run_plan` returns early | `group_signals_end` in a `defer` ends all groups |

Strings in `Part_Result` and `Step` belong to the command arena. The new code makes no thread. The process id is
removed from the table right after `waitpid` returned it, before anything else can reuse it. Windows has no
project mode, so nothing is added there.

## 6. Lean and Quint

Nothing new. The schedule model (`specs/verify_schedule.qnt`) already covers the only state change: a running part
that ends as failed. The new decisions are pure comparisons of bounded integers without state; table tests check
their borders and overflow.

## 7. Files

| File | Change |
| --- | --- |
| `formal/choices.odin`, `formal/choices_test.odin` | new |
| `formal/veil_testdata/choices-slow.json`, `choices-idle.json` | new: real `quint typecheck --out` of the two small models, about 30 KB each |
| `formal/budget.odin`, `formal/budget_test.odin` | stop, rate, tables |
| `cli/process_limit_posix.odin`, `cli/verify_models.odin` | new |
| `cli/verify_run_posix.odin`, `cli/verify_steps.odin`, `cli/verify.odin`, `cli/verify_budget.odin`, `cli/verify_config.odin`, `cli/quint.odin`, `cli/main.odin` | as above |
| `cli/reuse_identity.odin`, `tests/reuse_identity.py` | the two new `cli` files in the source identity and in the one-byte edits |
| `tests/slow_models.py`, `tests/fixtures/slow_models/`, `docs/templates/bounded_model.qnt` | terminal and guard pairs, plus a tested template |
| `tests/quint_once.py` | expectations of T1, T5, T6 (section 9, step 9) |
| `mise.toml` | new task and its entry in `[tasks.test] depends` |
| `README.md`, `.claude/skills/raven-quint/SKILL.md`, `.codex/skills/raven-quint/SKILL.md` | texts of section 8.4; the two skills stay byte-identical |
| `docs/migration/raven-quint-once.md` | one line: simulated models type check again, see this file |
| `impl-plans/raven-slow-models.md` | measured results and gaps |

**Gekko gaps:** none. This slice has no window, graphics or input code, and no code shared with another product.

## 8. Acceptance

### 8.1 Models

`slow.qnt`, module `slow`. Expected numbers come from the text: four sets of 12 are 12^4 = 20,736 combinations; `x`
goes 0, 1, 2 and then no action is enabled, so each run has 2 steps.

```quint
module slow {
  var x: int
  pure val D = 1.to(12)
  action init = x' = 0
  action use(a: int, b: int, c: int, d: int): bool = all { x < 2, a + b + c + d > 0, x' = x + 1 }
  action step = {
    nondet a = oneOf(D)
    nondet b = oneOf(D)
    nondet c = oneOf(1.to(12))
    nondet d = oneOf(D)
    use(a, b, c, d)
  }
  val safe = x <= 2
}
```

`idle.qnt`, module `idle`, differs only by `action rest = all { x >= 2, x' = x }` and `action step = if (x >= 2) rest else {`.
For the limit the test writes a copy of `slow.qnt` with a fifth set: 248,832 combinations.

### 8.2 `tests/slow_models.py`

Standard library; `Lab` of `verify_reuse.py`; own HOME, build root and slots; at most three cases at a time; a time
limit for each child. S1, S2 and S4 use the real Quint. S3 uses real typecheck output and a scripted check of the inherited processor limit and SIGXCPU handling; the others use a scripted Quint.

| | Case | Expectation |
| --- | --- | --- |
| S1 | slow form, 20 samples | exit 1 with `20736`, `12 x 12 x 12 x 12`, `after 2 of 60 steps` and both repairs before failure and in the summary; no full simulation |
| S2 | repaired terminal model, the template, and a large-product probe that reaches the configured bound | exit 0, no diagnostic; the template terminal test recognizes idle |
| S3 | state-dependent sets and the default stop derived from a one-second budget | exit 1; `stopped`, processor limit and unknown product |
| S4 | passing repaired model again; then with `rate` and `stop` added | second and third run: `0 ran, 1 reused`, no start of Quint |
| S5 | scripted simulation with a short measurement floor compiled into the test binary | rate warning at the part and in the summary, exit 0; the pass is stored and reused |
| S6 | same output line with `60000ms`, almost no processor time (loaded machine) | no warning |
| S7 | S5 with `"rate": 5`; then `"rate": 0` | no warning |
| S8 | scripted simulation that sleeps and has a sleeping grandchild that ignores TERM; `limit` 1 | stopped by elapsed time after 12 s; child and grandchild are gone within 5 s |
| S9 | TERM to Raven while S8 sleeps | Raven ends by TERM; child and grandchild are gone within 5 s |
| S10 | two configurations with equal settings, common simulation over its limit | one start of the simulation; both members fail with the cause |
| S11 | `raven.json`: `stop` or `rate` without reason; blank reason; `stop` below the limit; `rate` 20 and -1; either key for a `proof` label; an entry with only a reason | exit 2, the message names the key, no start |
| S12 | the environment the scripted Quint sees, with and without `QUINT_RETRY_NONDET_SMALLER_THAN=7` | unset, or 7, in every start |
| S13 | slow and repaired guards, with an always-enabled idle action | 1,331 unrelated combinations rejected before a model run; moving choices below the guard passes |
| S14 | exact, lower, large and equivalent effective overrides | equality passes, tightening invalidates a stored pass, and an equivalent effective limit reuses |
| S15 | shared simulations with equal or distinct per-configuration policies | equal limits share and propagate a failure; distinct limits receive their own verdicts |

"Gone" means: the process ids that the script wrote no longer exist. Wait for that state with a deadline, never
with a fixed sleep.

Unit tests in `formal`: the recorded slow form gives 20,736 with `enabled == false` and the template gives no large product; hand-written JSON for a guard
before the choice (1), a set of 100 (factor 1), an unknown set (`open`), an always enabled branch, a recursive
definition (`problem`) and saturation; `choices_parse(choices_text(c)) == c` and refusals; `probe_answer` for 3, 61,
missing and repeated lines; `simulation_ms`; `slow_rate` at 9,999 and 1,000 ms, at exactly 20 per second, with
`cpu_ms` -1 and at `max(int)`; `model_stop` for 300, 480, a given stop and overflow.

### 8.3 Mutation controls

Through `fault_controls.gate`: anchors always, builds only with `ODIN_CHECK_CONTROLS=1`.

| | Mutant | Rejected by |
| --- | --- | --- |
| K1 | `probe_answer` gives `Ended` for a run that reached all steps | S2 |
| K2 | `group_end` signals only the leader | S8 |
| K3 | `slow_rate` uses elapsed time alone | S6 |
| K4 | a stopped member of a common simulation runs again | S10 |
| K5 | a warning drops the stored pass | S5 |
| K6 | over-limit guards are allowed to run | S13 |

### 8.4 Texts for authors

Skill, in `raven-quint`, and the same in README under the time limits:

> Every model that can end needs an idle step: when no action is enabled, Quint tries every combination of the
> values chosen before, and it does this at the end of each run. Write
> `action step = if (ended) idle else any { ... }`, where `idle` assigns every variable its old value. Choose
> values inside the action that uses them, after its guards:
> `all { phase == "Ready", { nondet v = oneOf(VALUES) use(v) } }`. Do not choose all values at the top of `step`.
> `raven verify` enforces the combination limit and names the product and the repair. Do not lower
> `QUINT_RETRY_NONDET_SMALLER_THAN` to get a faster run: with 0 a run ends at its first bad choice and explores less.

README also gets: the rate of 20, `rate`, `stop` and its default, that processor time decides, and that warnings
and limits do not affect reuse.

### 8.5 Task

```toml
[tasks."test:slow-models"]
depends = ["test:prepare", "test:formal-unit-build"]
description = "Check slow Quint models, safety limits, process cleanup, reuse, and the bounded model template"
run = [
  ".raven/formal-unit -tests:choice_analysis_boundaries,choices_from_typechecked,probe_statistics,model_budget_boundaries",
  "python -B tests/java_free.py python -B tests/slow_models.py",
]
```

The focused task and the full formal unit suite use the same test binary. The focused task selects four tests at runtime.
Add `"test:slow-models"` after `"test:quint-once"` in `[tasks.test] depends`. The fixture binary shortens the sampling floor only for S5 and S7. The ordinary formal tests still exercise the 10-second boundary. S8 uses a real 12-second elapsed backstop.

## 9. Implementation instructions

Run the type check after every step. Build only for steps 10 to 12.

1. `formal/budget.odin`: constants, fields, `model_stop`, `simulation_ms`, `slow_rate`; `time_verdict` ignores an entry
   without `limit`. `budget_test.odin` uses positional literals for `Part_Budget`: give them field names.
2. `cli/verify_config.odin`, `time_config`: read `stop` (positive), `rate` (0 to 19) and positive
   `combinations`. Apply the existing `limit` rule when `limit` is given. Require a reason and at least
   one setting in a part entry. `stop` must be at least the effective time limit and `stop * 4000` must fit
   in `i64`. `stop`, `rate` and per-model `combinations` need a label that starts with `model `.
3. `formal/choices.odin` and its tests. Make the two JSON files with `quint typecheck` from the fixtures. They must not
   contain a local path.
4. `cli/process_limit_posix.odin` and the dispatch in `cli/main.odin`. Read `supervise` in
   `cli/builds_odin_posix.odin` first and follow its handling of masks and saved actions.
5. `cli/quint.odin`: the `--found` form of `check`. Parse only the exact options; anything else stays the usage error.
6. `cli/verify_steps.odin`:
   - a simulated `.Model` has the steps check with `--found D/choices`, probe, simulation, directed runs. A model that
     does not simulate keeps today's steps and today's check argv;
   - the probe is `quint run PATH --main M --init I --step S --no-invariant --max-samples 1 --max-steps N --seed SEED
     --n-threads 1 --backend rust --verbosity 2`;
   - `short_steps`: with a decided common simulation skip the first three steps and return `short = true`; a simulated
     model otherwise returns all steps with `short = false`; a model with only directed runs is as today;
   - `group_steps` for `.Simulations` returns check, probe, simulation.
7. `cli/verify_run_posix.odin`:
   - `Running` gains `step_start`, `step_cpu_us`, `bound` (seconds), `limits`, `choices`, `notes`, `stopped`;
   - `advance` consults `D/choices` and the effective combination limit before any probe. A structural guard failure
     can reject without probing. For `.Model` and
     `.Simulations` it starts `limited_command(...)` between `block_signals` and `restore_signals`, then `group_add`.
     `bound` is the processor time left of `stop` (at least 1), and for the probe at most 10. The log header
     keeps the plain command;
   - the loop uses `WNOHANG` while a limited process runs and sleeps 10 ms (50 ms when it waits for a slot, as now).
     On each turn it calls `group_end` for a part over `4 x stop`, or a probe over 40 s, elapsed;
   - after `waitpid`: `group_remove`, and add the processor time to both counters. A step is over its limit when Raven
     ended it, or when it failed and used at least `bound` seconds of processor time. Then call `group_end` once more.
     A step that succeeded is never over its limit;
   - a probe process failure is inconclusive. Read the text after the last `$ ` header in the log and call
     `probe_answer`. A confirmed early end with a known excessive product fails the part. An inconclusive
     result leaves the independent guard check in force.
   - after a successful simulation call `simulation_ms` and `slow_rate`, print and keep the warning;
   - a stopped part sets `stopped`, sets `short = false`, appends the message to the log and ends with
     `EXIT_FAILURE`. Its verdict is `.Within`, so that only one message appears;
   - a stopped common simulation keeps the message for its group, and `fill` ends each member with it.
8. `cli/verify.odin`: after `print_note`, print all `notes`, then all `stopped` texts. Add the new files to
   `cli/reuse_identity.odin` and two lines to `tests/reuse_identity.py`.
9. `tests/quint_once.py`. These are intended changes of behaviour, not repairs of the test:
   - the scripted `typecheck` with `--out` gives exit 9 for `type_error`, and exit 0 without a file when there is no
     `compiled.json` beside it;
   - T1 counts one more start for the model;
   - T5 expects `typecheck, run` for a pass and for a failing run, `typecheck, typecheck` for a type error, and
     `typecheck, run` for a short trace set;
   - T5 gains a case for C3: two grouped configurations of which one has directed runs that fail. The member
     repeats all its steps. Without it C3 would no longer be detected;
   - T6: a violated common simulation leads to 4 and not 5 starts of `run`.
10. `tests/slow_models.py`, the fixtures and the task. First run S1, S3, S5 and S8 against a `raven` built from the base
    and record that they fail there.
11. Texts of section 8.4, the line in `raven-quint-once.md`, and the measured results in `impl-plans/`.
12. Single tasks, never the whole test: `verify:packages`, `verify:tidy`, `test:cli`, `test:verify-reuse`,
    `test:verify-budget`, `test:slow-models`, then `test:quint-once` and `test:project-verify`, whose scripted Quint sees
    the new steps. Run `test:slow-models` and `test:quint-once` once with `ODIN_CHECK_CONTROLS=1`. Run the safety checker
    against the base.

Watch for these: B1, B5, B10 and B13 of `test:verify-budget` use 5 processor s with a limit of 2, so their stop is 6 s;
B3 sleeps 5 s and its elapsed net is 24 s. They must pass unchanged. If one does not, the factor is wrong, not
the test.

## 10. Left open

- An upstream Quint proposal and a replacement evaluator are outside this slice. The owner opted out of contacting Quint upstream.
- Authoring and tooling items D6 through D10 remain open.
- Linux: `RLIMIT_CPU` and process groups are POSIX, but only macOS was tried.
- `RLIMIT_CPU` counts each process alone. Quint's evaluator is one process, so this is enough today; the elapsed net
  covers many small ones.
- Limits for checks, refutations and proofs. The same step fields would serve them.
- A cheaper check before the run, if Quint ever accepts its own type-checked JSON.
- The guard analysis does not predict how often a guard rejects or which states it can reach.
