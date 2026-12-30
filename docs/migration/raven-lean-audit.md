# A cheap Lean audit and one limit for the machine

Design for base commit `c8419a8`. There is no Rust reference for this slice: the reference is the accepted audit
(`cli/audit.odin`, `lean-odin/Audit.lean`) and the slices [raven-verify](raven-verify.md), [raven-verify-reuse](raven-verify-reuse.md)
and [raven-build-reuse](raven-build-reuse.md).

The **audit** is the Lean program that decides whether a compiled file is acceptable. Its **compiled form** is a native program made
from the same text, its **interpreted form** is `lean --run`. A **part** is one unit of work of `raven verify`. A **run** is one running `raven verify`.
A **slot** is the right to run one part on this machine.

"Run" below means observed for this design, "read" means taken from the source.

## 1. Verified gap

| Gap | Where | Evidence |
| --- | --- | --- |
| Every audit starts `lean --run Audit.lean`, which elaborates the audit again | `audit_compile` `cli/audit.odin:34`, step at `:63` | run |
| Most of the time is not start-up. `collectAxioms` is called for every constant of every declaration. The audit loads no extension state, so each call walks the whole closure again | `lean-odin/Audit.lean`, loop `for dep in info.getUsedConstantsAsSet` | run: 4.2 of 5.9 s |
| Every theorem is checked by the kernel twice, although `replay` skips only a theorem that the imports already have | `Audit.lean`, loop with `_audit_body` | run: 0.5 of 1.1 s |
| The library is loaded twice, once for the environment and once for the replay | `importModules` and `withImportModules` in `Audit.lean` | run: 0.27 s and half of the memory |
| In one `raven verify` a local module is audited in its own part and again in every proof that imports it | `lean_build_module` `cli/lean.odin:187`, last line | read |
| `--jobs` counts per process | `default_jobs` `cli/verify.odin:326`, `schedule_next` `formal/schedule.odin:56` | run, section 7 |
| **`@[csimp]` is accepted.** `CSimp.ext.getState` is empty without loaded extensions. A file with `@[csimp] theorem slow_eq_fast : @slow = @fast` passes with exit 0, although `cli/audit.odin:11` says that csimp is rejected | `Audit.lean`, `let csimp :=` | run |
| **The project chooses the library of the audit.** `lean --run` resolves `import Lean` through `LEAN_PATH`, which begins with project directories. A project `Lean.olean` replaced it (run: the audit then failed to elaborate; a complete imitation was not tried) | `audit_compile`, `LEAN_PATH=` | run |

Corrections of the brief:

- Compiling the program alone saves about a fifth of the CPU time. The work inside the program is the larger cause.
- `raven verify` has **no time limit** for a part. No timeout exists in `cli`, `formal` or `reuse`. What can be promised is that the reported seconds
  of a part do not contain waiting.
- `leanc` must be taken from beside `lean`. On the measured machine `PATH` offered a `leanc` of another toolchain.

### 1.1 Measurements of the audit

`proofs/Verified.lean` (41 declarations, 35 theorems), Lean 4.36.0, 10 cores, loaded machine. Instructions do not depend on the load. The result files were compared byte for byte.

| Form | CPU s | 10⁹ instructions | Peak memory |
| --- | --- | --- | --- |
| today, `lean --run` | 6.4 to 6.8 | 52 | 2.1 GB |
| today, compiled | 4.9 to 5.1 | 42 | 0.77 GB |
| compiled, one walk, no second check | 1.1 | 8.7 | 0.77 GB |
| **compiled, also one load** (this design) | **0.9** | **7.1** | **0.38 GB** |
| the same text interpreted (the fallback) | 2.5 | 17.2 | 1.7 GB |
| compiling the proof itself, for comparison | 1.6 | 9.3 | 0.47 GB |

Building the program once: 1.3 CPU s for `lean -c` and 1.7 for `leanc -O1`; `-O3` gained nothing. Linked with `-lleanshared` it has 190 KB, statically 106 MB,
and hashing 106 MB before each use costs 0.4 CPU s. It is linked dynamically.

### 1.2 Decision: no batch

One process that audited four proofs with the same imports needed 29.9·10⁹ instructions, four processes 28.4·10⁹, and the batch needed 1.5 GB against 0.38 GB. Later loads
in one process cannot use the preferred address of a library file, so they are copied. After the single load a batch has nothing left to share. It would only make the isolation of
verdicts harder. `raven verify` therefore starts one audit per file, and no audit twice (section 4).

## 2. User journey

Nothing new has to be typed. `raven verify`, `raven lean prove|audit|bindings|build|run|olean|audit-file` print the same lines on stdout and give the same exit codes, with one intended
difference: a proof that uses `@[csimp]` is now rejected with the message that `Audit.lean` always contained.

```text
$ raven verify .
...
raven: waiting for one of 6 verification slots          (stderr, once per run, only if it waits)
ok      proof proofs/Verified.lean (3.9 s)              (without waiting)
...
raven: parts waited 12.3 s for a verification slot      (stderr, at the end, only if it waited)
```

