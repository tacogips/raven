# Raven: shared test programs, and one owner for models and proofs
Base e0851f1. "Run" means tried for this design, "read" means taken from the source. Every path without a project name is in Raven.
References: Bukko's `scripts/shared_tests.py` (slice bukko-one-program) and `tests/formal_part.py`, `tests/formal_owner/` (slice bukko-models-in-raven). No code is copied: Raven already has the program key, the store, the locks and the plan those scripts had to rebuild.
## 1. Gap
| | Gap | Where | Evidence |
| --- | --- | --- | --- |
| G1 | The operand of a build is one package, so N test packages are N programs, each compiled again after a change in a common import | `cli/builds_odin.odin:33` (`odin_build_args`), `cli/builds_odin_inputs.odin` (`operand` in the key) | read. Bukko: 34 test compilations became 7 in an eight-task sample, 581 CPU s became 521; one shared program 117 to 185 CPU s, 163 to 215 small ones about 1,000 to 1,300 |
| G2 | A test that calls `os.exit(0)` ends the run with status 0 and the other named tests never ran | `cli/odin_runner.odin:7` (`RUNNER_PATCH`) only refuses unknown names | run on macOS: `-tests:pa.quits,pa.two` gives exit 0. Linux, read: `os.exit` is the system call `exit_group`, so no `atexit` handler can see it |
| G3 | Nothing lists who starts Quint or Lean outside `raven verify`. Gekko, Emaki and Bukko each have their own `formal_part.py` | `cli/verify.odin:352` has only `--list` | run, rule of section 5: Bukko 311 places, Gekko 229, Emaki 358, noko 1442, ai-usage-gauge 161, music-things 60, soko 21, miko 7 |
| G4 | A check cannot ask whether Raven has checked a model strongly enough. Bukko's script compares `raven.json` only: it does not know if the part passed for the current files | `cli/verify_reuse_list.odin:41` (`reuse_list`) knows it, but prints text | read. Gekko parses that text |
## 2. Journey
- `raven.json` gets a `tests` object, `mise.toml` a task `bin/raven builds tests`. In a whole run that task compiles one program for each flag set. Every `raven builds odin test PACKAGE FLAGS -- -tests:A,B` with those flags starts the shared program in its own process. No check script changes.
- A developer edits `pa` and runs its check alone: the shared program no longer matches, so Raven compiles the small program of `pa`, as today.
- `raven formal places` fails when a script starts to run Quint or Lean and nobody gave a reason.
- A check calls `raven formal require model M --samples 2000 --steps 40`. It starts no Quint. It passes if `raven.json` asks for that much **and** Raven has a pass for the current files. Otherwise it names the command to run.
## 3. Invariants
- I1 A shared program is used only if its key matches the current files, compiler, environment and flags. The key is Raven's existing one (`odin_build_capture`), by content and not by file times. There is no manifest and no second cache.
- I2 A shared program is used only for a request with equal flags (section 4). Each request is one process that runs tests of its own package only.
- I3 A missing, outdated, evicted or unshareable shared program never fails a check: the small program is compiled.
- I4 In a project with `tests`, a run exits 0 only if each selected test finished, on macOS and on Linux (the systems `raven builds odin` supports). Unknown names are refused.
- I5 `require` passes only if **one** configuration has all numbers and names of a seed, each part it relies on has a stored pass for the current files, and that pass really did the work: a typecheck never counts as a simulation.
- I6 The number of places of each key equals the declared number. Both more and fewer fail.
## 4. Shared test programs
```json
"tests": {"roots": ["odin"],
  "programs": {
    "threaded": {"flags": ["-vet", "-o:none", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"]},
    "inline": {"flags": ["-vet", "-o:none", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-define:ODIN_TEST_INLINE=true"], "main": "odin/library_app/cmd"}},
  "apart": {"odin/image_reader/consumer": "second package named consumer"}}
```

**Packages.** Every directory below `roots` with an `.odin` file that holds an `@(test)` or `@test` attribute, among the files `git_files` lists. Submodules are other checkouts and stay out. Odin refuses two packages of one name (run), so: `main` packages are left out except the one a program names in `main`, and any other repeated name is an error until all but one are in `apart`. Each `apart` path needs a reason, and one that holds no tests is an error.

