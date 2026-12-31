# Less work in `raven verify` with the same checks

Design for base commit `eba1869`. There is no Rust reference: the reference is the behaviour at the base commit.
Line numbers refer to the base. Five changes:

1. A product is stored only for a replay that must run, compressed, and read once.
2. `raven verify` uses as many jobs as the machine's slot pool has slots.
3. A refutation takes the definition from the simulator's own output instead of a second `quint` run.
4. A quoted Lean name no longer blocks reuse. Its words go through the same list as other words.
5. `raven builds odin` follows the environment rules of `raven verify`.

Words: **part**, **key**, **pass** and **product** as in [raven-env](raven-env.md). A replay is **live** when it has no
key (`choices[i].before.known` is false), so it runs every time. A replay with a key can be reused.

No sample, step, seed, trace, witness or test is cut. Section 8 lists each process that no longer runs and what
still finds the same defect.

**Not touched**, because another slice changes them now: `cli/lean.odin`, `cli/audit.odin`, `cli/verify_steps.odin`,
`formal/schedule.odin`.

## 1. Verified gap

"Run" was measured for this design on Darwin arm64, 10 cores, 32 GB. "Read" is from the source.

| Gap | Where | Evidence |
| --- | --- | --- |
| Each model and build with any replay stores a product, although a replay with a key is normally reused with it | `part_product_name` `cli/verify_products.odin:15` | read |
| Traces are stored raw | `write_trace_bundle` `:59`, `reuse/bundle.odin:32` | read; sizes in 1.1 |
| A restored bundle is read three times: `product_held` hashes it, `product_restore` hashes it again, `restore_traces` reads it | `:39`, `:138`, `:109` | read |
| A product above 64 MiB is silently not stored, so its model runs every time and nobody is told | `write_trace_bundle`, `product_publish` `:88` | read |
| `--jobs` defaults to at most 4, the pool of this machine has 6 slots | `default_jobs` `cli/verify.odin:340`, `slot_count` `reuse/slots.odin` | run: `slot_count(10, 32 GiB) = 6` |
| After each witness `quint compile` runs only to learn that the name is a definition | `cmd_refute` `cli/check.odin:306-315` | run: 1.2 |
| Any `«` blocks reuse | `lean_use` `formal/lean_use.odin:37` | run: the names in the projects are `«begin»`, `«end»`, `«from»`, `«to»` |
| Every `ODIN_*` name, `LANG`, `LC_ALL`, `LC_CTYPE` and `TZ` are in the key of a shared program | `odin_build_env_key` `cli/builds_odin_inputs.odin:29` | read; `tests/build_reuse.py` `b2` pins it with `ODIN_X` |

### 1.1 Products

Traces made with the settings `raven verify` uses, packed with `core:compress/deflate`. The programs were built with
`-o:none`, as projects build Raven. Load 7 to 9.

| Model | Files | Raw | Level 1 | Pack / unpack | Level 6 | Pack |
| --- | --- | --- | --- | --- | --- | --- |
| Emaki `pdf_source/pdf.qnt` | 100 | 11.2 MB | 0.30 MB | 71 / 21 ms | 0.18 MB | 344 ms |
| Emaki `protocol/protocol.qnt` | 110 | 32.5 MB | 0.82 MB | 215 / 63 ms | 0.51 MB | 954 ms |

Level 1 is chosen: 37 to 40 times smaller, and the main loop, which starts the other parts, waits a fifth of a second at
most here. The operator measured 31.9 MB raw for a protocol trace set.
The measurements above supersede the earlier 1.2 to 8.4 MB estimate in raven-env §5.1.

### 1.2 Refutation

Six of Bukko's 30 models with a `refute` list, first witness of each, load 7:

| | Wall s | CPU s |
| --- | --- | --- |
| `quint run` | 0.53 to 1.46 | 1.0 to 2.4 |
| `quint compile` afterwards | 0.58 to 1.93, mean 1.15 | 1.0 to 2.9, mean 1.9 |

For 218 refutations this is about 420 CPU seconds, or 250 s summed over the parts. This is an extrapolation from six models.

**What the simulator's JSON holds** (Quint 0.35.0, run). It has `modules` with all declarations and `table`, but no `main`
and no `q::inv`. Today's `refute_definition` would therefore refuse each such file: it cannot simply be given the other text.
The JSON is enough when the caller names the main module and that module itself defines the name. That holds for all
222 refutations in Bukko and Gekko, and `raven verify` always passes `--main` (`cli/verify_steps.odin:149`). An imported name, a
qualified name or a missing `--main` is not decided from it and compiles as today.