| Variable | Meaning |
| --- | --- |
| `RAVEN_VERIFY_SLOTS` | How many parts run at once on this machine for this user, 1 to 1024. Another value: exit 2, `RAVEN_VERIFY_SLOTS must be an integer from 1 to 1024` |
| `RAVEN_VERIFY_SLOT_DIR` | Absolute directory of the slots, default `~/.cache/raven/verify-slots` |
| `RAVEN_LEAN_AUDIT_DIR` | Absolute directory of the compiled audit, default `~/.cache/raven/lean-audit` |

`--jobs` stays the limit of one run. `raven verify` has no `--verbose` and gets none; the summary line above answers the question.

## 3. Invariants

- A1 The verdict, the message and the result file depend only on the audited artifact, its dependencies, the toolchain and the text of `Audit.lean`, never on the form or the cache.
- A2 Everything that was rejected stays rejected, with the same text. In addition `@[csimp]` is rejected.
- A3 A compiled program runs only if its bytes, hashed now, are those that the record of the key names. The key contains the whole text of `Audit.lean`.
- A4 A missing, failing or crashing compiled form never decides. The interpreted form does.
- A5 The audit program is elaborated only against the toolchain, never against a file of the project.
- A6 A stored result stands for an audit only when all bytes the audit read are the same. Results live as long as one run.
- S1 At most N parts hold a slot, for all runs with the same N and directory.
- S2 A slot and a place in the queue end with the process that holds them.
- S3 A free slot goes to the run that has waited longest.
- S4 A part that starts `raven verify` cannot wait for itself: the inner run always has the slot of the outer part for one part.
- S5 Waiting changes no verdict and no reported seconds. If slots cannot be used, the run goes on without them.

## 4. Part A: the audit

### 4.1 `lean-odin/Audit.lean`

The finished text is `prototype/Audit.lean` in the shared notes. Use it as it is. Changes and why they are safe:

1. **One walk.** `reachesOther` follows exactly the constants that `collectAxioms` follows and answers whether any axiom outside the three allowed ones is reachable from any constant that the module
   uses. A problem line `X depends on A` exists exactly when that answer is yes. For yes the old loop runs and writes the old lines; for no it would write nothing. Constants
   seen in a clean walk are shared with the next module. A shared `CollectAxioms.State` would be wrong: inside a cycle of a type and its constructors it stores incomplete lists.
2. **Second check only where replay skipped.** Replay returns early only for a theorem that its base already has. The second check stays for those, and for every theorem of a module that names a constant twice
   or whose name table differs from its constants, which only a forged artifact can do.
3. **One load.** `importModulesCore` continues from a given state. The imports of the entry are loaded, the base is built from them, then the entry is added. The base is what `withImportModules md.imports` gave.
   The entry is read once before that; if its imports differ from those in the environment the audit fails. Other project modules keep `withImportModules`.
4. **csimp** is read from the entries that the modules stored, global and scoped.
5. **Search path.** The program reads `RAVEN_AUDIT_LEAN_PATH` and adds the directories of the toolchain. `LEAN_PATH` is not set for either form (A5).
6. `RESULT.inputs`, written before `RESULT`: one line `MODULE<TAB>PATH` for every file of every module that is not trusted.
7. `--ready` loads one library module, prints `raven-lean-audit 1` and exits 0.

Checked with the prototype, result files compared byte for byte with today's audit: the compiled form on 32 files (four proofs, the fixtures of L1 that compile, `extern`, `csimp`); both forms on eight more cases (a good and a bad split entry; a good, a bad, an axiomatic and a bad split dependency; a duplicate body in a dependency and in the entry). Only the `@[csimp]` file differs, as intended.

### 4.2 The compiled program: `cli/audit_program.odin`

It reuses `reuse.Program_Store`, so publish by rename, lock per key, hash before use and the removal of old programs are the ones already proved and replayed.

```odin
Audit_Program :: struct {
	path:    string,          // "" : use the interpreted form
	program: reuse.Program,   // lifetime: owns the shared lock until audit_program_close
}
audit_program_open  :: proc(lean: string) -> Audit_Program
audit_program_close :: proc(p: ^Audit_Program)
```

`lean` is the path that the compile step uses. If it is a bare name it is looked up with `find_tool`.

1. DIR = the directory of `lean` as written; no link is followed. Required: `DIR/leanc` executable, `DIR/../lib/lean/Init.olean`, and `DIR/../lib/lean/libleanshared.{dylib|so}`. Otherwise there is no compiled form, silently.
   This sends a proxy of elan or mise, whose toolchain depends on the directory, and every fake `lean` of the tests to the interpreted form.