**Generated source.** `<output>/shared-tests/<first 16 hex digits of the content hash>/all.odin`: `package raven_shared_tests` and one line `@(require) import pN "raven_tests:PATH"` for each package, sorted by path. The file is written beside its place and renamed, and is never changed afterwards, so parallel runs and two states of the package list cannot disturb each other. A package list costs a few KB; old ones stay.
It is compiled with the flags of the program, `-all-packages` and `-collection:raven_tests=ROOT`. Absolute import paths are refused by Odin, the collection works with spaces in the root, and a package reached by the collection and by `../pa` is one package (all run).

**Flags.** A request may use a program if, after removing the items below, both have the same set of flags:
- `-thread-count:N`, `-define:ODIN_TEST_TRACK_MEMORY=true` and, without `-debug`, `-define:ODIN_TEST_LOG_LEVEL=info`: no effect on the result;
- vet flags: each one of the request must be in the program; a plain `-vet` in the program also covers `-vet-packages:`. The program may vet more than the request asks.

A missing `-o:` is not `-o:none`. `--fresh`, `-file`, `-all-packages` and every other difference mean the small program. A program whose flags set `ODIN_TEST_NAMES`, `_THREADS` or `_RANDOM_SEED` is a configuration error.

**Selection.** Without `-tests:` Raven passes `-tests:NAME.*`, where NAME is the package name. If a selector is not `NAME.test`, the small program runs, so its messages stay as they are. Additions to `RUNNER_PATCH`, tried with `-overlay` in the threaded and inline runner:
- `PKG.*` selects every test of a package; no match is an unknown name, exit 1;
- `-complete`, macOS: an `atexit` procedure writes `raven: the test program ended before its selected tests finished` and ends with status 1, unless the runner has reached its return. It does nothing in a forked child (process id). `execve` stays, so a time limit that kills the process still kills the test itself;
- `-complete:FD`, Linux: the runner sets close-on-exec on FD and writes one byte to it where it returns, also after `No tests to run.`. Only Raven can judge the rest, as the parent (below).

Raven passes the one of its system in projects with `tests`, for shared and small programs, but not together with `-help`. Bukko's tests call `os.exit` in 24 places, mostly helper processes: they do not get the argument and keep their status.

**Parent on Linux.** `supervise` in `cli/builds_odin_posix.odin` replaces `execve` there. It makes the arguments, the pipe and `program_inherit` ready, blocks INT, TERM and HUP, and forks. The child asks for `SIGKILL` at the death of its parent (`prctl(PR_SET_PDEATHSIG)`, kept over `execve`), ends with 126 if `getppid` is no longer Raven, restores the mask and calls `execve`. So a time limit that kills Raven still kills the test. Raven passes INT, TERM and HUP on if a process sent them (`si_pid != 0`); a terminal sends its own to the whole group. It reaps the child with `waitpid`, and only then reads the pipe without blocking, because a helper process may still hold the other end. A signal gives 128+N, another status stays, and 0 without the byte becomes the message above and status 1.
Tried (`linux-supervisor-prototype/` in the notes directory): the patched runner and `supervise` type check for macOS and for Linux on amd64 and arm64. On macOS, with `_exit(0)` in the test, which skips `atexit` as Linux does, threaded and inline: quit 1, pass 0, failed 1, `SIGKILL` 137, unknown name 1; TERM to the parent stops both. **Not run on Linux**, so the death signal is read, not tried.

**Lookup** in `raven builds odin test`, before the small build: read `tests`, list the packages, write the source if it is missing, capture, `reuse.program_open`. On a miss try the key lock once: if it is free, build small. If it is busy, somebody compiles exactly this program: wait for the lock, capture again, and open the program only if the key is still the same. The small capture afterwards gets the cache of the shared one as `previous`. Bukko measured 1.2 CPU s for a shared lookup and 0.4 for a small one.
Without `raven.json` in the working directory, or without `tests` in it, everything is as today and neither `-complete` nor the parent on Linux is used.
**`raven builds tests [--list] [NAME...]`** compiles all or the named programs, one after the other. `--list` compiles nothing and prints each package with its programs, or why it is left out.
`RAVEN_SHARED_TESTS`: unset; `off` (small programs only); `require` (a request that qualifies fails if the shared program is missing). Any other value is exit 2.