### 1.3 Corrections of the brief and the advisers

- *"compiled JSON kept in the model's run directory with the digest of the source"*: not built. Each refutation is its own
  process with a private directory that it deletes. A shared file would need a new argument in `cli/verify_steps.odin`, which is closed to this slice.
  By the operator's addition no compile is needed where the simulator's table decides, and that is every case found.
- *"The simulator's JSON already contains the definition table"* (Gemini): true only with the two conditions of 1.2.
- *"stored only when the replay is not reusable in this plan"*: in a first full run no replay is reusable yet. Taken literally, that run would
  store everything. The rule in 4.1 uses "has no key" instead.
- Quint starts took 0.4 to 0.6 s here, not 3.3 to 3.9 s (Fable, load 12, larger model). The savings above use the lower values.

## 2. User journey

```text
$ raven verify                     # 6 parts at a time on this machine; --jobs N still wins
ok      model specs/live.qnt (3.1 s)
note: the traces of model specs/huge.qnt are above the limit of 128 MiB; it runs again when a replay needs it
$ raven verify                     # unchanged: live replays run on restored traces, no model runs
```

`raven quint refute` prints the same lines and exit codes as before. `raven builds odin` no longer compiles again because a
shell has another `LANG` or sets `ODIN_CHECK_JOBS`.

**One intended cost.** Products of replays with a key are no longer there after a full run. When only the Odin side of such a
replay changes, its model runs once more. That run stores the traces, so the next change restores them (4.1).

## 3. Invariants

- **C1** A pass is reused exactly when it was before, except for changes 4 and 5. Storing is never a verdict.
- **C2** Restored bytes are used only if their size and SHA-256 are those in the record. The bytes that were hashed are the bytes that are
  written: one read, one buffer.
- **C3** Unpacking never produces more than `VERIFY_TRACES_MAX` bytes, whatever the file says.
- **C4** A missing, damaged or evicted product makes its part run. It never fails the run and is never replaced by fewer traces.
- **C5** After a full run, only parts that a live replay needs have a product.
- **C6** `--jobs N` is obeyed exactly. The pool still limits all runs on the machine together.
- **C7** A witness is accepted only for a named definition that is no action and has no parameters. Doubt leads to `quint compile`, never to acceptance.
- **C8** A forbidden word inside `«…»` counts as it does outside. An unclosed quote or a quoted import blocks reuse.
- **C9** The compiler of `raven builds odin` never sees a variable that can change its output and is not in the key. The tested program keeps the
  caller's environment.

## 4. Products

### 4.1 Which (`cli/verify_products.odin`)

```odin
// "" when no replay of the plan is expected to need the product.
part_product_name :: proc(state: ^Verify_Reuse, index: int) -> string
```

For a `.Build` or `.Model` part return `runner` or `traces` if there is a `.Replay` part `i` that needs it and

```odin
!state.choices[i].before.known ||                                    // live
(state.choices[index].reusable && !state.choices[i].reusable)       // it ran again only because a product was missing
```

All choices are complete before any part runs (`make_verify_reuse`, first loop). The second line covers the cost in section 2:
whoever changes a replay twice gets the traces back the second time. With `--fresh` nothing is `reusable`, so only the first line applies.

**Tried in a scratch copy of the repository** with the fake tools: `u20` (live replays) passes unchanged. In each other case of
`tests/verify_reuse.py` only the first change after a full run differs, and later ones are as before. Section 9.1 has the list.

### 4.2 Format and limits

```odin
VERIFY_PRODUCT_LIMIT :: 512 * 1024 * 1024 // all products of a checkout, as stored
VERIFY_PRODUCT_MAX   :: 64 * 1024 * 1024  // one product, as stored
VERIFY_TRACES_MAX    :: 128 * 1024 * 1024 // one bundle, unpacked
```

The file `traces` is a zlib stream over the unchanged `raven-bundle 1` text. New in `reuse/bundle.odin`:

```odin
Pack_Result :: enum {Failed, Too_Large, Done}
// lifetime: the caller deletes the result; it is nil unless Done.
bundle_pack   :: proc(bundle: []byte, limit: int, allocator: mem.Allocator) -> ([dynamic]byte, Pack_Result)
// lifetime: the caller deletes the result; it is nil unless ok.
bundle_unpack :: proc(packed: []byte, limit: int, allocator: mem.Allocator) -> ([dynamic]byte, bool)
```