2. Key = `reuse.content_digest` of these lines: `raven-lean-audit 1`; the system and architecture; the flags; for `lean`, `leanc`, every `libleanshared*` and `Init.olean` its real path, device, inode, size and
   modification time in nanoseconds; then the bytes of `AUDIT_PROGRAM`. No process is started for the key.
3. Store = `reuse.Program_Store{ROOT/v1, 64 MiB}`, name `raven-audit`, `rule.Inputs{known = true, key, witness = key}`. ROOT is `RAVEN_LEAN_AUDIT_DIR`, or the default. Not absolute or not creatable: interpreted.
4. `program_open`; a hit returns. Else `key_lock` with waiting, then `program_after_key`. So two processes build once.
5. Build in `work_begin`: write `Audit.lean`; `DIR/lean -c audit.c Audit.lean`; `DIR/leanc -O1 -o OUT audit.c -lleanshared -LLIB -Wl,-rpath,LIB`; run `OUT --ready` and compare its output. All with `run_captured`,
   environment without `LEAN_PATH`, `LEAN_SYSROOT`, `LEAN_CC` and `RAVEN_AUDIT_RESULTS`, and `PATH` beginning with DIR.
6. `program_publish` with `record_of(.Passed, inputs)`.

Any failure from 3 on: discard the work, release the lock, one line on stderr `raven: cannot compile the Lean audit: REASON; interpreting it` and the interpreted form. Within a run the reason is also written to
`AUDITS/no-program` (4.3), so the other parts do not try again.

### 4.3 One audit per file and run

`run_plan` makes `RUN/audits` and gives its Lean command children `RAVEN_AUDIT_RESULTS=RUN/audits`. The child reads the variable once at the start of `cmd_lean` and unsets it, so no Lean process that elaborates user code
sees it. It is accepted only as an absolute path of a real directory, not a link. After the last part `raven verify` removes `audits`, also when the rest of the run directory is kept.

```odin
// cli/audit_results.odin
Audit_Inputs :: struct { directory, modules: string } // the private audit directory; the private olean directory of the command, "" when it has none
audit_result_lookup :: proc(store: string, own: rule.Digest, at: Audit_Inputs) -> (text: string, found: bool)
audit_result_store  :: proc(store: string, own: rule.Digest, at: Audit_Inputs, inputs, text: string) -> bool
```

- `own` is the digest of `RavenAudited.olean`. Olean files are reproducible: the same source gave the same bytes in two directories for three of three files (run).
- Under `locks/HHH` of `own` (`reuse.file_lock`, waiting): look up; if absent run the audit and store. The second part waits and then finds it.
- The file `HEX(own)` holds `sum HEX` of the rest, then one line `own|dep RELATIVE DIGEST` per line of `RESULT.inputs`, an empty line and the result text. It is written with `publish_files`.
- A path below `directory` is `own`, a path below `modules` is `dep`. **Any other path: nothing is stored.** On lookup every line is hashed again at its place in the current command and must be equal.
- Nothing is looked up or stored if the caller has a `LEAN_PATH` of its own, or if a directory of the search path contains `Init`, `Std`, `Lean` or `Lake`, as a directory or `.olean`.
- Rejections are stored like passes. `validate_audit` judges the text in both cases, so label and message stay those of the asking command.
- An error here means: audit without the store.

`run_capture` of the compile step stays before the lookup. The file is still compiled for the audit; only the audit is not repeated.

### 4.4 `audit_compile`

Unchanged: signature, compile step, the texts of the errors, and the arguments of the interpreted form (`lean --run DIRECTORY/Audit.lean MODE OLEAN RavenAudited RESULT`), which several tests compare. New order:

1. Compile step as today.
2. Lookup (4.3).
3. Compiled form with the same four arguments. Success = exit 0 and a result file that parses as JSON.
4. Not successful, by exit code, signal or a missing or broken result: remove `RESULT`, run the interpreted form. Its outcome counts and its output is shown as today.
5. Store (4.3).

`Audit.lean` is written to the directory only for the interpreted form. The environment of steps 3 and 4 has `RAVEN_AUDIT_LEAN_PATH` with the former value of `LEAN_PATH`, and neither `LEAN_PATH` nor `LEAN_SYSROOT`.
The compile step keeps `LEAN_PATH`.

One recorded expectation depends on this. `tests/adversarial/cli/fake_tool.py` logs `LEAN_PATH`, and `expected.json` contains it for all 93 audit steps (`lean --run`) of 42 cases. The fake must also log `RAVEN_AUDIT_LEAN_PATH`,
and in these 93 steps, and only there, the name changes; the value stays. Then the suite also proves that `LEAN_PATH` is gone from the audit. The other fakes of `lean` were read and need no change: `tests/port_regression.py` compares the variable of the
compile step only, `tests/cli/main.odin` drops the variables of the audit lines, `tests/project_verify.py` and `tests/stage4_lean_abi.py` do not look at it.

## 5. Part B: the slots

### 5.1 `reuse/slots.odin`, `slots_posix.odin`, `slots_windows.odin`

