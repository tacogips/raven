# Reusing passed parts in `raven verify`

Design for base commit `5e1213c`. There is no Rust reference: the reference is the behaviour at the base commit.

A **part** is one entry of the plan of `raven verify` (`formal.Part`). A **pass** is a part whose last process ended with exit 0.
The **key** of a part is a SHA-256 over everything that can change its verdict. A **record** is one stored pass.
The **store** is the directory of the records. Parts of kind `Tool` prepare something for others and are not counted.

## 1. Verified gap

"Read" means taken from the source, "run" means observed.

| Gap | Where | Evidence |
| --- | --- | --- |
| Every run starts every part of the plan. Nothing remembers a pass | `run_project` `cli/verify.odin:237`, `fill` `cli/verify_run_posix.odin:213` | read |
| A successful run deletes its directory, so no evidence of the pass is left either | `clean_run` `cli/verify.odin:207` | read |
| Nothing computes what a part depends on. `Part.inputs` serves the selection only: a Lean part names one file, not its imports; a build names a directory, not the packages it imports | `lean_parts`, `model_parts`, `replay_parts` in `formal/discover.odin`, `formal/replay.odin` | read |
| The schedule cannot start with a part that is already settled | `schedule_make` `formal/schedule.odin:24` | read |
| Owner measurement, two jobs, unchanged project: 45 models 2216 s, 59 proofs 1329 s, 19 definitions 853 s | brief | not repeated here |

What exists and is kept: `ensure_ir_worker` (`cli/ir.odin`) already decides by content and not by time, publishes by rename,
and has its own FNV stamp. Its behaviour does not change.

### 1.1 Measurements for the decisions

Darwin arm64, 10 cores, load 28 to 47 from other work, so wall times are upper bounds.

| Question | Result |
| --- | --- |
| SHA-256 of `core:crypto/sha2` with `-o:none` | 230 to 320 MB/s |
| Quint binary, 99 MB | 0.42 s to hash |
| `core` and `base` of Odin | 1749 files, 36 MB, about 0.15 s of hashing |
| Compiler source list of one replay | 311 files and 10 `#load` files, 3.4 MB |
| `quint --version` 0.35 s, `odin version` 0.09 s, `cc --version` 0.08 s, `lean --version` 0.06 s, `mise where` 0.05 s, `odin root` and `xcrun --show-sdk-path` 0.02 s | once per run |
| `odin check` refuses `-export-dependencies`; only `build`, `run` and `test` write the list | run |
| That list contains `_test.odin` files and what they `#load`, and expands `#load_directory` to files. It does not name a foreign library that was not linked | run |
| `quint run --backend rust` with `--n-threads` 1, 2, 5, 10, same seed | the same 100 traces, the same CPU time |

An unchanged project therefore needs about two seconds, most of it for identifying Quint.

### 1.2 Threads of a Veil checker: measured, not bounded

Quint starts a checker with one subtask per core and has no option for it. `LEAN_NUM_THREADS` in the environment does bound the
threads. Two cached checkers, wall and CPU seconds:

| `LEAN_NUM_THREADS` | checker A | checker B |
| --- | --- | --- |
| unset (10 cores) | 1.95 / 7.29 | 1.55 / 4.01 |
| 5 | 2.73 / 7.28 | 2.33 / 3.96 |
| 2 | 8.29 / 7.51 | 6.33 / 3.98 |
| 1 | not finished after 12 s | not finished after 12 s |

A bound saves no CPU time and makes a single check 1.4 to 4 times slower; with one thread neither checker ended in time. With
`--jobs 4` on 10 cores the bound would be 2 or 3 threads. The brief asks for the bound only when a single run does not become
noticeably slower, so **Raven does not bound the threads**. Reuse removes the repeated checks that caused the load. The
simulator needs no bound either, see above. Do not add an option for it.

## 2. User journey

```text
$ raven verify
...inventory...
raven verify: 9 parts, 0 skipped, 0 unresolved
reused  proof proofs/Q.lean
ok      proof proofs/P.lean (3.1 s)
raven verify: 9 passed, 0 failed, 0 blocked, 0 unresolved, 0 skipped
raven verify: 2 ran, 7 reused

$ raven verify --list
...inventory and count line as today...
would run    model specs/clock.qnt: no stored pass for these inputs
would run    build ui/replay: a replay that runs needs it
would reuse  proof proofs/Q.lean
raven verify: 2 would run, 7 would be reused

$ raven verify --fresh          # or RAVEN_VERIFY_FRESH=1
raven verify: 9 ran, 0 reused
```

- The existing lines keep their text and order; tests of other projects match them. The decisions of `--list` come after the
  count line, so a reader of the inventory stops at that line. The new summary line comes directly after the
  existing summary line and is printed always, also with 0 reused. `passed` includes reused parts. `ran` counts parts that were
  started, whatever their end. Blocked parts are in neither number.
- `--list` starts no part and writes nothing. It may start the version commands of 4.4.
- `--fresh` and `RAVEN_VERIFY_FRESH` (any value except empty and `0`) reuse nothing. Their passes are stored: they did run.
  `--fresh --list` lists every part as `would run ...: --fresh`. `--starter` still accepts no other argument and reuses nothing.
- When every part is reused, no run directory is made and no tool part runs.
- Exit codes do not change.

Reasons after `would run`, first match: `--fresh`; `cannot be reused: REASON` (4.6); `no stored pass for these inputs`;
`a replay that runs needs it`. An ordinary run prints the second kind once per part before the parts start, as
`note: LABEL cannot be reused: REASON`, so that a permanently slow part is explained.