Use `deflate.compress_zlib_to_dynamic(&out, bundle, .Level_1, {max_output_size = limit}, allocator)` and
`deflate.decompress_zlib_from_bytes(&out, packed, -1, {max_output_size = limit}, allocator)` from `core:compress/deflate`. Set
`out.allocator` first. Three rules:

- **`limit <= 0` is refused before the call.** To the library, `max_output_size = 0` means 4 GiB.
- `General_Error.Output_Too_Short` is `Too_Large` when packing, and a refusal when unpacking (run: `limit = size - 1` gives this error).
- On an error the library empties the array but keeps its memory: delete it.

No C library and no new dependency: `core:compress/deflate` is part of the pinned Odin. It does bring new sources into Raven's identity.
`raven_source_files` in `cli/reuse_identity.odin` lists each `core:` package of the CLI, and `audit` in `tests/reuse_identity.py`
(task `test:reuse-inputs`) fails when one is missing. Add to `dirs`:

```odin
{"odin/core/compress/", #load_directory("core:compress")},
{"odin/core/compress/deflate/", #load_directory("core:compress/deflate")},
{"odin/core/hash/", #load_directory("core:hash")},
```

Tried in a scratch copy with the import and a small caller: without the entries `audit` refuses ("Raven identity is missing …"), with them and the settings
below it covers all 805 exported files, and another `COMPRESS_MEMORY_MAX` changes the identity. The three are all that is needed (run:
`-export-dependencies:json` of a program that calls both procedures and `core:hash`, for `darwin_arm64`, `linux_amd64`, `linux_arm64` and `windows_amd64`,
compared with the list). These packages also have `-define` settings. Add those that can change the packed bytes or the limits to `options` there:
`compress.COMPRESS_OUTPUT_ALLOCATE_MAX`, `compress.COMPRESS_MEMORY_MAX` and `deflate.SMALL_INPUT_OPTIMIZATION`. The `COMPRESS_INITIAL_RESERVATION*` settings
only choose how much memory is reserved first and stay out.

`bundle_encode` and `bundle_decode` stay.
Old raw products need no migration: the source of Raven is in each key, so nothing looks for them, and the size limit evicts them.

`write_trace_bundle` returns `Pack_Result`. It is `Too_Large` when the raw files exceed `VERIFY_TRACES_MAX` or the packed bytes
`VERIFY_PRODUCT_MAX`. `product_file_size` must tell "too large" from "cannot read". On `Too_Large`, `product_publish` prints on stdout,
with the limit that was exceeded, and returns false, so the plain pass is stored as today:

```text
note: the traces of LABEL are above the limit of 128 MiB; it runs again when a replay needs it
note: the program of LABEL is above the limit of 64 MiB; it runs again when a replay needs it
```

### 4.3 One read (`reuse/program.odin`)

```odin
// Record, type, mode and size, without reading the product. Damage is found by program_read.
program_present :: proc(s: Program_Store, fresh: bool, now: rule.Inputs, name: string, allocator: mem.Allocator, max_size := max(u64)) -> bool
// lifetime: bytes belong to allocator and are exactly those whose digest was checked.
program_read :: proc(s: Program_Store, fresh: bool, now: rule.Inputs, name: string, allocator: mem.Allocator, max_size := max(u64)) -> (bytes: []byte, ok: bool)
```

- Move the part of `program_open` before the digest (record, name, directory checks, shared lock, `program_executable`) into a private
  `program_locate`, used by all three. It also requires `rule.may_reuse(fresh, now, record)`. `record.intact` alone is not enough: `store_lookup_program`
  finds the record by its file name and does not compare the key inside (format and outcome are fixed by `parse_record`), and `program_present` never reaches
  `may_reuse_program`. `program_open` keeps its signature, behaviour and full hash: `raven builds odin` executes the file itself.
- `program_present` compares the size from `fstat` with the record (`program_size(lock) -> u64`).
- `program_read` first refuses `named.size > u64(max(int))` and a size other than `program_size(lock)`, so a wrong record never decides how much is
  allocated. `max_size` alone does not do this: its default is `max(u64)`. Then it allocates `int(named.size)` bytes, fills them with
  `program_bytes(lock: File_Lock, name: string, bytes: []byte) -> rule.Product` and decides with
  `rule.may_reuse_program(fresh, now, record, named, program_bytes(lock, name, bytes))`. Then it touches the file and unlocks it. On a refusal
  it deletes the buffer.