| Situation | Result |
| --- | --- |
| `raven.json` cannot be read, a repeated name, a stale `apart` | `builds tests`: exit 2. `builds odin test`: small program, the reason with `--verbose`. A staged tree with half a configuration keeps working |
| a package does not compile | `builds tests`: exit 1 with Odin's message; checks run small |
| compiled, but not shareable (store full of programs in use, a source changed meanwhile, an unknown input) | `builds tests`: the reason on stderr, exit 0; exit 1 with `require` |
| the builder is killed | the kernel frees its key lock; waiting requests build small |
| this Odin's runner does not take the patch | exit 2 as today for `-tests:`, now also for `-complete` |
## 5. One owner
```json
"outside": {"starters": ["formal_traces.directed", "tests/quint/witnesses.py"], "places": {
  "tests/formal_traces.py::_export": {"count": 1, "reason": "tamper", "why": "writes the traces that checks change and the replay must refuse"},
  "mise.toml::verify:object-gc": {"count": 2, "reason": "coverage", "why": "reads the operations of the trace; Raven cannot assert them"}}}
```
`reason` is `tamper`, `coverage`, `control` or `release`; `why` is not blank.

**`raven formal places [--json]`** reads `.py`, `.sh`, `.bash`, `.zsh`, `mise*.toml`, `.mise.toml` and `.github/workflows/*.yml|yaml` of the project, also in dot directories except `.git` and `.raven`, not in submodules. Python comments and docstrings and `#` comments are blanked. Then one rule for all files, over words of letters, digits and `_./:-`. A tool is a word whose last part after `/` or `.` is, in any case, `quint`, `raven-quint`, `lean`, `raven-lean`, `lake` or `veil`. A place is
- a tool followed by an action, with only blanks, quotes, commas and continued lines between them. Quint: `test run verify simulate refute check typecheck compile codegen check-codegen`; `raven quint check` and both codegen commands start `quint typecheck` (`cli/quint.odin:147`, `cli/codegen.odin:460`). Lean: `prove olean audit audit-file bindings build run`, a `.lean` file, or an option other than `--version` and `--help`. Lake: `build env exe test lean`. Veil: `install`;
- a quoted tool in a list, a tuple or a **command call**, followed by a comma and something that is not a quoted word (`["quint", *args]`, `run("lean", proof)`). A command call is, in Python, a call whose last name is `run`, `call`, `check_call`, `check_output` or `Popen`, or that of a `def` of the same file with a `*` parameter (`def invoke(log, *cmd)`). In every other call the word is a label: `compare("Lean", invoke(...))` counts only what is inside;
- a **bound tool** followed by an action. Bound are: `RAVEN_TOOL_LEAN` and `RAVEN_TOOL_QUINT`; in Python an unquoted `lean`, `c.lean` or `tools["lean"]`, also inside `str(...)`, `which(...)` or another call; and a name whose last assignment above it, in the same task or `def` or else at file level, has on its line `which` with a tool or one of the two variables (`tool=$(mise which lean)`, `lean_bin = shutil.which("lean")`). Another assignment ends the binding, and so does the end of the task or `def`. In shell the name counts only after `$` or `${`. Between it and the action closing brackets, `.strip()`, a Python string prefix and the `$` of the argument may also stand; the other tools get these forms too. A value that is itself a list (`argv = [lean, ...]`) binds nothing: the list is the place. In Python a bound tool followed by a comma and an unquoted item that is no `name=` is a place too, as first item of a list or after `"--"` (`[lean, proof]`, `[str(lean), str(probe)]`) and as any argument of a command call (`invoke(log, lean, report)`); `tool("lean")` only as the first one, so `c.log("lean")` is a label. Elsewhere, as in `re.search(rx, lean, re.M)`, it is none. Brackets are matched with the text of strings blanked. One position is one place, whichever rules fit. `RAVEN_TOOL_LEAN="$tool" bin/raven`, `dirname "$tool"` and `"$tool" --version` are none;
- the words `apalache-mc` and `tlc2.TLC`, and each word listed in `starters`, which may be a path; a leading `./` is ignored. A helper that starts Quint for its callers belongs there, so that each call counts where it is made.