`ODIN-PACKAGES.md` gives locks to `reuse`, and a replay can only drive a package that is not `main`.

```odin
Slot_Pool :: struct {
	dir:       string,      // lifetime: borrowed from the caller
	count:     int,
	ticket:    File_Lock,   // 0: not in the queue
	number:    u64,
	allocator: mem.Allocator,
}
Slot :: struct { lock: File_Lock, index: int }
Slot_Result :: enum {Failed, Waiting, Got}

slot_try     :: proc(p: ^Slot_Pool) -> (Slot, Slot_Result) // never blocks
slot_leave   :: proc(p: ^Slot_Pool)                        // gives up the place in the queue
slot_release :: proc(s: ^Slot)
slot_lend    :: proc(s: Slot, on: bool) -> bool            // whether a child started now inherits it
slot_taken   :: proc(dir: string, index: int, allocator: mem.Allocator) -> bool
slot_count   :: proc(cores: int, memory: i64) -> int
```

Files: `guard`, `slot.0` to `slot.N-1`, and `ticket.NUMBER` with 16 hex digits. Each is held by an exclusive `flock` through `lock_fd`.

`slot_try`, under `guard` taken without waiting (busy: `Waiting`):

1. Without a ticket: number = the highest existing number + 1, create and lock the file. With one: set its modification time.
2. Look at every ticket with a lower number. If its lock can be taken, its run is dead: delete it. If its time is older than 10 s, its run is suspended (Ctrl-Z): pass it. Otherwise: `Waiting`.
   A ticket may vanish after the directory was read, because `slot_leave` takes no `guard`. So when `lock_fd` gives `.Failed`, or the time cannot be read, ask `lstat` for the name: `.Not_Exist` means that the run has left, go on with the next ticket.
   Only a ticket that is still there makes the call `Failed`. (`lock_fd` cannot tell the two apart: it gives `.Failed` for a missing file, and also when the name was removed between its `open` and its `lstat`.)
3. Try `slot.0` to `slot.N-1`. None free: `Waiting`. Else delete the own ticket and return `Got`.

`Failed` from any step first gives up the own ticket, so that a run without the shared limit never stands in the queue.

`slot_leave` does nothing without a ticket. Otherwise it unlinks the ticket and **then** closes the lock. The order matters: closed first, another run could delete the dead ticket and a third one create the same number, which the unlink would then remove.

It does not take `guard`, although the review asked for that together with the check in step 2. The check alone closes the race, and waiting for `guard` would add a new stall: a run suspended by Ctrl-Z inside `slot_try` holds `guard`,
and the runner that waits for it could no longer collect its own children. One unlink is atomic: a concurrent `slot_try` sees the ticket and waits once more, or does not see it. New numbers are only given under `guard`, so the name cannot come back during step 2.
Run with a Python model of this protocol on real `flock` (6 processes, 2 slots, 6 s): without the check, 1 spurious `Failed`; with it, 7 vanished tickets were met, 0 `Failed`, and never more than 2 holders.

`slot_release` calls `flock(LOCK_UN)` before `close`: a process that outlived the part and inherited the descriptor then holds nothing. While the part runs, the inheritance keeps the slot taken if only Raven was killed and Lean still works.
`slot_lend` sets and clears `FD_CLOEXEC` directly around `os.process_start`, so a child inherits only the slot of its own part. The runner has one thread.

Lock order: slot, then the locks of 4.2 and 4.3. A holder of one of those never waits for a slot. `RAVEN_COMPILE_SLOTS` keeps its own directory; a compiler holds that slot and starts no Raven command.

### 5.2 The runner: `cli/verify_slots_posix.odin` and small edits in `cli/verify_run_posix.odin`

- `formal.schedule_ready(s: ^Schedule) -> bool`: whether `schedule_next` would give a part. It changes nothing but `first_waiting`. `schedule_next` keeps its meaning.
- `fill` begins with `waiting = false`. While a part is ready: take the inherited slot if it is unused, else `slot_try`. `Waiting`: set `waiting = true` and return, with the ticket. `Got`: `schedule_next`, start, keep the slot in `Running`.
  **When the loop ends because no part is ready, it calls `slot_leave`.** So after `fill` the run has a ticket exactly when `waiting` is true. Without this an inner run could wait with a ticket, then start its last ready part in the inherited slot, which became free,
  and keep a ticket that nobody uses; every other run would stand behind it for up to 10 s although a slot is free.