- `program_bytes` stands beside `program_product` in `reuse/program_posix.odin`: `pread` loop with EINTR, short reads, `fstat` before and after with
  `stat_witness`, and the digest over name, a zero byte and the bytes. It returns `{}` if the file size is not `len(bytes)`.
  Add stubs for both new procedures to `reuse/program_windows.odin`.

`product_held` calls `program_present`. `product_restore` calls `program_read` once. For `runner` it writes the bytes to
`dirs[index]/runner` and sets mode 0700. For `traces` it calls `restore_traces(state, index, dirs, bytes)`, which unpacks with
`VERIFY_TRACES_MAX`, decodes and continues as today, including the count check.

Damage that keeps the size is now found at the restore, no longer in the plan. The existing path in `restore_products` handles it: remove the
directory, run the part and its tools, and print the `cannot be read` note. `--list` reads no product and shows such a part as `would reuse`. Say so in
the README.

## 5. Jobs

In `cli/verify.odin` replace `default_jobs`:

```odin
// The slots of this machine: RAVEN_VERIFY_SLOTS, or what its cores and memory allow.
verify_pool_size :: proc(configured: int) -> int
// requested is 0 without --jobs.
verify_jobs :: proc(requested, pool: int) -> int {return requested if requested > 0 else clamp(pool, 1, 64)}
```

`verify_pool_size` takes over the count from `verify_slots` (`cli/verify_slots_posix.odin:26-30`), and `verify_slots` calls it: one rule in one place. The caller becomes
`verify_jobs(jobs, verify_pool_size(slot_count))`. Usage text: `(1 to 64, default: the verification slots of this machine)`.

Each job still needs a slot, so several runs together start no more parts than before. If the slot directory cannot be used, one run
starts up to the pool size instead of up to 4. That is the number the memory rule allows.

## 6. Refutation

New file `formal/simulated.odin` (`formal/defined.odin` has 967 lines):

```odin
// True only when the output of the simulator itself shows that name is a definition of the module main.
// False means "not decided here": the caller then compiles.
simulated_definition :: proc(simulated, main, name: string) -> bool
```

1. False if `main` or `name` is empty or `name` contains `::`.
2. `quint_json_parse` and `result_has_no_errors` must succeed, as in `refute_definition`.
3. Exactly one module is called `main`, and exactly one of its declarations is called `name`.
4. That declaration passes `is_value_definition(decl)`: `kind` is `def`, `expr` exists and is no `lambda`, the qualifier is not `action`, and
   `is_qualifier` accepts it.

Rule 3 is enough because Quint resolves the invariant in the main module and rejects a local definition that an import also
provides (run: `QNT101`, for `typecheck` and for `run`). Split
`is_selected_definition` in `formal/defined.odin` so that it and `refute_definition` use the same declaration rule. There must not be two rules.

In `cmd_refute`, inside `if verdict.status == .Violated`:
`if !formal.simulated_definition(text, request.main, request.invariants[0]) { …the present compile block, unchanged… }`.

Observed with the base binary, and to stay the same:

| Invariant | Today | From the simulator's JSON | Result |
| --- | --- | --- | --- |
| `val` of main | violated | accepted | violated, no compile |
| `action`, `var`, `temporal` | `expected a named definition`, exit 3 | not decided | compile, the same message |
| `val` from `import lib.*` | violated | not decided | compile, violated |

## 7. Quoted names and environment

### 7.1 Lean (`formal/scan.odin`, `formal/lean_use.odin`, `formal/closure.odin`)

Lean takes everything between `«` and the next `»` into the name: `"`, `--`, `/-` and even a line end (run with Lean 4.36.0). Today's scanner
would open a string or a comment there and could hide code behind it. So removing the check alone would be unsound. Three edits:

1. `tokens`, case `word_byte`, only for `.Lean`: when the loop stands on `«` (bytes C2 AB), continue behind the next `»` (C2 BB), or at the end of
   the text. The name stays one token. This also applies inside the braces of an interpolated string.
2. `lean_use`: `outside = "quoted identifier"` only if a quote in the token is not closed, or a `»` has no `«`. Otherwise the existing word loop splits the
   token and checks each word.
3. `lean_source_imports`: an import whose name contains `«` returns "not certain". `import «sub».L` is valid Lean and names `sub/L.lean`. The capture would
   look for another path. (At the base this was hidden behind the general refusal.)