`raven verify` is the owner and no place. `quint --version` and `which("lean")` are none either: they check nothing. The key is the file, then `::` and the mise task or the top-level `def` or `class`; the text of a triple-quoted string does not end a `def`. A declared file without `::` takes all places of that file that no longer key names.
Output: a line `new`, `stale` or `changed` with file, line and words, then a summary; exit 1 if there was one. `--json` prints the complete `outside` object with the declared texts kept and empty ones for new keys, to paste and fill in.
Tried as a script (`places-prototype-3.py`, log `design-revision-3-places.log`; it loads the two before it) and compared **key by key** with Bukko's 120 hand-checked entries (199 places): no key has fewer places. Only so an omission shows that another call in the same file hides; it found the rule about strings (`tests/image-lifecycle/check.py::model_control`). Bound tools add 31 places in Bukko that a scan without them misses, and command calls take 24 away there: labels and one `which("lean", path=...)`. Four Bukko tasks run `"$tool" ... --run` (`verify:epub-publication`, `verify:chat-preview`, `test:pdf-provider`, `verify:chat-attachments`), seven run `"$RAVEN_TOOL_LEAN" --run`, and five `check.sh` of Emaki run `"$lean_bin"`. For each added place in a mise task or shell script that is not on a continued line, the script removed the line and then doubled it: the count of its key fell and rose each time. In the whole `tests/epub/check_policy.py` of Bukko, `check` has 3 places: line 90, the audit `audit(invoke(log, lean, report))` in line 94 and the vectors in line 97, one each; removing or doubling line 94 or 97 alone gives 2 and 4. A second reading with Python's `ast` (`places-ast-audit.py`) listed each call or list in Bukko, noko, Emaki and Gekko with a tool before another item. What the scan leaves out there are labels, texts, `--version`, `shrink` and `replay`, and tools handed to a helper; of the last, section 10. Among the 311 are `mise.toml::test:pdf-replay` with 3 (one `quint check`), `tests/epub/check_demand.py::check` with 3 (one `quint check`) and `mise.toml::verify:canvas-tags` with 1 (`witnesses.py`). The native implementation found 310 places in the Bukko snapshot. Its only difference from the prototype was a linker flag with a Lean library path. All 120 previously reviewed keys met or exceeded their counts.

**`raven formal require`** takes one or more requirements joined by the word `and`; the plan is read once.

```text
raven formal require [--planned] REQUIREMENT [and REQUIREMENT]...
model PATH [--samples N] [--steps N] [--seed N]... [--invariant I] [--init A] [--step A] [--main M] [--runs A,B]
           [--verify A,B] [--refute A,B] [--witness W=RUN]... [--replay PACKAGE [--traces N]]
proof PATH [--theorems N]
```

- **Asking for a simulation.** `--samples`, `--steps`, `--seed`, `--invariant`, `--init` or `--step` need a Model part with `simulate`. The configuration alone proves nothing: `complete` in `formal/discover.odin` gives 1000 samples and 60 steps to a module without actions too, and its stored pass is a typecheck. The message is then `not covered: wanted ..., Raven only typechecks this model`. Without any of them `model PATH` asks for the typecheck, and the output says so.
- In a simulation omitted names mean Raven's defaults (`init`, `step`, `safe`, seed 12345), and the seed compared is the one Raven passes to Quint (0 in the plan is 12345). Omitted numbers, and names outside a simulation, ask for nothing. Each `--seed` needs a configuration that has at least the samples and steps and the same names. `--runs` must be run by such a configuration.
- `--replay`: the Model part that this package replays must itself meet the numbers, seed and runs. `--traces N` above 0 also needs `simulate` and `traces` on that part and at least N of both traces and samples; Raven already fails a part that wrote another number of trace files. This comes from `after` in the plan, not from "the first configuration".
- `--witness W=RUN`: RUN is covered, and in the module of that part its body is a name with or without arguments, followed only by `.then(...)` and `.expect(...)`. One of these `.expect` must hold, as a whole part between `and` outside brackets, exactly `not(W)`, or exactly `w.x` if the module says `val W = not(w.x)`. So `w.x` is the positive form; `not(w.x)`, `W` itself, `not(not(w.x))`, `w.x == false` and `and(a, w.x)` do not count. An `.expect` with `or`, `implies`, `iff`, `if`, `=>` or a comma outside brackets does not count at all, nor one inside `.then`, `any`, or a run with `.fail()`. What the rule does not know is `not covered`. Tried (`witness-prototype.py`): 18 forms, and all 35 witnesses of Bukko's four tables are accepted. `--refute W` is the other way and needs the passed Refute part.
- A configuration with a `runs` pattern is matched with `core:text/regex` if the pattern has only letters, digits and `_^$|().*`. Otherwise the run is not covered, and the message says so.
- Then the stored pass of each part (Model, Check, Refute, Replay, Proof) is looked up read-only, as for `--list`. Exit 1 with one of: `not covered: wanted ..., raven.json has ...`; `no pass for the current files; run: raven verify PATH`; `its pass is not kept: REASON`, for a replay that does not declare `inputs`.
- `--planned` leaves out the look-up and prints `planned, not shown to have passed`. Only for a replay that cannot declare its inputs; the whole test must then run `raven verify`.