## 3. Invariants

- I1 A reused part has a record of a pass whose key equals the present key. Verdicts other than a pass are never stored.
- I2 A key is only given when every input was found and read. Otherwise the part runs and stores nothing.
- I3 A record is only written when the inputs did not change while the part ran, including a change that was undone.
- I4 A record that is missing, damaged, foreign, of another format or not a regular file counts as missing. It is never an error.
- I5 No decision to reuse depends on a modification time, a file size or the order of runs.
- I6 A part that is not a pass removes the record of its key, so a contradiction found by `--fresh` is not covered up later.
- I7 The store never makes a run fail. If it cannot be written, one `note:` says so and the exit code is that of the parts.
- I8 The store holds at most `STORE_LIMIT` = 4096 records of at most 4096 bytes.

I3 came out of the model of section 7. Hashing before and after is **not** enough: with a file changed from A to B before the
process reads it and back to A before the second hash, both hashes agree and the pass of B would be stored for A. The second
capture therefore also compares a **witness** per input: device, inode, size and status change time. It is only used to refuse,
only within one run, and never read from a record, so it does not contradict I5. `touch`, `chmod` or an atomic save of equal
content during a run cost one stored pass, nothing else.

## 4. What the key contains

The key is SHA-256 over the format number, the kind and all facts, sorted and each encoded as tag, NUL, decimal length, NUL, bytes.

### 4.1 Every part