`IO` in quotes is treated as `IO` without quotes. It blocks a vectors file always, and a proof when something in its closure runs code
(`add_lean`, `reuse/capture.odin:343`). That a name such as `«macro»` also counts is the safe direction.

### 7.2 `raven builds odin` (`cli/builds_odin_inputs.odin`)

```odin
odin_build_env_key :: proc(name: string) -> bool {
	return !strings.has_prefix(name, "RAVEN_") && env_use({.Tools, {.Compile}}, name) == .Key
}
```

`odin_build_environment` keeps its closed list: key names plus `PATH`, `HOME`, `USER`, `LOGNAME`, `TMPDIR`, `TERM`, `NO_COLOR`, `COLORTERM`. It adds the fixed
`LANG=C.UTF-8`, `LC_ALL=C.UTF-8` and `TZ=UTC`, the values of `verify_environment`. Move these three pairs to one constant in
`cli/verify_environment.odin` that both use.

| Name | Base | New |
| --- | --- | --- |
| `SDKROOT`, `CPATH`, `CLANG_*`, `LD_*`, `DYLD_*`, `ODIN_ROOT`, `ODIN_CLANG_PATH`, `ODIN_LLD_PATH`, `ODIN_NASM_PATH`, `ODIN_ANDROID_*`, … | key and passed | same |
| `LANG`, `LC_ALL`, `TZ` | key and passed | fixed value, not in the key |
| `LC_CTYPE`, other `ODIN_*` | key and passed | not passed, not in the key |
| `RAVEN_*` | neither | neither. `verify` keys them because its children see them; this compiler does not |

`odin_exec_program` uses the caller's environment and does not change. A test program still sees `LANG` and `ODIN_CHECK_CONTROLS`.

## 8. Ownership, failure, removed runs

**Ownership.** `product_restore` and `verify_after_part` keep their local arenas. In package `reuse`, each procedure frees what it allocated with the given
allocator. `bundle_pack`, `bundle_unpack` and `program_read` build in a local variable and publish once. No result is freed or assigned in a `defer`.
At most, a bundle needs twice `VERIFY_TRACES_MAX` for a moment, in the main process only. There are no threads.

**Failure.** Every failure of 4.2 and 4.3 leads to "store the plain pass" or "run the part". Every doubt in section 6 leads to the compile, and in 7.1 to a rerun.

| No longer runs | What finds the same defect |
| --- | --- |
| `quint compile` after a witness | `simulated_definition` applies the same declaration rule to the simulator's own parse of the same snapshot. A type error already stops `quint run`. A model that Quint simulates but cannot compile used to give no verdict; now the witness counts. Such a model still fails in its `check` part, if it has a `verify` list |
| Two of the three reads of a product | the remaining read checks size and digest of exactly the bytes used |
| Compilations of `raven builds odin` under another locale or `ODIN_*` setting | none is needed: the compiler no longer sees these values |
| Lean parts whose only obstacle was a harmless quoted name | they run when a source, import, tool or listed variable changes, and with `--fresh` and in the release check |

**Lean and Quint.** No new obligation. `may_reuse_program`, `must_run` and `fits` in `reuse/rule` decide as before and are proven in
`proofs/ReuseRuleProofs.lean`. `specs/verify_schedule.qnt` covers any number of jobs. The new rules choose what to store or read text, and their
errors are caught by the digest and by the tests below. `reuse/rule` must not change; `test:reuse-proof` shows that.

## 9. Acceptance tests

"Fails before" means: the test must be seen failing with the base code.

### 9.1 `tests/verify_reuse.py`

**Changed expectations** (measured with the scratch copy). Only the first run after the change differs:

| Case | Base | New |
| --- | --- | --- |
| `u2`: `specs/base.qnt`, `@quint`, `@evaluator` | as listed | the same and `build r` |
| `u2`: `r/table.txt`, `@core`, `@odin-version` | `BUILD_REPLAYS` | `BOTH` |
| `u5`: first `#load(NAME)` run | `BUILD_REPLAYS` | `BOTH` |
| `u6`: first fixture change | `REPLAYS` | `BOTH` |
| `u16`: first changed path | `BUILD_REPLAYS` | `BOTH` |
| `u17`: `SDKROOT` | `BUILD_REPLAYS` | `BOTH` |
| `u17`: `QUINT_RETRY_NONDET_SMALLER_THAN` | `MODELS \| REPLAY_MODEL` | the same and `build r` |