Cost: the plan of one model in Bukko (`verify --list PATH`) takes 3.0 CPU s, the whole plan 19. Hence `and`. In a whole run the task needs `wait_for = ["verify:formal"]`. Ask before `HOME` is changed for the check, else Raven looks in another output directory; the message names the directory.
## 6. Boundaries and API
All pure work goes to `formal`, whose scanners are private to it; it still imports only `core`. `cli` reads files, git, the store and the configuration. `reuse` and `reuse/rule` do not change. No new package, so `verify:packages` stays. Results belong to the caller's arena, as in `discover`; strings borrow the sources.

```odin
// formal/test_programs.odin
Test_Program :: struct {name: string, flags: []string, main: string}
Tests_Config :: struct {set: bool, roots: []string, programs: []Test_Program, apart: []Path_Pair}
Test_Package :: struct {path, name: string}
test_packages       :: proc(sources: []Source, config: Tests_Config, allocator: mem.Allocator) -> (out: []Test_Package, problems: []Finding, err: mem.Allocator_Error)
test_program_holds  :: proc(program: Test_Program, item: Test_Package) -> bool   // "main" only where it is named
test_program_source :: proc(program: Test_Program, packages: []Test_Package, allocator: mem.Allocator) -> (string, mem.Allocator_Error)
test_program_takes  :: proc(program: Test_Program, flags: []string) -> bool
test_selection      :: proc(name: string, arguments: []string, allocator: mem.Allocator) -> (out: []string, ok: bool, err: mem.Allocator_Error) // ok false: small program
// formal/places.odin
Declared_Place :: struct {key: string, count: int, reason: enum {Tamper, Coverage, Control, Release}, why: string}
Outside_Config :: struct {starters: []string, places: []Declared_Place}
Place          :: struct {key, words: string, line: int}
Place_Verdict  :: struct {key: string, state: enum {Declared, New, Changed, Stale}, found, declared: int, first: Place}
scan_places    :: proc(path, text: string, starters: []string, allocator: mem.Allocator) -> ([]Place, mem.Allocator_Error)
compare_places :: proc(found: []Place, declared: []Declared_Place, allocator: mem.Allocator) -> ([]Place_Verdict, mem.Allocator_Error)
// formal/cover.odin
Witness     :: struct {name, run: string}
Requirement :: struct {path: string, proof: bool, theorems, samples, steps, traces: int, seeds: []int, names: Model_Config, runs, verify, refute: []string, witnesses: []Witness, replay: string} // names: main, init, step, invariant
covered     :: proc(plan: Plan, text: string, need: Requirement, allocator: mem.Allocator) -> (parts: []int, problem: string, err: mem.Allocator_Error) // problem "": covered by parts
asserts     :: proc(text, module, run, witness: string, allocator: mem.Allocator) -> (bool, mem.Allocator_Error)
```

`formal.Config` gets `tests` and `outside`. In `cli`, private to the program: `builds_tests.odin` (`cmd_builds_tests`, `shared_program_open`), `formal_cmd.odin` (`cmd_formal`), `supervise`, and `read_tests_config`, which reads only `tests` and reports instead of failing. `acquire_odin_program` is split: a first part makes the state, tools and environment once, so that the shared lookup and the small build use the same. **Lean and Quint:** nothing new. Lock, publish, evict and run of a program are the actions of `specs/program_store.qnt`, which the native replay already drives; a shared program is one more key. The rest is comparison of sets and numbers, which the tables of section 7 cover.
## 7. Acceptance: `test:one-owner`
```toml
[tasks."test:one-owner"]
depends = ["test:prepare", "test:formal-unit", "test:reuse-unit", "test:cli-unit"]
description = "Shared test programs, places that start Quint or Lean, required coverage, and mutants"
run = "python -B tests/java_free.py python -B tests/one_owner.py"
```

`"test:one-owner"` goes into `[tasks.test] depends` after `"test:sdk-once"`. T1 to T4 are Odin unit tests in `formal`; T5 to T10 are in `tests/one_owner.py`, in git fixtures with a private `RAVEN_BUILD_ROOT`, and count compilations with the recording compiler of `tests/build_reuse.py`. Expected values are written by hand from the fixture.