- the absolute path of the project root (traces and messages contain it);
- the [embedded Raven source identity](raven-reuse-inputs.md#14-part-c-raven-source-identity), which covers `Audit.lean`, the embedded support files and the wrapper of Veil;
- every step of the part: `argv`, `env`, `write_text`, the paths, `count`. Take them from `part_steps` itself, called with
  `raven` = `@raven`, the directory of the part = `@self` and the directory of its k-th need = `@need<k>`. So all options of
  raven.json, seed, samples, steps and flags are covered without a second list. `RAVEN_ODIN_FLAGS` is covered this way for a
  Build only; Extraction and Vectors add it themselves (4.2);
- the keys of its needs that are not tools, in the order of `after`. One need without a key: this part has none;
- the environment variables of 4.5; the operating system and release from `uname`.

Not contained: `--jobs`, `--fresh`, the selection, `detail`, `renew`, the run directory, a comment or the layout of raven.json.

### 4.2 Files by kind

| Kind | Files and tools |
| --- | --- |
| Setup | never reused: it inspects links and directories of the checkout. It takes milliseconds and always counts as run |
| Codegen | the manifest, the closure of its `spec`, every file named `PREFIX*.gen.odin` beside it; Quint |
| Extraction | the words of `RAVEN_ODIN_FLAGS` (below); the extraction, the Odin closure of `source`, for `--fragment=advanced` the tree of the `raven:` collection when it lies in the project or in `RAVEN_SPEC_ROOT`; Odin; the tree `ir/` when `ir/cmd` exists in the project |
| Vectors | as Extraction, and Lean or Quint with the evaluator |
| Proof, Definitions | the Lean closure below `root`; Lean |
| Bindings | the bindings file, the Lean closure of `source`; Lean |
| Build | the Odin closure of the package; Odin; the C toolchain |
| Model | the Quint closure; Quint and the evaluator |
| Check (Veil), Refute | the Quint closure; Quint; Veil; for Refute also the evaluator that `refute_run` would use |
| Check (TLC, Apalache) | never reused in this pass: Java and its launcher are not identified |
| Replay of a model | through its needs Build and Model; the runtime files of 4.3 |
| Replay of traces | each checked-in trace, in order; Build through its need; the runtime files of 4.3 |

**`RAVEN_ODIN_FLAGS`** belongs to the parts that hand it to Odin, and to no other:

| Kind | How the variable reaches Odin | How it reaches the key |
| --- | --- | --- |
| Build | `part_steps` appends `odin_env` to `argv` (`cli/verify_steps.odin:108`) | through the step |
| Extraction, Vectors | not in the step: the child `raven ir` reads the variable for its `odin check` (`ir_collection_flags`, `cli/ir.odin:238`), in both fragments | one `add_value` per word of `split_flags`, with the tag `odin-flag.INDEX`: the facts are sorted, so the tag must carry the order |
| Replay | not at all; it runs the program of its Build | through the key of its Build |
| all others | not at all. The worker is built without it (`cli/ir.odin:191`), Bindings and Codegen start no Odin | not contained |

For Extraction and Vectors the list of permitted flags and the `-collection:` rule of 4.3 apply to these words too, exactly as for a
Build: a `-collection:NAME=DIR` resolves imports of the closure, a flag outside the list gives no key. `cli` splits the
variable once, for the steps and for the keys. With `--fragment=advanced`, `raven:` is resolved with the root that `ir_spec_root`
finds, placed before these words as `ir_collection_flags` does. The `flags` of an extraction in raven.json are options of
raven-ir, not of Odin; they are in the step and not subject to the list.

Observed at the base commit with fake tools and a project of two extractions: of its six parts only the two extractions and
the two vectors parts pass the variable to Odin; definitions, model and the worker build do not.

The traces of a simulated model need no fact of their own. They follow from the key of the Model part (1.1: seeded and
independent of the number of threads).

### 4.3 Closures

[More reusable replays and Lean parts](raven-reuse-inputs.md) extends these rules for ordinary
replays with dormant Odin files and for Lean files that are only compiled.

**Quint.** `formal.quint_source_imports`, transitively, resolved as `veil_snapshot` does. A missing import: no key.

**Lean.** `parse_import` on each line, transitively. A module is local when its file exists below `root`; otherwise its first
name must be `Init`, `Std`, `Lean` or `Lake`; otherwise no key. The path of a local import that does not exist but could
shadow a standard module is recorded as absent. No key when `LEAN_PATH` is set and not empty, or when a file of the closure has
one of these words as code: `include_str`, `IO`, `EIO`, `BaseIO`, `System`, `FS`, `initialize`, `builtin_initialize`,
`load_dynlib`, `extern`. Interpolated terms and quoted identifiers also make the closure uncertain
when the scanner cannot classify their code. Such a file can read something Raven cannot see.

**Odin.** Start with the package directory (or the single file for an extraction of a file). For a directory: the sorted
list of its `.odin` names, and each such file whatever its suffix or build tags, because the compiler parses `_test.odin`
files too and a superset is safe. In each file, outside comments and strings:

- `import "P"`: `core:`, `base:` and `vendor:` belong to the compiler (4.4); `NAME:rest` is resolved with the
  `-collection:NAME=DIR` of the flags, `shared:` below the compiler root; without a colon relative to the directory of the
  file. An unknown collection: no key. The directory is followed; an absent directory is recorded as absent, because the
  import can stand in a `when` branch;
- `#load`, `#load_hash`, `#exists`, `#load_directory` and `foreign import` accept `NAME:rest` like an import does (run for `#load`
  and `foreign import` with Odin dev-2026-12; the witness of R2 covers the others). Resolve them with the same rule: `core:` and `base:` are covered by the compiler, `vendor:` and `shared:` add that
  tree, a known collection gives its file, an unknown one no key. Never record the text `DIR/NAME:rest` as an absent file;
- `foreign import NAME "P"` and `foreign import NAME { ... }`: `system:` names are covered by the system release and the C
  toolchain; other literals are files relative to the file, recorded with content or as absent. If the braces or the operand
  contain anything but string literals and commas: no key. The attribute `extra_linker_flags` can name libraries anywhere: no key;
- `#load("P" ...)`, `#load_hash("P", ...)`, `#exists("P")`: that file, or absent. `#load_directory("P")`: the sorted list of
  names and every regular file in it. The first argument is not a single string literal: no key.

Only these flags keep the key; any other flag of the build gives none, for example `-extra-linker-flags`, which can name
libraries anywhere: `-define:`, `-collection:`, `-custom-attribute:`, `-o:`, `-debug`, `-vet` and `-vet-*`, `-strict-style`,
`-disable-assert`, `-no-bounds-check`, `-target:`, `-microarch:`, `-sanitize:`, `-thread-count:`.

**Runtime of a replay.** A replay is a program and can read any file. Its closure is certain only if

- no project package of the build closure can do so. This is a list of what is permitted, because many packages of `core` open
  files (`encoding/xml`, `encoding/ini`, `path/filepath`, `flags`, `image`, `time/timezone`, ...). Outside files that are byte for
  byte an embedded `quint-odin` file (`support.import_files`) only these imports are permitted: `core:` with `bufio`, `bytes`,
  `container/...`, `crypto/sha2`, `encoding/endian`, `encoding/hex`, `encoding/json`, `fmt`, `hash`, `io`, `math`, `math/...`,
  `mem`, `path/slashpath`, `reflect`, `slice`, `sort`, `strconv`, `strings`, `sync`, `thread`, `time`, `unicode`, `unicode/utf8`;
  `core:os` with the names `args`, `exit`, `stdout`, `stderr`, `write_string`, `write`; `core:mem/virtual` with the names `Arena`
  and `arena_*`; `base:builtin`, `base:runtime`, and `base:intrinsics` without the word `syscall`; packages of the project.
  Names are exact, `...` stands for any subdirectory. Every other `core:` or `base:` import, every `vendor:` or `shared:`
  import, and the word `foreign` (an import or a block without a library) make it uncertain; or
- raven.json says what it reads: `"replays": {"ui/replay": {"inputs": ["ui/fixtures"]}}`. `inputs` is a list of files or
  directories below the root, hashed recursively. An empty list is the statement that it reads nothing but its traces.

Otherwise the replay runs each time, with the reason `ui/clock.odin uses core:sys/posix; list what the replay reads under
replays.PATH.inputs in raven.json`. The build of it can be reused, but is wanted by the replay and so runs too (5). All
replays and builds of the measured project took under 100 s per kind, so the default is the safe one.

**Absent** is a fact: when the file appears, the key changes. An error other than "does not exist": no key.
A path is read through symbolic links and recorded under the path that was used.

### 4.4 Tools

One identity per tool and run, computed only when a part of the plan needs it. A program is found as the run would find it
(`RAVEN_TOOL_*`, then `PATH`); a mise shim is resolved with `resolve_real_tool`. Not found, or a failing command: no key.

| Tool | Identity |
| --- | --- |
| Odin | output of `odin version`, hash of the compiler, every regular file below `core` and `base` of `odin root`; `vendor` and `shared` only when a closure imports them |
| C toolchain | `cc --version`; on Darwin also `xcrun --show-sdk-path` |
| Lean | after `use_mise_lean`: output of `lean --version` (it names the commit), hash of the executable |
| Quint | output of `quint --version`, hash of the executable |
| Evaluator | every regular file below `rust-evaluator-*` in `QUINT_HOME`, else in `~/.quint`. None yet: no key |
| Veil | `.raven-ready`; per workspace `.quint-built`, `lakefile.lean`, `lake-manifest.json`, `lean-toolchain`, `Quint.lean`, `Quint/*.lean`; the evaluator below the Veil home. Without a marker: Check has no key, Refute records "no Veil" |

Trusted and written down in README.md: a Lean, Veil or system library that somebody edits in place without changing its version
is not noticed. `--fresh` covers that.

### 4.5 Environment

Name and value of every variable whose name starts with `RAVEN_`, `ODIN_`, `LEAN_`, `QUINT_`, `ELAN_`, `DENO_`, `NODE_`, `DYLD_`
or `LD_`, and of `SDKROOT`, `DEVELOPER_DIR`, `MACOSX_DEPLOYMENT_TARGET`, `CPATH`, `LIBRARY_PATH`, `LANG`, `LC_ALL`, `TZ`.
Left out because they name places or control Raven itself: `VERIFY_REMOVED_ENV`, `RAVEN_VERIFY_FRESH`,
`RAVEN_KEEP_TEST_SCRATCH`, `RAVEN_QUINT_KEEP_ALL`, `RAVEN_OUTPUT_DIR`, `RAVEN_BUILD_ROOT`, `RAVEN_VEIL_HOME`,
`RAVEN_VEIL_CACHE_GB`, and `RAVEN_TOOL_*` with `QUINT_HOME`, whose content is identified in 4.4.
Also left out: `RAVEN_ODIN_FLAGS`. It is not without effect, but it affects only the parts that start Odin on project code, and
4.2 puts it into their keys. In this list it would make every proof and model run again. The two rules belong together: do not
leave it out here without the facts of 4.2.

### 4.6 Reasons

A capture keeps the first reason why it has no key, one line, with the file relative to the root. Never a key without all facts:
`give_up` is final for the capture.

## 5. Which parts run

1. Before anything starts, take the key of every part in plan order and look it up.
2. A part is **reusable** when `rule.may_reuse` says so.
3. A Replay that runs needs the runner of its Build and the traces of its Model. These products are not stored. Going from the
   last part to the first, a Build or Model is **wanted** when a Replay after it runs. `rule.must_run(reusable, wanted)` decides.
4. Every other need is only a verdict. A reusable part stays reused when a need runs: its key contains the key of the need.
5. A Tool part runs when a part that runs has it in `after`, directly or through another tool.
6. The schedule starts with the parts that do not run settled as passed.

After a part ended: `rule.outcome_of(code)`. Not a pass: `store_drop`. A pass: capture again and ask `rule.may_store`.
The second capture reads project files again. A tool file whose witness is unchanged keeps its first hash, so that the 99 MB of
Quint are not read once per part. Writing happens at once, part by part: an interrupted run keeps what it proved.

## 6. Packages and API

| Package | Holds | May import |
| --- | --- | --- |
| `reuse/rule` (`reuse_rule`), new | the decisions, in the core fragment of raven-ir | nothing |
| `reuse`, new | captures (files, hashes, closures) and the store | `core`, `formal`, `reuse/rule` |
| `formal` | pure: scanners for the references of an Odin file and the unsafe words of a Lean file; preset of the schedule | `core` |
| `cli` | tools, environment, part to facts, output | all |

`reuse` is apart from `cli` because the replay and the closure test need it without package main. `reuse/rule` is apart from
`reuse` because raven-ir refuses imports.

```odin
// reuse/rule/rule.odin: exactly the file `prototype/rule.odin` of the shared notes
Digest, Outcome, Record, Inputs, FORMAT
same_digest, may_reuse, may_store, record_of, outcome_of, must_run

// formal/closure.odin
Reference_Kind :: enum {Import, Foreign, Load, Load_Directory}
Reference :: struct {kind: Reference_Kind, path: string}
Odin_References :: struct {
	list:    []Reference,
	problem: string, // "" or why the references are not certain
	runtime: string, // "" or what lets the package read files at run time
}
odin_references :: proc(text: string, allocator: mem.Allocator) -> (Odin_References, mem.Allocator_Error)
lean_reads_outside :: proc(text: string, allocator: mem.Allocator) -> (word: string, err: mem.Allocator_Error)

// formal/schedule.odin: Waiting becomes Passed. false, and nothing changes, for another state,
// a bad index, or after schedule_next was called.
schedule_preset :: proc(s: ^Schedule, part: int) -> bool

// formal: Replay_Config and Part get `inputs_declared: bool` and `runtime: []string`

// reuse/capture.odin
Cache :: struct {...}    // hashes of one capture round, by path; owner: the caller
Capture :: struct {...}  // facts of one part; borrows its Cache
cache_make     :: proc(allocator: mem.Allocator) -> (Cache, mem.Allocator_Error)
capture_make   :: proc(cache: ^Cache, allocator: mem.Allocator) -> (Capture, mem.Allocator_Error)
add_value      :: proc(c: ^Capture, tag, value: string)
add_file       :: proc(c: ^Capture, path: string)            // content, or absent
add_tree       :: proc(c: ^Capture, dir: string)             // every regular file below, names sorted
add_quint      :: proc(c: ^Capture, spec: string)
add_lean       :: proc(c: ^Capture, root, file: string)
add_odin       :: proc(c: ^Capture, operand: string, collections: []formal.Path_Pair) -> Odin_Use
give_up        :: proc(c: ^Capture, reason: string)          // the first reason stays
capture_end    :: proc(c: ^Capture) -> rule.Inputs           // known is false after give_up or an allocation failure
Odin_Use :: struct {vendor, shared: bool, runtime: string}   // runtime: reason with its file, "" for none

// reuse/store.odin
STORE_LIMIT :: 4096
Store :: struct {dir: string} // borrowed
Pending :: struct {...}       // a private temporary file
Store_Error :: enum {None, Io, Out_Of_Memory}
store_lookup   :: proc(s: Store, key: rule.Digest, allocator: mem.Allocator) -> rule.Record // intact is false when missing
store_begin    :: proc(s: Store, r: rule.Record, label: string, allocator: mem.Allocator) -> (Pending, Store_Error)
store_publish  :: proc(p: ^Pending) -> Store_Error
store_discard  :: proc(p: ^Pending)
store_drop     :: proc(s: Store, key: rule.Digest) -> Store_Error
store_prune    :: proc(s: Store, keep: []rule.Digest, limit: int, allocator: mem.Allocator) -> Store_Error
```

`reuse/capture_posix.odin` takes the witness from `fstat` of the opened descriptor (`st_ctim`). `reuse/capture_other.odin` for
Windows gives up: project mode needs POSIX.

### 6.1 The store

`OUTPUT/verify-store/v1/` where OUTPUT is the directory that Raven names for the checkout. One file per key, named with its 64 hex
digits. Content, each line ended by a newline, nothing after it:

```text
raven-verify-record 1
result passed
key 64 HEX DIGITS
part proof proofs/P.lean
at 1798640000
sum 64 HEX DIGITS OF THE SHA-256 OF ALL BYTES BEFORE THIS LINE
```

- **Lookup:** open with `NOFOLLOW` and `NONBLOCK`, `fstat` a regular file of at most 4096 bytes, read, check the sum first, then
  each line. `intact` is only true for exactly this form; `key` is the one in the text, and `may_reuse` compares it.
  A newline or control character in a label is written as `?`.
- **Write:** `.new.PID.RANDOM` in the same directory with `CREAT|EXCL|NOFOLLOW`, mode 0600; short writes and `EINTR` handled;
  the result of `close` checked; then `rename`. Two runs that publish one key write the same meaning, so the last one wins.
  A crash before the rename leaves a file that no lookup reads. No `fsync`: a torn record fails its sum.
- **Prune:** once at the end of a run that stored something. Above the limit, remove records outside `keep` (all keys of this
  run) by `at`, oldest first, down to three quarters. Unreadable records go first. Remove `.new.*` files older than an hour.
  A wrong clock costs a repeated run, never a wrong verdict. If `keep` alone exceeds the limit, remove down to the limit.
- A directory or link in the place of a record is left alone and counts as missing.

### 6.2 Ownership and failure

- `cli` uses the command arena for everything, like the rest of `raven verify`. `reuse` and `formal` take an allocator, check each
  allocation, and never free in a `defer` what they return.
- An allocation failure or read error inside a capture: `known` is false. It cannot produce a shorter key.
- `Pending` owns its descriptor and path until `store_publish` or `store_discard`; both clear it and may be called again.
- No threads. The parent hashes between two `waitpid` calls; other children go on meanwhile.
- `store_begin` or `store_publish` fails: discard, remember, and print one `note: cannot store passes in PATH` at the end.

## 7. Lean and Quint

**Lean** proves the shipped decision. `raven ir extract-lean --module ReuseRule reuse/rule` gives
`proofs/extracted/ReuseRule.lean`; `proofs/ReuseRuleProofs.lean` holds the statements. The prototype was extracted and proved for
this design (11 stated theorems, only the three standard axioms):

- `reuse_iff`: reuse happens exactly when not fresh, inputs known, record intact, format right, result passed, keys equal;
- `store_iff`: storing happens exactly for a pass with both captures known, equal keys and equal witnesses;
- `fresh_never_reuses`, `only_exit_zero_passes`, `failure_never_used` (every exit code except 0);
- `stored_pass_reused_iff`: what a run stored is reused exactly by a run with that key;
- `skipped_only_when_reusable`: a part is only left out when it is reusable and its product is not wanted.

Not proved: that the key contains every input (section 4, tested), that SHA-256 has no collision, and the file system.

**Quint** models two runs, one part and one store: `specs/verify_reuse.qnt`. Two versions of the input, of which the tools accept
one; edits, damage and eviction at any moment; `--fresh`. `safe`: no record and no reuse for inputs the tools refuse.
An independent breadth-first search over the same rules finds 3,215 states and no violation. It finds violations when the
witness is left out, when the second look is left out, and when failures are stored. `neverReused`, `neverBoth` (both runs hold a
temporary file for one key) and `neverUnstored` must be violated.
Raven's automatic Veil check of the prototype explored 3,215 states. Native replay exposed that the prototype did not
remove the captured key when a running process failed after an edit. The shipped model includes that removal (I6), and
Veil checked all 3,135 reachable states. The minimized trace is `tests/regression/verify-reuse-failure-drops.itf.json`.

The replay drives the public API on a real directory below `RAVEN_RUN_DIR` or the output directory: a version is the content of a
real file, `begin` is a capture and `store_lookup`, `finish` reads the file, `write` is the second capture, `may_store` and
`store_begin`, `publish` is `store_publish`, `damage` overwrites a byte, `evict` removes the file. After each step it compares each
record as `store_lookup` sees it and the phase of each run. The names of the two temporary files must differ.
Where the model ends a run as failed, the replay also asks `may_store` with that outcome and requires false. `edit` writes a new file and
renames it over the old one, so that the witness changes whatever the resolution of the clock.

`schedule_preset` gets an exhaustive unit test beside `f6_schedule_exhaustive`. The model of the schedule stays as it is.

## 8. Files

Add: `reuse/rule/rule.odin`, `reuse/capture.odin`, `reuse/capture_posix.odin`, `reuse/capture_other.odin`, `reuse/store.odin`,
`reuse/store_posix.odin`, `reuse/store_other.odin`, `reuse/reuse_test.odin`, `formal/closure.odin`, `formal/closure_test.odin`,
`cli/verify_reuse.odin`, `proofs/extracted/ReuseRule.lean`, `proofs/ReuseRuleProofs.lean`, `specs/verify_reuse.qnt`,
`tests/verify_reuse/replay/main.odin`, `tests/verify_reuse/closure/main.odin`, `tests/verify_reuse.py`.

Change: `cli/verify.odin`, `cli/verify_run_posix.odin`, `cli/verify_run_windows.odin`, `cli/verify_config.odin`, `cli/main.odin`
(usage), `formal/discover.odin`, `formal/replay.odin`, `formal/schedule.odin`, `formal/formal_test.odin`, `mise.toml`,
`.github/workflows` (the verification workflow), `README.md`, `ODIN-PACKAGES.md`, and the copies of the source tree in tests, which
break without `reuse`: `tests/project_verify.py` (`PACKAGES`), `tests/init_run.py` (`cli_mutant`), `tests/cli/main.odin`
(`test_bootstrap`), `tests/adversarial/cli/run.py`, `tests/native_helpers/mutants.py`.

## 9. Acceptance tests

`tests/verify_reuse.py`, laid out like `tests/project_verify.py`: at most three workers, a private project each, spaces in paths,
`RAVEN_*` of the caller removed. Expectations are the literal sets below, never output of Raven.

The small project has nine parts. `r` is a replay with `"models": ["specs/m.qnt"], "inputs": []` and one checked-in trace.

```text
proofs/L.lean          definitions
proofs/P.lean          proof, imports L
proofs/Q.lean          proof
specs/base.qnt         model
specs/m.qnt            model, imports ./base
specs/other.qnt        model
r/main.odin            build; imports ../vendor/v; #load("table.txt")
r/main.odin            replay of specs/m.qnt
r/saved.itf.json       replay of 1 trace
vendor/v/v.odin        foreign import "libv.a"
```

Fakes stand for odin, quint, lean, cc and xcrun and record their calls. The fake `odin root` prints a small private tree with
`core` and `base`; `QUINT_HOME` holds a fake evaluator. U1 starts with a first run (9 ran, 0 reused) followed by a second (0 ran,
9 reused, no build, proof or simulation in the call log, no `verify.*` directory). Each line of U2 starts from a stored state,
makes one change, and compares the labels that ran; the run after it must reuse all nine.

| U2: change | Runs |
| --- | --- |
| `touch` of every file, raven.json written with other blanks | nothing |
| `specs/base.qnt` | models base and m, replay of m, build (wanted) |
| `specs/m.qnt` | model m, replay of m, build (wanted) |
| `specs/other.qnt`, or its `samples`, `steps` or `seed` in raven.json | model other |
| `proofs/L.lean` | definitions L, proof P |
| `proofs/Q.lean`, same size and restored modification time | proof Q |
| `r/saved.itf.json` | replay of traces, build (wanted) |
| `r/table.txt`; `vendor/v/v.odin`; `vendor/v/libv.a`; a new file `vendor/v/w.odin`; `flags` of `r`; `RAVEN_ODIN_FLAGS` | build, both replays, model m (wanted) |
| version text or one byte of the fake odin; one byte in its `core` | build, both replays, model m (wanted) |
| one byte of the fake quint, or of the evaluator | three models, replay of m, build (wanted) |
| version text of the fake lean | definitions L, proofs P and Q |

| Case | Steps | Expected |
| --- | --- | --- |
| U3 failures | A proof fails, exits 3, or is killed by a signal; then again | It runs every time; no record names it; the others are reused |
| U4 contradiction | Stored pass, then `--fresh` with a fake that fails, then a plain run | The part runs in the third run |
| U5 not certain | `#load(NAME)`; `-extra-linker-flags:`; the Odin attribute `extra_linker_flags`; `IO` in a proof; an import of `core:sys/posix` without `inputs`; `LEAN_PATH` set; engine tlc | The part runs each time and the note names the reason; a comment or string with the same words changes nothing |
| U6 declared inputs | `"inputs": ["r/fixtures"]`, a file there changes | Both replays, build and model m run |
| U7 damage | Record empty, cut, one byte changed, 5000 bytes, a directory, a link to a good record, a good record under another name | That part runs, exit 0; the directory is still there |
| U8 fresh | `--fresh`; `RAVEN_VERIFY_FRESH` = `1`, `yes`, `0`, empty | 9 ran for the first three, 0 for the last two; the next plain run reuses 9 |
| U9 changed during the run | The fake holds; a file is changed, and in a second variant changed back; then the fake goes on | The run passes; the next run runs that part |
| U10 two at once | Two runs, held until both have started the same proof | Both exit 0; then 9 reused; 9 valid records, no `.new.*` |
| U11 list | `--list` before and after a run, `--fresh --list` | The exact sets; the output directory is unchanged, or still absent |
| U12 bounds | 4200 valid old records, one run | At most 4096, all nine keys present |
| U13 no store | `verify-store` is a file | Exit 0, one note, 0 reused |
| U14 selection | `raven verify proofs`, then `raven verify` | The second run reuses the three Lean parts |
| U15 flags of Odin | A second project with fakes: package `e`, `specs/e.qnt` and `proofs/E.lean` extracted from it (6 parts). Second run; then `RAVEN_ODIN_FLAGS=-define:A=1`; again; then `-define:A=2`; then `-extra-linker-flags:-lx` twice | 6 reused; both extractions and both vectors run, definitions and model reused; 6 reused; the same four; the same four both times, each with a note |
| U16 collections | `r` built with `-collection:lib=vendor/c`; it loads `lib:data.txt` and `lib:tables`, and has `foreign import "lib:libc.a"`. Change each in turn; then use an unknown collection | Build, both replays, model m; the run after each reuses nine; the unknown one runs each time with a note |
| R1 real tools | One proof with an import, one model, one replay, `raven init`; two runs, then an edit of the imported proof file | Setup always runs, the rest is reused; after the edit two Lean parts run |
| R2 compiler as witness | `tests/verify_reuse/closure` prints the files of `add_odin` for `tests/verify_schedule/replay` and for a scratch package with imports and collection operands for `#load`, `#load_hash`, `#exists`, and `#load_directory` | Contains every project file that `odin build -export-dependencies:json` lists and all four collection files |

U9 waits for files, not for times. Unit tests: every rejected record form; `odin_references` on each form of 4.3 including nested
comments and raw strings; a capture and a store with an allocator that fails at each allocation in turn, which must never
return `known`; the encoding (`"ab","c"` and `"a","bc"` differ).

### 9.1 Mutation controls

Run only after the unchanged copy passes the same case (`M0`).

| | Edit | Must fail |
| --- | --- | --- |
| M1 | `may_reuse` without `record.outcome == .Passed` | `ReuseRuleProofs.reuse_iff` on the re-extracted file |
| M2 | `may_store` without the witness | `ReuseRuleProofs.store_iff`; the replay; U9 with the change undone |
| M3 | `may_store` without `outcome == .Passed` | `ReuseRuleProofs.store_iff`; the replay; U3 |
| M4 | `store_lookup` does not compare the sum | the damaged record of the replay; U7 |
| M5 | `add_odin` does not follow imports | U2 `vendor/v/v.odin`; R2 |
| M6 | `store_begin` uses the final name as its temporary name | the replay |
| M7 | the model with the condition `changed(r) == 0` removed | `raven quint verify` reports a violation of `safe` |
| M8 | the key of Extraction and Vectors without the words of `RAVEN_ODIN_FLAGS` | U15 |

A Lean mutant counts only when the named theorem fails, as `tests/self/run.py` judges it (`proof_failure`).

## 10. The mise tasks

```toml
[tasks."test:verify-reuse"]
depends = ["build:cli"]
description = "Reuse of passed parts: decision proof, two concurrent runs, native replay, input changes and mutants"
run = [
  "odin test reuse -vet -o:none -out:.raven/reuse-unit -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
  "odin test formal -vet -o:none -out:.raven/reuse-formal-unit -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
  "bin/raven-ir check-lean --module ReuseRule reuse/rule proofs/extracted/ReuseRule.lean",
  "bin/raven-lean prove proofs/ReuseRuleProofs.lean",
  "python -B tests/java_free.py bin/raven quint verify specs/verify_reuse.qnt --invariant safe",
  "python -B tests/java_free.py python -B tests/verify_reuse.py replay",
  "python -B tests/java_free.py python -B tests/verify_reuse.py",
]
```

- Append `"test:verify-reuse"` to `depends` of `[tasks.test]`.
- `[tasks."build:raven"]` `sources`: add `"reuse/*.odin"` and `"reuse/rule/*.odin"`; otherwise mise keeps an old binary.
- `[tasks."verify:packages"]`: add
  `python "$deps" reuse/rule --forbid cli --forbid formal` and
  `python "$deps" reuse --require formal --require reuse/rule --forbid cli --forbid ir --forbid quint-odin --forbid support`.
- `[tasks."test:release"]` `env`: add `RAVEN_VERIFY_FRESH = "1"`. In the workflow add the same variable to the step `mise run test`.
- Existing tests that verify one project repeatedly with other fakes must not reuse: set `RAVEN_VERIFY_FRESH=1` in `Lab.__init__`
  of `tests/project_verify.py`, in the environment of its case P16, and in `project_env` of `tests/veil_real.py`.
  `tests/verify_reuse.py` removes the variable.
- Raven now asks each tool for its version before the parts start. A fake that counts or holds calls must answer the version query
  first, otherwise the query is taken for a part (P6 of `tests/project_verify.py`).

## 11. README.md

In "Verify a project", after the paragraph on parts: what is reused, that only passes are, `--fresh`, `RAVEN_VERIFY_FRESH=1`, the new
summary line, `--list`, where the store lies and that deleting it is safe, the key `inputs` of a replay, what is always run
(setup, Java engines, parts whose inputs are not certain) and what is trusted (4.4). State that release checks and hosted CI use
`--fresh`. Add `"inputs": ["odin/ui/fixtures"]` to the raven.json example.

In the instruction for agents, replace rule 5 `Same inputs, options and Raven commit already passed: reuse the result.` by:

```text
   - Run `raven verify` without fear of its cost: it reuses each pass whose inputs did not
     change and says how many parts ran and how many were reused. Never edit or copy its store.
   - A line "cannot be reused" names the reason. If a replay reads files, list them under
     replays.PATH.inputs in raven.json; write [] only after reading its code.
   - Release check and hosted CI: `raven verify --fresh` or RAVEN_VERIFY_FRESH=1.
```

and add to its step 2: `If .raven or the output directory is cached between CI jobs, set RAVEN_VERIFY_FRESH=1 there.`

## 12. Implementation instructions

1. Read `AGENTS.md`, the skills odin-coding, raven-lean and raven-quint, and the safety guide. Type check after every edit.
2. Copy `prototype/rule.odin` from the shared notes to `reuse/rule/rule.odin`, `prototype/verify_reuse.qnt` to `specs/` and
   `prototype/ReuseRuleProofs.lean` to `proofs/`. Format the Quint actions; do not change their meaning. Extract with
   `bin/raven-ir extract-lean --module ReuseRule reuse/rule -o proofs/extracted/ReuseRule.lean`. Prove. Never edit the extraction.
3. Write `formal/closure.odin` on top of `tokens` with its tests. A `#` directive is the token `#` followed by the word.
   Raw strings with backquotes are strings. When in doubt set `problem`.
4. Add `schedule_preset` and its exhaustive test: for the graphs of `f6_schedule_exhaustive` and each set of preset parts, preset parts
   never start, the others behave as with needs that passed.
5. Add `inputs` to `replays` in `read_verify_config` (`path_of` with `.Any`; an empty array is valid; unknown keys stay errors),
   carry it through `Replay_Config` and `Replay_Info` to both Replay parts.
6. Write `reuse/capture*.odin`. One `Cache` maps a path to state, hash, witness and, for directories, names. Read through one
   descriptor: open, `fstat`, read to the end, `fstat` again; a different witness gives up. Refuse special files without blocking.
7. Write `reuse/store*.odin` as in 6.1 with the unit tests.
8. Write `cli/verify_reuse.odin`: identities (4.4), environment (4.5), `part_inputs` (4.1 to 4.3) as one exhaustive `switch` over
   `Part_Kind` without a default, the plan of section 5, `after_part` for storing or dropping, and the output of section 2.
   Unset `VERIFY_REMOVED_ENV` before the first capture; move that loop from `run_plan` into the new code so both see one environment.
   Call `use_mise_lean` before the identity of Lean, also for `--list`.
9. `--list` finds the store with `find_output`, which creates nothing. A run uses `use_output`.
10. `run_plan` gets the parts that do not run and a callback after each part. Preset them, give reused parts the state `Passed` with
    `reused = true`, and skip them in `clean_run`: they have no directory. Keep `report` for parts that ran.
11. `run_project` prints `reused  LABEL` in plan order before the first part starts, then the lines of section 2. If nothing runs, do not make
    a run directory.
12. Parse `--fresh` in `cmd_verify`; update `VERIFY_USAGE` and `ROOT_USAGE`. Keep the file below 1,000 lines.
13. Update the source copies and environments named in 8 and 10. Search `tests` for `"formal"` once more; each list that copies it needs `reuse`.
14. Write the replay, the closure program and `tests/verify_reuse.py` with the cases and mutants of section 9. Build each mutant tree once
    and run its cases with that binary.
15. Tasks, workflow, `README.md`, `ODIN-PACKAGES.md` (the boundary of section 6 and the two commands). If a skill changes, keep
    `.claude/skills` and `.codex/skills` identical.
16. Run `test:verify-reuse`, `test:project-verify`, `verify:packages` and `test:cli`. Report the times of a first and a second
    `raven verify` of the real project of R1, and every check that did not run.

## 13. Left open

- Checks with TLC and Apalache always run (4.2).
- The runner and the traces are not stored, so a change of one checked-in trace builds the runner again.
- Two checkouts do not share records: the key contains the root path.
- The starter steps, `raven lean prove`, `raven quint verify` and the other single commands do not use the store.
- The limits of 4.4: Lean, Veil and system libraries are identified by version and not by every file.
- No bound for the threads of a checker (1.2). Several projects at once still compete for the cores when their inputs changed.

**Gekko gaps:** none. This slice has no window, GPU or text code. No code shared by Emaki and Bukko was looked at.

## 14. Implementation evidence

| Check | Observed result |
| --- | --- |
| Small project | The unchanged run reused 9 of 9 parts. Cases U1–U16 exercised scoped invalidation, failed runs, corrupt records, fresh mode and concurrent writers. U16 reproduced false reuse after a collection file changed on the pre-fix binary. |
| Real project, two jobs | 38.60 s on the first run and 2.38 s on the second in the final suite. The second reused five parts and ran Setup. Editing the imported Lean file reran both Lean parts and Setup. |
| Compiler comparison | The capture included every project file in the dependency reports for the scheduler replay and the scratch package. It also included all four collection files in the scratch package. |
| Lean | 17 theorems passed the axiom audit. The named contract theorems rejected the decision mutants. |
| Quint and native replay | Veil checked all 3,135 reachable states. Native replay passed 160 simulated traces and the minimized failure-eviction trace. |
| Mutation controls | M1–M8 were rejected by their corresponding proof, model and native checks. |
| Project verification | The full suite passed. P6 measured peak overlap of 1, 3 and 5 with the corresponding job limits, and measured 9 with the one-job limit removed. P10 checked the inventory and the exact fresh decisions. |

The real-project timings are for R1. Gekko's original timing remains the baseline in section 1.

The replay allowlist reports `quint-odin/driver_test.odin uses core:testing` for the repository's
bounded layout, counter declarative, gate controller, KV lease, tab focus, and scheduler replays.