- The loop: if `waiting`, `waitpid` with `WNOHANG`; if no child ended, sleep 50 ms and `fill` again. Otherwise `waitpid` blocks as today. "Parts wait but none runs" is an error only when nothing waits for a slot.
- `finish_part` releases the slot before it reports and before `verify_after_part`. It does not touch the ticket: `fill` runs after every finished part and decides. `run_plan` calls `slot_leave` on every return, also after an error.
- `Running.start` is set after the slot was obtained. The waiting time of the run is the time during which a ready part had no slot: from the `fill` that set `waiting` to the next `fill` that leaves it false.
- Children get `RAVEN_VERIFY_SLOT=DIR/slot.I`, in `advance`, not in `part_steps`, because those texts are in the keys of the reuse.
- An inner run accepts `RAVEN_VERIFY_SLOT` if the directory is its own slot directory and `slot_taken` says that the slot is held. Then it has one slot from the start. A stale variable is ignored.
- Every part takes a slot, whatever its kind. That is one rule for Lean, Veil, Quint, replays and `odin build`.
- `Failed`: one line `raven: cannot use the verification slots in DIR; running without the shared limit`, then only `--jobs` counts.

A run with a smaller N uses only the first N slots. While it is the oldest in the queue others wait behind it. That costs time and nothing else.

### 5.3 The default

`slot_count(cores, memory)` = the smaller of `cores*5/8` and `memory / 3 GiB`, at least 2, at most 64. Unknown memory (0): only the cores. Memory from `core:sys/info.ram_stats`, cores from `os.get_processor_core_count`.

Reasons: a Lean process kept 1.5 cores busy (1.62 CPU s in 1.10 s). The measurement is in section 7: with three runs, 6 parts were as fast as 12 and needed 60 % of the memory, 3 parts were 37 % slower.
One run is not slowed down on 10 cores, because `--jobs` is at most 4 by default. On 4 cores it runs 2 parts instead of 4. Three GiB is a margin over the 1.7 GB of the largest Lean process seen here. **Veil was not measured.**

## 6. What Quint and Lean must establish

Quint: the queue is a state machine over processes that die. `specs/verify_slots.qnt` is `prototype/verify_slots.qnt` from the notes: three runs, two slots, actions `got`, `wait`, `finish`, `leave`, `crash`.
`safe` holds for all 972 reachable states with Veil (run). `neverFullQueue`, `neverBoth` and `neverFreeWithQueue` are violated (run). The replay calls `reuse.slot_try` for `got` and `wait` and compares what the code decided;
three `Slot_Pool` values in one process are three runs, because `flock` belongs to the open file. `crash` closes the descriptors without deleting a file. The model gives a run several steps between two calls of `slot_try` and lets it leave at any time; that the runner does leave (5.2) and that a ticket vanishes in the middle of a call (5.1) are below its granularity
and are tested by S10 and S11.

Lean: nothing new. The decision to run a stored program is `may_reuse_program`, already proved. That `reachesOther` equals the old loop is argued in 4.1 and tested, not proved: `partial` definitions over `Environment` have no equations to prove with.

## 7. Measurement of whole runs

Copies of six Lean files and three models of this repository, `--fresh`, 10 cores, 32 GB. "New audit" is the prototype behind a shim, "N" is emulated with `--jobs`. Peak memory is the sum of the resident sizes, which counts shared pages more than once.

| Runs at once | Audit | Parts at once | Wall s | CPU s | Peak memory |
| --- | --- | --- | --- | --- | --- |
| 1 | today | 4 | 16.4 | 78 | 7.4 GB |
| 3 | today | 12 | 35.3 | 260 | 21.5 GB |
| 1 | new | 2 / 4 / 5 / 8 | 10.8 / 12.0 (first run 14.7) / 9.7 / 12.8 | 38 / 49 / 44 / 56 | 1.0 / 1.2 / 1.6 / 2.3 GB |
| 3 | new | 3 | 29.7 | 152 | 2.4 GB |
| 3 | new | 6 | 21.6, 23.6 | 164, 171 | 2.7 GB |
| 3 | new | 9 | 24.1 | 177 | 3.4 GB |
| 3 | new | 12 | 20.4 | 168 | 4.3 GB |

One sample per cell except where two are given, with other work on the machine: differences below about 3 s mean nothing. The implementation repeats 1 and 3 runs with the real binary, before and after, and records them here.

### 7.1 Implemented binary

Five standalone proofs copied to each temporary project, including
`Verified.lean` and `RateLimiter.lean`. Each run used
`--fresh --jobs 4`. The implementation used the machine default of six
shared slots. The single run started with a cold audit cache, and the
three runs shared the warmed cache. All processes exited 0.

| Runs at once | Binary | Wall s | CPU s | Summed peak RSS (MiB) |
| --- | --- | ---: | ---: | ---: |
| 1 | Baseline | 14.7 | 27.6 | 7,846 |
| 3 | Baseline | 18.8 | 89.7 | 21,691 |
| 1 | Implemented | 10.7 | 14.6 | 1,490 |
| 3 | Implemented | 9.4 | 31.8 | 2,034 |

The three implemented runs reported slot waits of 3.3 s, 0.1 s and 3.3 s.
This measurement is Lean-only. The mixed Lean and Quint measurements above
are from the prototype.

## 8. Files