Write these as explicit expectations. Do not accept two answers.

**`u20`, extended.** The product is now packed, so change the damage: flip one byte in the middle of the file. New, independent of Raven's code: Python's
`zlib.decompress` of the file equals the bundle that the test builds itself from the trace files of a first run with `RAVEN_KEEP_TEST_SCRATCH=1`. The packed
file is smaller than that text.

**`u21`, new (C5).** The project of `setup` plus a second program `live/main.odin` with `import "core:sys/posix"`, without `inputs`, with its own model `specs/live.qnt`.

1. Full run: the records of `model specs/live.qnt` and `build live` have a `program` line, those of `model specs/m.qnt` and `build r` have none, and `objects/`
   has exactly two entries. *Fails before: four.*
2. Two unchanged runs: only the replay of `live` runs. The log of the fakes shows no `quint` call except version queries, and the runner gets the same names and
   digests as in the first run.
3. Change `r/table.txt`: the model, the build and the replays of `r` run. Change it again: the model is reused.

**`u22`, new (limits).** With a control file the fake `quint` extends one trace to 129 MiB with `os.truncate` (sparse) in an `atexit` handler. The run passes, prints the
note with `model specs/m.qnt` and `128 MiB`, and the record has no `program` line; the next run runs the model again. The same for a fake runner with a
comment of 65 MiB: `build r`, `64 MiB`. Make the replay live for both. *Fails before: no note.*

### 9.2 Unit tests

- `reuse/bundle_test.odin`, `bundle_pack_limits`: round trip of a 1 MiB repetitive bundle; the pack is smaller; unpacking with `limit = size` succeeds and with
  `size - 1`, 0 and -1 fails; packing with limit 8 is `Too_Large`; truncated, empty and changed input fails; every failing allocation (loop as in
  `program_locks_and_allocations`) leaves no memory.
- `reuse/program_test.odin`: `program_read` returns the published bytes. After a change that keeps the size it refuses, while `program_present` is still true. After truncation both refuse, and so they do for
  an intact record whose inner key is another one (copy a record to the file name of a second key) and for a record that names the size `max(u64)`. All
  failing allocations.
- `formal/simulated_test.odin` with the recording `formal/veil_testdata/simulated.json` (`quint run … --main r --invariant falseProperty`), its source `simulated.qnt.txt` and the command
  in the README there. The source is the model of `refute-definition` plus `module lib { val far = false }`, `import lib.*`, `def lam(k) = n > k` and `temporal tp = flag`. Accepted:
  `falseProperty`. Refused: `never`, `flag`, `far`, `lam`, `tp`, `r::falseProperty`, an empty name, an empty or wrong main, cut JSON.
- `formal/closure_test.odin`: line 83 now expects `IO`. New rows of `closure_lean_use`:

| Text | Expected |
| --- | --- |
| `inductive K \| «end» \| «from» \| «begin»` | nothing |
| `def x := «IO».println` | effect `IO` |
| `def «a -- b» := IO.x` | effect `IO` (not taken for a comment) |
| `def «a "q» := IO.x` | effect `IO` (not taken for a string) |
| `def «/-» := IO.x` | effect `IO` |
| `def x := s!"{«}» IO.x}"` | effect `IO` |
| `@[«init»] def z := 1` | runs `init` |
| `def «include_str» := 1` | outside `include_str` |
| `def «y := 1` and `def y» := 1` | outside `quoted identifier` |

  Also: `lean_source_imports("import «sub».L")` is not certain.
- `cli/verify_reuse_test.odin`: `verify_jobs(0, 6) = 6`, `(0, 1024) = 64`, `(0, 1) = 1`, `(2, 6) = 2`, `(64, 2) = 64`; `verify_pool_size(5) = 5`. A table for `odin_build_env_key` with
  every row of 7.2.

### 9.3 Other suites

- `tests/project_verify.py` `p6`: also run without `--jobs` and with `RAVEN_VERIFY_SLOTS=6`: exactly 6 overlap. With the same setting and `--jobs 2`: exactly 2. Give the fake's
  waiting limit as `overlap.wait` in its settings (default 600, here 120), so that the failure before the change does not take ten minutes.
- `tests/veil_cli.py` `refute`: a new control makes the fake `run` print `modules`. With `--main` and a `val` the calls are `--version`, `run`; with an `action` they are
  `--version`, `run`, `compile`, with `expected a named definition` and exit 3. The present assertions with three calls stay, because the plain fake prints no modules.