| | Test | Expectation and where it comes from |
| --- | --- | --- |
| T1 | `test_program_takes`, `test_selection` | one row for each bullet of "Flags" and "Selection"; a different `-define`, a missing `-o:`, `-debug` with `LOG_LEVEL=info`, and a bare name are refused |
| T2 | `test_packages`, `test_program_source` | packages `pa`, `pb`, two `main`, two `same`, one without tests; attribute in a comment and in a string; the exact generated text |
| T3 | `scan_places`, `compare_places` | a table with each form of section 5 and its near miss: docstring, comment, `which("quint")`, newline without a comma, `quint --version`; `raven quint check`, `quint typecheck`, `check-codegen` and a path in `starters` count; each form of a bound tool, and as near misses the name bound again to another tool, used in the next task or `def`, in `RAVEN_TOOL_LEAN="$tool"`, and with `--version` (14 rows are in `places-prototype-2.py --table`, 23 for command calls in `places-prototype-3.py --table`, among them lines 94 and 97 of `check_policy.py` together, each alone and each doubled: 2, 1, 1, 3, 3); a call after a `"""` at the start of a line keeps its `def`; new, changed, stale, file key |
| T4 | `covered`, `asserts` | the cases of Bukko's `formal_part_check.py`: 2000x59 and 999x100 do not cover 1000x60; a second configuration does not count for the replay; a typecheck-only part covers no number, seed or trace; seed 0 is 12345. The 18 forms of the witness prototype, among them the negated alias, the double negation, a comment, another run, `or` and `.fail()` |
| T5 | three packages, `builds tests`, then six requests | 1 compilation instead of 3. Exit status and the sorted `Finished N` and failed names equal those with `RAVEN_SHARED_TESTS=off`. Threaded and inline |
| T6 | change one byte of `pa` and restore size and time; add a test file; another `-define`; another compiler path | the next run of `pa` compiles exactly the package `pa` and shows the new result. Undone: 0 compilations |
| T7 | with `-threads:1`, where the runner sorts by name: `a_quits` calls `os.exit(0)`, `b_two` would write a file; an unknown name; a test that crashes; one that leaks. Time limit: Raven is killed with `SIGKILL` while a test sleeps | each of the four exits with a status other than 0, shared and small, **on macOS and on Linux, without a skip**; the file of `b_two` is missing and the message is there. Then a good test of the same program passes. After the kill the test process is gone. In `test:cli-unit` on both systems: `supervise` with `/bin/sh -c`: `exit 0` gives 1, one byte written gives 0, `exit 3` gives 3, `kill -9 $$` gives 137, a helper that keeps the pipe does not delay the end |
| T8 | the recording compiler holds `builds tests` while 4 requests start; the same with the builder killed; the same with a source changed during the wait; `RAVEN_PROGRAM_STORE_MB=1` | 1 compilation and 4 passes; 4 passes with small programs; the new result; then `builds tests` exits 0 with its reason and the checks pass |
| T9 | `formal places` in a fixture with a mise task, a Python file, `.riela/x.py`, a submodule, a path in `starters`, one task with `quint test` and `raven quint check`, and one with `tool=$(mise which lean)`, `RAVEN_TOOL_LEAN="$tool" bin/raven lean olean` and `"$tool" -D... --run`; a Python `check` with `lean` from `mise which`, `def invoke(log, *cmd)`, `audit(invoke(log, lean, report))` and `compare("Lean", invoke(log, lean, "--run", vectors))` | exact lines and exit status, with the count of each key; the submodule is not read; `--json` filled in by the test makes it pass; removing a call makes it fail as stale; adding or removing only the `quint check` or the starter makes it fail as changed or stale; the Lean task has exactly 2 places, and removing or doubling only its `--run` line makes it fail as changed (1 and 3); the Python `check` has exactly 2, one on each line, and removing or doubling either line alone fails as changed (1 and 3) |
| T10 | `raven verify` once on a small model with two seeds, its replay, a proof, and a model without actions; then `formal require` | exit 0 and no `quint run` or `quint test` in the log of the recording Quint; samples + 1, a third seed, another invariant and one theorem too many each fail; `model` of the one without actions passes, with `--samples 1`, `--seed 12345` or `--traces 1` it fails although its pass is stored; the actions removed from the small model and verified again: 1000x60 fails; a changed model gives `no pass`; a replay without `inputs` gives its reason, and passes with `--planned` |