| File | Change |
| --- | --- |
| `lean-odin/Audit.lean` | replaced by the prototype |
| `cli/audit.odin` | `audit_compile` as in 4.4 |
| `cli/audit_program.odin`, `cli/audit_results.odin` | new |
| `cli/lean.odin` | `cmd_lean` reads and unsets `RAVEN_AUDIT_RESULTS`; the olean directory is passed to the audit |
| `reuse/slots.odin`, `reuse/slots_posix.odin`, `reuse/slots_windows.odin`, `reuse/slots_test.odin` | new |
| `formal/schedule.odin`, `formal/schedule_ready_test.odin` | `schedule_ready` and its comparison with `schedule_next` |
| `reuse/store.odin` | expose the existing digest wire encoding to the audit result store |
| `cli/verify_slots_posix.odin` | new: environment, default, inherited slot, waiting time |
| `cli/verify_run_posix.odin`, `cli/verify.odin` | 5.2; make and remove `audits`; the check of `RAVEN_VERIFY_SLOTS`; usage text |
| `cli/verify_reuse.odin` | **shared with raven-reuse-inputs:** the six audit and slot variables in the `return false` case of `reuse_env_name`, and the compiled audit key in the Lean part inputs |
| `formal/closure.odin` | **shared:** exact allowlist entries for `core:c` and `core:simd` |
| `mise.toml` | **shared:** `test:lean-audit` in the parallel `[tasks.test]` and shared test prerequisites |
| `specs/verify_slots.qnt`, `tests/lean_audit.py`, `tests/lean_audit/replay/main.odin`, `tests/lean_audit/*.lean` | new |
| `tests/port_regression.py` | `SHA_AUDIT_LEAN` for the new text |
| `tests/regression/verify-slots-oldest-ticket.itf.json` | six-state queue trace that distinguishes M6 from the production queue |
| `tests/project_verify.py`, `tests/verify_reuse.py` | private slot pools for the scratch projects |
| `tests/native_helpers/golden/real-quint.json` | recorded codegen diagnostic for the independent slot model |
| `tests/adversarial/cli/fake_tool.py` | the environment log also has `RAVEN_AUDIT_LEAN_PATH` |
| `tests/adversarial/cli/expected.json` | the 93 `lean --run` steps: `LEAN_PATH` becomes `RAVEN_AUDIT_LEAN_PATH`, same value; no other byte changes |
| `README.md`, `ODIN-PACKAGES.md` | the three variables, the two caches and that they may be deleted while nothing runs, csimp; the slots in `reuse` |

`reuse/program_posix.odin` owns the `flock` binding used by the slots.

## 9. Acceptance tests: `tests/lean_audit.py`

Expected texts are literals from this document or from the messages in `Audit.lean`, never output of the program under test. Every case has its own scratch project below `.raven`, HOME, audit directory and slot directory.
"Both forms" means: once with the real `lean`, once with a directory that contains only a script `lean` that starts the real one, which rule 1 of 4.2 sends to the interpreter. The driver proves which form ran: a program exists in the store and the script saw no `--run`, or the reverse.