- `tests/veil_real.py refute-definition`: run each name also with `--main`, and add an imported `val`. Results as in section 6.
- `tests/reuse_identity.py`: `source_edits` also gets `-define:COMPRESS_MEMORY_MAX=1048576`. `audit` stays as it is and is what checks the three new
  packages of 4.2.
- `tests/build_reuse.py`: in `b2`, `ODIN_X` becomes `SOURCE_DATE_EPOCH` with the value `1`, on every system: it is in the key and the real compiler and linker
  accept it (run on Darwin). The review expected
  `SDKROOT=1` to break linking; with the pinned compiler it did not here (run: a program with `core:sys/posix`, exit 0), but a wrong SDK path is no good test value either. New `b19`: after one compile, `LANG`, `LC_ALL`, `LC_CTYPE`, `TZ`, `ODIN_X` and `ODIN_CHECK_JOBS`,
  each alone and all together, compile nothing. After a forced compile with all of them set, the log of the wrapper (extended by the
  environment names and the three fixed values) shows the fixed values and neither `LC_CTYPE` nor `ODIN_X`, and a test that prints `ODIN_X` and `LANG` shows the caller's values. *Fails before.*
- `tests/reuse_inputs.py`: `integration` line 82 and `scope_reuse` line 315: the first change gives `BOTH`, then as before. The scratch run went through all of
  `integration` with only that one difference. `scope_reuse` was not run and is inferred from the same rule.

### 9.4 Mutation controls (only with `ODIN_CHECK_CONTROLS=1`; anchors are always checked)

| Control | Change | Rejected by |
| --- | --- | --- |
| `M12` (moved) | `program_read`: `program_bytes(lock, name, bytes)` → `rule.Product{named.digest, u64(len(bytes))}` | `u20`, now with `build r did not rerun …`: a damaged zlib stream is already refused by its checksum, a damaged program only by the digest |
| `M13` | `part_product_name`: the condition with `before.known` → `true` | `u21` step 1 |
| `M14` | `bundle_unpack`: `max_output_size = limit` → `0` | unit test `reuse.bundle_pack_limits` in the mutant tree |
| `M15` | `is_value_definition`: the test for `action` removed | unit test `formal.simulated_definitions` |
| `M16` | `tokens`: do not skip to `»` | unit test `formal.closure_lean_use` |
| `M9` in `tests/project_verify.py` | `verify_jobs`: `clamp(pool, 1, 64)` → `clamp(pool, 1, 4)` | `p6` |
| `n9` in `tests/build_reuse.py` | `odin_build_env_key`: add `\|\| strings.has_prefix(name, "ODIN_")` | `b19` |

### 9.5 Task

The task exists, is in `[tasks.test] depends`, and keeps this exact content. The new cases are in the script and in the two unit tasks:

```toml
[tasks."test:verify-reuse"]
depends = ["test:formal-unit", "test:reuse-unit", "test:reuse-proof"]
description = "Verify pass reuse with Lean, Quint, native replay, input changes and mutants"
run = "python -B tests/java_free.py python -B tests/verify_reuse.py --shared-baseline"
```

**Not in the gate's list:** `test:build-reuse` (`b2`, `b19`) and `test:veil` (`veil_cli.py`, `veil_real.py`). The implementer runs the named cases, and the review asks for their logs. The gate covers the
core of both changes through `test:cli-unit` and `test:formal-unit`, and a real refutation through `test:project-verify`.

## 10. Files

| File | Change |
| --- | --- |
| `cli/verify_products.odin` | 4.1 to 4.3 |
| `reuse/bundle.odin`, `reuse/program.odin`, `reuse/program_posix.odin`, `reuse/program_windows.odin` | 4.2, 4.3 |
| `cli/reuse_identity.odin` | 4.2: three `core:` packages and three settings |
| `cli/verify.odin`, `cli/verify_slots_posix.odin` | 5 |
| `formal/simulated.odin` (new), `formal/defined.odin`, `cli/check.odin` | 6 |
| `formal/scan.odin`, `formal/lean_use.odin`, `formal/closure.odin` | 7.1 |
| `cli/builds_odin_inputs.odin`, `cli/verify_environment.odin` | 7.2 |
| `formal/simulated_test.odin`, `formal/veil_testdata/simulated.{json,qnt.txt}` (new); the tests of section 9 | tests |
| `README.md`, `docs/migration/raven-env.md`, `impl-plans/raven-cut.md` (new) | documents |