Controls (`ODIN_CHECK_CONTROLS=1`; an ordinary run checks the anchors through `scripts/fault_controls.py`). Each mutant is one source copy and one `-o:none` build, and the named test must fail with its own message:
- M1 `test_program_takes` ignores defines: T6, the request with another define gets the wrong program.
- M2 `test_program_source` leaves out the last package: T5, a second compilation.
- M3 the `atexit` call is removed, on Linux the check of the byte: T7.
- M4 `compare_places` drops `Stale`: T9. M5 `require` ignores the stored pass: T10, the changed model passes.
- M6 after waiting for the lock the lookup does not capture again: T8 shows the old result.
- M7 `covered` ignores `simulate`: T10, the typecheck covers 1000x60. M8 `asserts` takes the alias anywhere in the `.expect`: T4, `not(w.late)`. M9 `check` is no action of Quint: T9, the second call of the task is not counted. M10 names are never bound: T9, the Lean task has 1 place and the Python `check` none.
## 8. Projects
Each project adds `"tests"` and `"outside"` to `raven.json` and these lines, and lists both tasks in `test`. A shared program can only serve requests that reach `raven builds odin test`; lines with plain `odin test -out:` must be changed to it first. A request waits only while its own program is being compiled. So a project with two programs uses one task for each (`raven builds tests threaded`, `raven builds tests inline`), which depends on what builds `bin/raven` and the native libraries. Tasks that run product tests may name them in `wait_for`; without it an early check compiles its small program. Package and place counts are from a scan on 2027-01-01.

```toml
[tasks."build:shared-tests"]
run = "bin/raven builds tests"
[tasks."verify:formal-places"]
run = "bin/raven formal places"
```

| Project | `tests` | Work |
| --- | --- | --- |
| gekko | roots: the package directories, without `tests`; `-vet`, `-o:none`, `FAIL_ON_BAD_MEMORY`; a second program with `INLINE` | 73 packages; 25 lines already use Raven and need `-vet -o:none`; `state_test` once in `apart`; 229 places. `scripts/formal_part.py` calls `require` |
| emaki | `odin`; the two programs above | 207 packages, 128 `odin test` lines to change; 6 repeated names; 358 places. `scripts/formal_parts.json` becomes `require` calls |
| noko | `odin`; one program, `-vet -o:none`, `FAIL_ON_BAD_MEMORY` | 338 packages, 197 lines to change, `-define:ODIN_TEST_THREADS=1` becomes `-- -threads:1`; 1442 places. The checkout seen has no `raven.json` |
| soko | `odin`; the same program | 40 packages, 19 of them `main` replays that stay small; 42 lines; 21 places |
| miko | `.`; the same program | 9 packages, 13 lines; 7 places. Little to gain from sharing |
| music-things | `odin`; the program plus `-custom-attribute:raven_checked,raven_wrap` | 11 packages, `consumer` twice in `apart`; 60 places |
| ai-usage-gauge | `odin`; the same plus `-collection:gekko=vendor/gekko` | 22 packages, 27 lines; 161 places |