| | Case | Expected |
| --- | --- | --- |
| L1 | Both forms over all fixtures of `tests/lean_negative` and `tests/adversarial/bridge/fixtures` with `audit-file defs` | equal exit, stdout and stderr; for `CustomAxiom`, `Reduce`, `UnsafeExport`, `SkipKernel`, `ImplBy` exit 1 and the named reason |
| L2 | Both forms: `@[csimp]`, also `scoped`; `@[extern]`; `set_option warn.sorry false` before `theorem usesSorry : False := sorry`, which compiles without a warning, so that only the audit can reject it | exit 1 with `slow_eq_fast takes part in @[csimp]`, `is marked @[extern]`, `usesSorry depends on sorryAx` |
| L3 | Both forms: a split entry, a bad dependency, a split bad dependency, a duplicate body in the entry and in a dependency | the bad ones: `kernel rejected the module` and the name of the theorem; the good ones pass |
| L4 | A file that prints a complete forged result and `axiom audit ok`, with a custom axiom | exit 1, `is a custom axiom` |
| L5 | The project has `Lean.lean` or `LEAN_PATH` has a `Lean.olean` | a good proof passes and a bad one is rejected in both forms |
| L6 | One changed byte in the stored program, same size and time | it is built again; the verdict is right; the changed program never ran |
| L7 | A second Raven binary embeds different `Audit.lean` text. A separate proof is checked again before and after changing its sibling compiler's modification time. | Both audit texts keep their own program. The unchanged proof inputs reuse the pass. Changing the compiler triggers a fresh audit and program build. |
| L8 | Two processes at once, the compiler held by the script | one build, both verdicts right |
| L9 | `leanc` missing; `leanc` exits 1; `leanc` makes a program that crashes; a program that crashes only during the audit | same verdict as L1 for one good and one bad proof; the line of 4.2 except when it is missing |
| L10 | Full disk: `RLIMIT_FSIZE` of 150000 bytes, less than the program and `audit.c`; also a read-only and a relative audit directory | same verdict, nothing published, no work directory with content left after the next build |
| L11 | A project with `X`, its definitions part and two proofs that import `X` | exactly three audits (counted by the script and in the interpreted form); all four `audit ok` lines for `X` and the proofs in the logs |
| L12 | As L11 with `X` rejected; then a stored result whose dependency was changed; then a stored result with one changed byte | each part reports the rejection with its own label; the changed ones are audited again |
| L13 | `RAVEN_AUDIT_RESULTS` in the environment of a `run_cmd` | not visible |
| S1 | Two runs with `RAVEN_VERIFY_SLOTS=2` and parts that are held | never more than 2 parts at once in total, both runs finish, the waiting lines on stderr, stdout as without slots |
| S2 | One run has 12 parts, a second starts later with one; N = 1 | the part of the second starts after at most one further part of the first |
| S3 | `kill -9` of a run that holds the only slot, and of one that is first in the queue | the next run goes on; after the killed run's child has ended no slot is taken |
| S4 | N = 1 and a replay that runs `raven verify` with `--jobs 4` on another project | finishes; the inner parts run one after another |
| S5 | A suspended run (`SIGSTOP`) first in the queue | after about 10 s the next one goes on |
| S6 | A slot directory that is a file; `RAVEN_VERIFY_SLOTS` = `0`, `x`, `1025` | the run goes on with the line of 5.2; exit 2 |
| S7 | A part that waited 3 s | its reported seconds do not contain them |
| S8 | `slot_count`: (10, 32 GiB) → 6, (4, 16 GiB) → 2, (8, 8 GiB) → 2, (64, 256 GiB) → 40, (128, 1 TiB) → 64, (10, 0) → 6 | unit test |
| S9 | The replay of 160 traces at seed 42 | all pass |
| S10 | N = 2. Another run holds one slot with a part. An inner run with the inherited slot, `--jobs 2`, and a short and a long part: the long one waits, then takes the inherited slot when the short one ends. While the long one is held, a third run with one part starts and the other run's part ends | no `ticket.*` file exists once the long part runs; the third run starts its part within 5 s and not after 10 |
| S11 | Unit tests of step 2 of `slot_try` on one name: absent; a ticket held by another descriptor; a ticket without a holder; a directory. Then two pools, one of which waits and leaves in a loop from a second process | gone, waiting, deleted, `Failed`; the loop never gives `Failed` |

Mutation controls. Each is a changed copy; the unchanged copy passes first in the same task.

| | Edit | Must fail |
| --- | --- | --- |
| M1 | `reachesOther` answers `false` for a foreign axiom | L2, `usesSorry` passes |
| M2 | `csimp` stays empty | L2, `slow_eq_fast` passes |
| M3 | `if named && (start.find? thm.name).isNone then continue` as `if named then continue` | L3, duplicate body |
| M4 | the key without the bytes of `AUDIT_PROGRAM` | L7 |
| M5 | lookup without the `dep` lines | L12 |
| M6 | `slot_try` without step 2 | the replay; S2 |
| M7 | the inherited slot is ignored | S4 does not finish; the driver stops it after 60 s |
| M8 | `slot_release` without `LOCK_UN` while a child process holds the descriptor | the unit test of `slot_release` |
| M9 | `fill` without `slot_leave` | S10, the ticket stays |
| M10 | step 2 of `slot_try` gives `Failed` for an absent ticket | S11, the first unit test |

M1, M2 and M3 were run for this design with exactly these fixtures: each mutant reported no problem where the unchanged program reports one.

## 10. The mise task

```toml
[tasks."test:lean-audit"]
depends = ["build:cli", "test:formal-unit", "test:reuse-unit"]
description = "Lean audit in both forms, shared compiled audit, one audit per file, machine-wide verification slots and mutants"
run = "python -B tests/java_free.py python -B tests/lean_audit.py --shared-units"
```

The parallel `[tasks.test]` includes `test:lean-audit`. The shared unit tasks run `odin test reuse` and `odin test formal` with
`-vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`. The driver runs independent cases with at most three at a time: L1 to L13; `raven quint verify specs/verify_slots.qnt --invariant safe`; the three refutations; the replay; S1 to S11; then M1 to M10. S2, S5, S7 and S10 run alone, because they measure time.
Arguments select cases, `model` or `mutants`, as in `tests/verify_reuse.py`. M1 to M3 need no Odin build: the changed text is compiled with `lean -c` and `leanc` directly.

## 11. Implementation instructions