Package boundaries stay: `formal` imports no `cli`, `reuse` no `cli`. New imports: `core:compress/deflate` and `core:compress` (for its error type) in `reuse`,
and both in `cli/reuse_identity.odin` for the settings. The other slice may also edit `README.md` and
`tests/project_verify.py`: keep edits there local.

## 11. Instructions

After each edit run the type check of the brief (`typecheck.py … prebuild`). Build only for a test that is named here, with `-o:none`.

1. Read the odin-safety skill. Write the new and changed tests of section 9 first, and see `u21` step 1, `u22`, `p6` without `--jobs`, `b19` and the new `closure_lean_use` rows fail with the base code. Keep the logs.
2. `reuse/bundle.odin`: `Pack_Result`, `bundle_pack`, `bundle_unpack` (4.2). In the same step add the packages and settings to `cli/reuse_identity.odin`. Run the `bundle_*` unit tests.
    The check of the list is `audit`, in step 11 with `tests/reuse_inputs.py`; a type check does not find a missing entry.
3. `reuse/program*.odin`: `program_locate`, `program_size`, `program_bytes`, `program_present`, `program_read` (4.3). Run the `program_*` unit tests.
4. `cli/verify_products.odin`: limits, rule, note, one read. `product_held` in `make_verify_reuse` keeps its signature.
5. `cli/verify.odin`, `cli/verify_slots_posix.odin`: section 5 and the usage text.
6. Record `simulated.json` with the pinned Quint. Add `formal/simulated.odin`, split `is_selected_definition`, change `cmd_refute` (6).
7. Lean: the three edits of 7.1, in this order: `tokens`, `lean_source_imports`, `lean_use`. The refusal of quoted imports must be in before `lean_use` changes.
8. Environment: 7.2.
9. `odin check cli -vet`, and `odin check cli -target:linux_amd64` and `-target:windows_amd64` for the stubs.
10. `mise run build:cli` once. Then the unit tasks `test:formal-unit`, `test:reuse-unit`, `test:cli-unit`.
11. Start these together, at most three at a time: `python -B tests/verify_reuse.py u2 u5 u6 u16 u17 u20 u21 u22`; `python -B tests/project_verify.py cases P6`;
    `python -B tests/build_reuse.py b2 b18 b19`; `python -B tests/veil_cli.py refute refute_options source_diagnostics`; `python -B tests/veil_real.py refute-definition`; `python -B tests/reuse_inputs.py`.
12. With `ODIN_CHECK_CONTROLS=1`: `tests/verify_reuse.py M12 M13 M14 M15 M16` and `tests/project_verify.py cases M9`. `n9` runs only with all controls of `tests/build_reuse.py`: add a selection by name there if it is missing.
13. `mise run verify:packages`, `mise run verify:tidy`, and the safety checker with `--base eba186927cd42de1eae266157627f31ec7f69637`.
14. Documents. README: the reuse section (which products, packed, the three limits, `--list` reads no product), the `--jobs` default, the compiler environment of `raven builds odin`. raven-env: the sizes in 5.1 with the
    table of 1.1; a line in 5.2 and 5.4 that points here for the rule and the format. Do not rewrite the rest.
15. Measure for `impl-plans/raven-cut.md`, with load and CPU seconds: one Bukko refutation before and after; pack and restore times of one real model; whether Gekko `tests/file_sheet/Contract.lean` and Emaki
    `Keymap.lean` and `Protocol.lean` become reusable, with `raven verify --list` and the built binary, reading only. Record what was not run.
16. Do not run `mise run test`: the gate runs the tasks of the brief.

## 12. Gekko gaps

None: this slice has no native interface code. Duplication between Emaki and Bukko was not examined.

## 13. Left open

- **`--jobs` in the projects.** Bukko and Gekko pass `--jobs 2` and Emaki 4 in `mise.toml`. They gain nothing from section 5 until they drop it, which should wait until their direct Odin builds
  use the compile slots (Fable's proposal 3). The gain is not measured.
- **One simulation for all witnesses of a model** (Gemini, 4b) needs `cli/verify_steps.odin` and `formal/discover.odin`, and reads witness text that Quint calls deprecated.
- **Shared compiled imports, longest part first, `quint check` before `quint run`**: files of the other slice.
- **The identity of `clang` in Build parts of `raven verify`**: open since raven-env, unchanged.
- **Orphaned objects** of pruned records stay until the size limit evicts them. With C5 there are few.