Bukko:
1. Add the `tests` object of section 4; `consumer` and the other repeated names below `odin` go to `apart`.
2. `test_binary.run` and `run_shards` always call `raven builds odin test`. Delete `scripts/shared_tests.py`, the package `odin/shared_test_entry` and the tests of their manifest. `ODIN_SHARED_TESTS` becomes `RAVEN_SHARED_TESTS`. `ALL` is a call without `-tests:`; `enabled` is a second call with just those names; `blame` stays. Programs that the shim copies to `-out:` go back to small ones, because Raven does not copy a shared program.
3. `proved`, `simulated`, `refuted`, `replayed` and `witnessed` of `formal_part.py` become one call of `raven formal require`; `FLOOR` becomes one call joined by `and`. Settings and appearance replays need `--planned`. `formal_traces.py` stays: it makes the traces for tampering.
4. `remaining.json` becomes `outside`: first put `tests/quint/witnesses.py` into `starters` (Bukko's scan counts that helper by name, 19 tasks call it). Then run `places --json`, compare the count of **each key** with `remaining.json`, none may be lower, and carry over `why` with its F number. The new `quint check` places, as in `test:pdf-replay`, move to Raven or get `coverage`. The 31 places with a bound tool mostly run a Lean program that prints the expected vectors or an axiom report of their own, which `raven verify` does not do: those get `coverage`, with that as `why`; the others, such as `proof_control` in `tests/image-lifecycle/check.py`, get the reason that fits them. F5 is `coverage` or `tamper`, F8 `release`, controls `control`; the 27 entries marked `next` are moved or get `coverage` and say what is missing. Then delete the scan in `tests/formal_owner/check.py`; its replay check A4 stays.
## 9. Instructions
1. `formal/test_programs.odin` with T1 and T2. After each step: the prebuild type check. Then `formal/places.odin` with its own small scanner for `#` languages and T3; `formal/cover.odin` with T4. Allocation failures return empty results, as in `scan.odin`.
2. `formal/discover.odin`: the two fields of `Config`. `cli/verify_config.odin`: read `tests` and `outside` with the existing `Reader`; collect every error. Put the reader of `tests` into `cli/builds_tests.odin` if the file would pass 500 lines.
3. `cli/odin_runner.odin`: extend the seven pairs by the additions of "Selection". Each old text must occur once and keep its number of lines; `test_builds_odin_runner_patch` checks both. Type check the patched runner for both Linux targets too. `patch_runner` looks for the old texts in the original file, so the fields `complete` and `done` and the parsing of `-complete` and `-complete:FD` go into the replacements of the first two existing pairs. The tried texts are in `runner-patch-prototype.py` in the notes directory; `places-prototype-3.py` beside it, which loads the two before it, is the scan of section 5. Name the foreign procedures `raven_*`. This changes the key of every test program once.
4. Split `acquire_odin_program`. Without `tests`, `test:build-reuse` must pass unchanged before you go on.
5. `cli/builds_tests.odin`. `git_files` gets its dot directories by a new field `dots` of `Outside`, used only by `formal places`. Exec passes the normalised selection, the other arguments and, on macOS, `-complete`; on Linux `supervise` adds `-complete:FD` instead. Compile `supervise` on macOS too, for its unit test; only the `prctl` is for Linux.
6. `cli/formal_cmd.odin`. Use `load_project` with the paths and replay packages as the selection, and `make_verify_reuse(read_only = true)`; a part passed if its choice is `reusable`.
7. `cli/main.odin`: `builds tests`, `formal` and the help texts. `BUILDS_ACTIONS` gains `tests`, so update the action list that `tests/cli/main.odin` compares, and check there the help and usage errors of `builds tests` and `formal`. Add each new `cli` file to `cli/reuse_identity.odin`.
8. `tests/one_owner.py`, the task and its entry in `depends`. Build each mutant once. Then the documents: README, `cli/raven-builds.md` with its byte-identical skill copies, `ODIN-PACKAGES.md` (what `formal` now holds), and the two new lines in the raven-ir skill.
9. Run the six tasks of the gate, `test:one-owner` also with controls. On Linux run `python -B tests/one_owner.py T7` and the unit test of `supervise`, and record it. If no Linux machine is available, report both as **not run**; then I4 is not shown for Linux. A 150-package macOS fixture measured median CPU times of 0.073 s to list packages, 0.575 s for a warm shared lookup and run, and 0.504 s for a warm small lookup and run (three runs each).
## 10. Left open
- Linux runtime verification remains open. The CLI and patched runner type-checked for Linux amd64 and arm64, but no Linux instance was available for T7 or the supervisor unit test. On macOS a test that calls `_exit(0)` of libc directly skips `atexit` and still ends with 0; `os.exit` does not. `SIGKILL` at the death of the parent reaches the test, not its helper processes, as with `execve` today.
- Tests of vendored packages are compiled into the shared programs (65 CPU s for each build in Bukko).
- Copying a shared program for a check that starts it itself, and one small program for differently ordered flags. All `@(init)` procedures of the shared packages run in each process. A package that cannot bear that goes to `apart`.
- Places inside Odin, JavaScript or Makefiles, a whole command inside one Python string next to other words, and commands built from variables only. Also a tool that reaches the call through a parameter, a returned value or an assignment of several lines under a name other than `lean` or `quint`. A command list kept in a name (`argv = [lean, ...]`, then `run(argv)` twice) is one place, where it is written. A tool handed to a helper that is no command call (`export(quint, first)`) counts inside the helper, not at each call; a project that wants each call counted names the helper in `starters`.
- The changes in the other projects and their measurement. This slice changes Raven only.
- Gekko gaps: none, no window or GPU code. Code found twice: `formal_part.py` in Gekko, Emaki and Bukko, and source closures in Gekko's `shared_build.py` and Bukko's `shared_tests.py`; this slice replaces them.