1. Read `AGENTS.md`, the skills odin-coding, raven-lean and raven-quint, and the safety guide. Type check after every edit.
2. Record the time of one and of three `raven verify` with the unchanged binary (`prototype/measure_slots.py` in the notes, without its shim). It cannot be repeated later.
3. Write L1 to L4 first and run them against the unchanged binary. Expected failures now: csimp in L2 and nothing else in the interpreted form.
4. Copy `prototype/Audit.lean` to `lean-odin/`, `prototype/verify_slots.qnt` to `specs/`. Do not change their meaning. Update `SHA_AUDIT_LEAN`.
5. `audit_compile`: the environment of 4.4 first, still interpreted. Add a helper that removes names from an environment; `env_with` only adds. In the same step change `fake_tool.py` and `expected.json` as in 4.4: replace the name textually behind `"args": ["--run", ...], "env": {"`, which hits exactly the 93 steps, and do not write the file again from parsed JSON, which would change its layout.
   Run `test:lean`, `test:native-helpers` and `python tests/adversarial/cli/run.py`.
6. `cli/audit_program.odin` in the order of 4.2, then L5 to L10. Every early return closes the lock and discards the work.
7. `cli/audit_results.odin` and the variable in `cmd_lean`; then L11 to L13. In `lean_build_module` the olean directory is `ctx.olean_dir`; `cmd_lean_native` and `audit-file` have none and pass `""`.
8. `formal.schedule_ready` with a unit test that compares it with `schedule_next` on a copy of the state.
9. `reuse/slots*.odin` with S8, S11 and the test for M8, then the replay. Do this before anything in `cli`.
10. The runner as in 5.2. Read `RAVEN_VERIFY_SLOT` before `verify_environment`, and add it and `RAVEN_AUDIT_RESULTS` to `VERIFY_REMOVED_ENV`. A usage error of `RAVEN_VERIFY_SLOTS` comes before anything is printed or written.
11. The scratch projects of `tests/project_verify.py` and `tests/verify_reuse.py` must not share the slots of the user: set `RAVEN_VERIFY_SLOT_DIR` in their environment if their HOME is not private, and `RAVEN_VERIFY_SLOTS` where a case expects more parallel parts than the default of a small machine.
12. The edits in the shared files exactly as in section 8.
13. Windows: `slots_windows.odin` returns `.Failed`; `odin check cli -target:windows_amd64` and `-target:linux_amd64` must pass.
14. README, `ODIN-PACKAGES.md`, the comment at the top of `cli/audit.odin`.
15. Run `verify:packages`, `verify:tidy`, `test:cli`, `test:verify-reuse`, `test:project-verify`, `test:lean`, `test:native-helpers`, `test:build-reuse`, `test:adversarial`, `test:lean-audit` and the safety check. `test:adversarial` is part of `mise run test` but not of the gate of this slice, so only this step finds a mistake there. Repeat the measurement of section 7 with the real binary. Report every check that did not run.

## Implementation verification

The installed Veil checker explored 972 states and established `safe`.
Raven found counterexamples to `neverFullQueue`, `neverBoth` and
`neverFreeWithQueue`. The production pool replayed 160 Rust simulator
traces at seed 42. The six-state oldest-ticket regression passed the
production replay and failed the mutant that ignores older tickets.
The process test also rejected that mutant with an older ticket held by
a suspended contender. The release test keeps an inherited descriptor
open in a child while checking that the part can release its slot.

The audit implementation was exercised on Darwin arm64. Odin cross-checks
covered the Linux and Windows CLI targets. No equivalent native Lean runtime
measurement was made on those targets.

### Integration with pass reuse

The embedded Raven source identity covers the audit source, the CLI audit and
slot implementations, and the formal and reuse packages. Lean part inputs also
record the compiled audit program key or the interpreted-only toolchain choice.
The executable is a cache product of that key. It is validated by the program
store when an audit runs. L7 checks that a proof pass is reused with the same
key and invalidated after changing the sibling compiler's modification time.

The pinned Odin `core:c` package provides C-compatible types and constants.
`core:simd` supplies vector operations and loads and stores through
caller-provided memory. Neither top-level package calls foreign procedures or
accesses system resources. The replay scanner accepts those two exact imports.
The unit cases also cover rejection of `core:c/libc`, `core:c/frontend` and the
architecture-specific SIMD packages.

## 12. Left open

- Each file is still compiled twice, once for the project and once as `RavenAudited`. That is now dearer than the audit, but the second artifact is what keeps the audited bytes private.
- Slots bind the parts of `raven verify` only. `raven lean prove` or `raven quint verify` started by hand, `raven builds odin` and other tools do not count.
- Compiled audits are shared per user, not between users. Slots do not work across machines or on a file system without `flock`.
- The compiled form was built and run on Darwin arm64 only. On another system the `--ready` check decides, and a failure means the interpreted form.
- Whether a complete imitation of the Lean library on `LEAN_PATH` could have forged a verdict before this slice was not tried. After it the path is closed.
- A user who already owns a proof with `@[csimp]` sees a new rejection. Stored passes of `raven verify` do not hide it, because the binary is part of every key.
- Somebody who can write to the cache as the same user can replace a program together with its record. The same person can replace `raven`.

**Gekko gaps:** none. This slice has no window, GPU or text code. No code shared by Emaki and Bukko was looked at.
