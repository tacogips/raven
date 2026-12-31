# The environment in the reuse key, and stored traces for replays

Design for base commit `9b7f50a`. There is no Rust reference: the reference is the behaviour at the base
commit. Line numbers refer to the base.

- **Part 1** (core): the environment in the key of a part, points 1 to 4 of the brief.
- **Part 2**: a replay that runs no longer runs its model and its build again.

Part 1 is finished and tested before Part 2 starts. Part 2 is in scope, because the existing program store
already does most of it: the estimate is 200 to 250 lines of Odin. If it grows above 400, stop, take out
Part 2 whole, and say so in `implementation.md`.

Words: a **part**, **pass**, **key** and **record** are those of `raven-verify-reuse.md`. A **claim** is the
statement of a key: everything that can change the verdict is in it. A **product** is what a part leaves for a
replay: the traces of a model, or the program of a build.

## 1. Verified gap

"Run" was observed with `bin/raven` of the base and the fake tools of `tests/verify_reuse.py`. "Read" is from
the source.

| Gap | Where | Evidence |
| --- | --- | --- |
| Every listed variable is in the key of every part | `reuse_env_name` `cli/verify_reuse.odin:53`; added to each part at `:316` | run: after a full pass, a changed `NODE_OPTIONS`, `ODIN_CHECK_CONTROLS`, `LANG`, `SDKROOT` or `NODE_EXTRA_CA_CERTS` each gave `9 ran, 0 reused` |
| Children inherit the whole shell. So a name can't simply leave the key | `advance` `cli/verify_run_posix.odin:171-192`: `desc.env` is only set to add names | read |
| A declared replay can read any variable. Only the listed families are in its key | same | read |
| `TOOLCHAINS`, `COMPILER_PATH`, `CLANG_*` and others reach the compiler and are not in the key, although the shared program store has them | `odin_build_env_key` `cli/builds_odin_inputs.odin:19` against `:53` | read |
| `--list` does not name the input that changed | `reuse_list` `cli/verify_reuse.odin:497` | run: `no stored pass for these inputs` |
| A record holds only the key, so nothing can be compared | `store_begin` `reuse/store.odin:117` | read |
| A replay that runs makes its model and build run, each time | second loop of `make_verify_reuse` `cli/verify_reuse.odin:455-464` | run: an undeclared `core:sys/posix` replay gave `4 ran, 5 reused` in the second and third unchanged run; the list says `a replay that runs needs it` |

What the pinned tools do, measured on Darwin arm64:

| Question | Result |
| --- | --- |
| Quint 0.35.0 with `NODE_OPTIONS=--bogus-flag`, or `--require` of a missing file | exit 0, no effect |
| Quint simulation, seed 7, under `ja_JP.UTF-8` + `Asia/Tokyo` and under `C.UTF-8` + `UTC` | same traces |
| Names in the Quint binary | `QUINT_RETRY_NONDET_SMALLER_THAN` belongs to the simulator, `QUINT_HOME` selects the evaluator, `NODE_EXTRA_CA_CERTS`, `DENO_TLS_CA_STORE` are for downloads |
| Lean 4.36.0 proof of `2^128 + 1 = …` by `decide` | exit 0; with `LEAN_NAT_MAX_SIZE=1` exit 1 (`(kernel) the kernel refused a Nat numeral`). **Lean really reads it, and the verdict changes** |
| Lean with `SDKROOT=/nope` or `NODE_OPTIONS=--x` | exit 0 |
| `leanc` without `SDKROOT`, `DEVELOPER_DIR`, `TOOLCHAINS`, with the fixed locale | builds and runs. This is what the compiled audit needs |

## 2. User journey

A run in one shell stores passes. A run in another shell, with other `NODE_OPTIONS`, `ODIN_CHECK_*` or `LANG`,
reuses all of them. With another `SDKROOT` only the parts that compile, and what depends on them, run.
`raven verify --list` says why:

```text
would run    build ui/clock: no stored pass for these inputs; changed since the last pass: environment SDKROOT
would run    proof proofs/A.lean: no stored pass for these inputs; changed since the last pass: proofs/L.lean
would run    model a.qnt: no stored pass for these inputs; changed since the last pass: specs/x.qnt, specs/y.qnt, its command and 2 more
```

Values are never printed or stored, only names and digests. A part that never passed, or whose last pass is
gone, keeps the old text.

A replay that opens a window runs each time, as before. Its model and its build are now `reused`.

A declared replay (`replays.PATH.inputs`) that reads a shell variable stops seeing it. Its log names the
variables that were withheld.

## 3. Invariants

- **E1** For each part with a claim, each variable that was in the key at the base is now in the key, or has a
  fixed value, or is removed from the children of that part. This makes the change sound without trusting a
  statement about what a tool reads. The only exception is a closed list of three names, `RAVEN_COMPILE_SLOTS`,
  `RAVEN_COMPILE_SLOT_DIR` and `RAVEN_PROGRAM_STORE_MB` (reason in 4.2).
- **E2** Key and children use the same decision procedure (`env_use`). There is no second list.
- **E3** A part with the mode `Unclaimed` never has a key. In the other direction, an undeclared replay without a
  key starts as `Unclaimed` and inherits the whole shell; one with a key starts with the `Replay` column of 4.2.
- **E4** A declared replay sees only the names of 4.3. An undeclared replay that can read its environment has
  no key (existing rule, `odin_runtime`).
- **E5** The description used by `--list` never decides anything. If it is missing, damaged or wrong, only the
  text changes.
- **P1** A product is used only if its record is intact under the key of the part **now**, and the bytes on disk
  have the digest and size in that record.
- **P2** If any step of restoring fails, the part runs.
- **P3** Failing to store a product never loses the pass.
- **P4** Products are in the store of the passes, use its locks, and have a byte limit.

## 4. Part 1

### 4.1 The decision (new file `cli/verify_environment.odin`)

Move `verify_environment` and `reuse_env_name` here. The latter is replaced by:

```odin
Env_Mode :: enum {
	Unclaimed,       // no key: inherit everything
	Tools,           // Raven starts known tools
	Replay,          // a program shown not to read its environment
	Declared_Replay, // a program whose inputs are declared
}
Env_Group :: enum {Compile, Lean, Quint}
Env_Policy :: struct {
	mode:   Env_Mode,
	groups: bit_set[Env_Group], // only for Tools
}
Env_Use :: enum {Inherit, Key, Remove}

part_env_policy  :: proc(part: formal.Part) -> Env_Policy // for the key
// For the start. claimed is choices[part].before.known. Same as part_env_policy, except that an undeclared
// replay without a claim is Unclaimed.
start_env_policy :: proc(part: formal.Part, claimed: bool) -> Env_Policy
env_use          :: proc(policy: Env_Policy, name: string) -> Env_Use
// lifetime: both lists borrow items; the slices belong to allocator.
part_environment :: proc(items: []string, policy: Env_Policy, allocator: mem.Allocator) -> (keyed, removed: []string, err: mem.Allocator_Error)
```

`keyed` holds whole `NAME=value` items, `removed` holds names. `env_use` and both policy procedures are pure.

| Part kind | Mode and groups | Why |
| --- | --- | --- |
| Setup, Tool | Unclaimed | never reused; a Tool part may download through the user's proxy and certificates |
| Check with an engine other than Veil | Unclaimed | already refused (`Java checkers are not identified`) |
| Build | Tools {Compile} | compiles and links |
| Extraction | Tools {Compile} | `raven ir` runs `odin check` and may compile its worker |
| Vectors, Lean | Tools {Compile, Lean} | both |
| Vectors, Quint | Tools {Compile, Quint} | both |
| Proof, Definitions, Bindings | Tools {Lean} | `bindings --check` stops after `lean -c`; it links nothing (`cli/lean.odin`, `check_bindings`) |
| Codegen, Model, Check with Veil, Refute | Tools {Quint} | Veil gets its own closed environment (`veil_environment`, `cli/veil.odin:102`) |
| Replay, inputs declared | Declared_Replay | point 3 |
| Replay, not declared | Replay; at the start without a claim: Unclaimed | point 3, and 4.5 |

Write the kinds as one exhaustive `switch`, so that a new kind does not compile until it is classified.

### 4.2 The lists

`env_use` takes the first row that matches:

| Name | Unclaimed | Tools | Replay | Declared_Replay |
| --- | --- | --- | --- | --- |
| `LANG`, `LC_ALL`, `TZ` | Inherit | Inherit | Inherit | Inherit |
| `DYLD_*`, `LD_*` | Inherit | Key | Key | Key |
| Raven's own settings without influence: the names exempt at the base (`:56-60`, except `QUINT_HOME`), `RAVEN_TOOL_*`, and new `RAVEN_COMPILE_SLOTS`, `RAVEN_COMPILE_SLOT_DIR`, `RAVEN_PROGRAM_STORE_MB` | Inherit | Inherit | Inherit | Remove |
| `RAVEN_SPEC_ROOT` | Inherit | Key with Compile, else Remove | Key | Key |
| other `RAVEN_*` | Inherit | Key | Key | Key |
| `PATH`, `HOME`, `USER`, `LOGNAME`, `TMPDIR` | Inherit | Inherit | Inherit | Inherit |
| `QUINT_HOME` | Inherit | Inherit | Inherit | Remove |
| compile names (below) | Inherit | Key with Compile, else Remove | Remove | Remove |
| `LEAN_*`, `ELAN_*` | Inherit | Key with Lean, else Remove | Remove | Remove |
| other `QUINT_*` | Inherit | Key with Quint, else Remove | Remove | Remove |
| other `ODIN_*`, `NODE_*`, `DENO_*` | Inherit | **Remove** | Remove | Remove |
| anything else | Inherit | Inherit | Inherit | Remove |

Reasons for each family:

- **The `Replay` column removes the families** although the source walk found nothing that reads the environment.
  Such a replay has a key and is reused, and the base had these names in that key. Removing them keeps E1 without
  relying on the walk. The names in "anything else" were never in the key and are still inherited.
- **The three new Raven names** were in the key at the base through the prefix `RAVEN_`. Only `raven builds odin`
  reads them (`cli/builds_odin.odin:262-272`, `cli/builds_odin_posix.odin:13`). They limit concurrent compilations
  and the size of the shared store, like the exempt `RAVEN_VERIFY_SLOTS`. They are inherited and not removed, so
  that a limit set by the user still holds.
- **Compile names.** `SDKROOT`, `DEVELOPER_DIR`, `TOOLCHAINS`, `MACOSX_DEPLOYMENT_TARGET` select the SDK, the
  linker and the target. `CPATH`, `C_INCLUDE_PATH`, `LIBRARY_PATH`, `COMPILER_PATH`, `GCC_EXEC_PREFIX` are search
  paths. `CCC_OVERRIDE_OPTIONS`, `CLANG_*`, `LLVM_*` change the options of clang. `SOURCE_DATE_EPOCH` and
  `ZERO_AR_DATE` change the output. These are the names of `odin_build_env_key` without its `ODIN_`, `LD_`,
  `DYLD_` and locale entries. Take them out into `compile_env_name(name) -> bool` in
  `cli/builds_odin_inputs.odin` and call it from both places. `odin_build_env_key` must accept exactly the same
  names as before (`tests/build_reuse.py:312` uses `ODIN_X`).
- **Odin names, also in the Compile group, only in `env_use`:** `ODIN_ROOT` (libraries), `ODIN_CLANG_PATH`,
  `ODIN_LLD_PATH`, `ODIN_NASM_PATH` (programs that Odin starts), `ODIN_ANDROID_*` (Android tools). All others,
  such as `ODIN_CHECK_JOBS` and `ODIN_CHECK_CONTROLS`, are settings of a project's scripts.
- **Lean.** `LEAN_*` as a family. `LEAN_NAT_MAX_SIZE` changes a verdict (section 1), `LEAN_PATH` and
  `LEAN_SYSROOT` change what is imported, `LEAN_CC` the compiler of `leanc`. `LEAN_NUM_THREADS` and
  `LEAN_STACK_SIZE_KB` probably do not matter; they stay in the key because that is not proven. `ELAN_*`
  selects the toolchain when `lean` is an elan shim. `LEAN_PATH` still refuses reuse, now only of Lean parts.
- **Quint.** `QUINT_RETRY_NONDET_SMALLER_THAN` changes how the simulator draws, so other traces. The rest of
  `QUINT_*` stays in the key as "in doubt". `QUINT_HOME` stays out: the files it leads to are in the key.
- **Node and Deno.** None can change a result once removed: `NODE_OPTIONS` (could preload code),
  `NODE_EXTRA_CA_CERTS`, `DENO_TLS_CA_STORE` (downloads only), `NODE_DEBUG`, `NODE_DISABLE_COLORS`
  (output only). Quint is a standalone program and ignored `NODE_OPTIONS` in the test. Removing them makes the
  claim independent of that. The evaluator is downloaded by the Tool part, which keeps them.
- **`DYLD_*`, `LD_*`** can change any program, so they are in each key.

### 4.3 Declared replays

Only these reach the program: `PATH`, `HOME`, `USER`, `LOGNAME`, `TMPDIR`, the three fixed names, `DYLD_*`,
`LD_*` and the `RAVEN_*` that are in its key. The five process basics are not in the key; as at the base, a
replay that lets its verdict depend on them breaks its declaration. The slot name that `advance` adds itself
(`RAVEN_VERIFY_SLOT`) is unaffected.

When at least one name was removed for a declared replay, `advance` writes one line to the log of the part,
before the `$ command` line. It holds names only, sorted:

```text
raven: declared inputs: the replay does not see DISPLAY, MY_FIXTURES
```

### 4.4 Fixed locale and time zone

`verify_environment` runs before the first capture both for `--list` (`cli/verify.odin:416`) and for a run
(`:277`). There, after `VERIFY_REMOVED_ENV`, set in Raven's own process `LANG=C.UTF-8`, `LC_ALL=C.UTF-8`,
`TZ=UTC`, and unset `LANGUAGE`. Each child, its children, `reuse_query` (tool versions) and `veil_environment`
then see them. If `os.set_env` fails, return `fail(EXIT_FAILURE, …)`.

`C.UTF-8` and not `C`: the JVM of the Java engines uses the locale to decode file names, and `C` breaks paths
that are not ASCII. A system without `C.UTF-8` falls back to `C`, the same for each shell. No tool needed another
value. Replays get the same values. `raven quint`, `raven lean` and `raven renew` outside verify do not change.

### 4.5 Use in capture and start

- `Verify_Reuse.environment` becomes the full snapshot of `os.environ`, taken where it is today. The key filter
  moves to `verify_part_inputs`.
- `verify_part_inputs`: replace line 316. Compute the policy. For `Unclaimed`, `give_up` with
  `"the environment of this part is not identified"`, but only **after** the existing switch, so that the existing
  reasons stay. For each keyed item call `reuse.add_value(&c, "environment NAME", value)`; the name goes into the
  tag. An allocation error gives up.
- `advance`: compute `removed` for `p.part` from a **fresh** `os.environ` (`env_with` takes the same one), with
  `start_env_policy(part, r.reuse_state.choices[p.part].before.known)`, and set
  `desc.env = env_with(extra[:], removed)` when either list is not empty. Compute it once per part, in `fill`, into
  a new field `Running.removed`. On failure the part fails with
  `EXIT_FAILURE` and a line in its log; it never starts with the unfiltered environment.
- **Undeclared replays.** The capture always uses `part_env_policy`, so `Replay`: whether there is a claim is known
  only when it ends. The start uses the result. Without a claim (for example an import of `core:sys/posix`, or a
  dependency without a key) nothing is removed. This can't store a wrong pass: `verify_after_part` returns when
  `before` is not known, even if the capture after the run would give a key. `--fresh` does not change `before.known`,
  so it does not change what a child sees. All other kinds keep their policy without a claim: known tools never
  need the removed names, and a declared replay must see the same with and without a key.
- `env_with` compares each name with each removed name. Both lists are short; leave it.

### 4.6 What changed (`--list`)

New file `reuse/described.odin`, for all platforms (it uses the private helpers of `store_*.odin`):

```odin
INPUTS_LIMIT :: 256 * 1024

// Call after capture_end and before capture_destroy. "" if the capture failed or the text is too long.
capture_describe  :: proc(c: ^Capture, key: rule.Digest, allocator: mem.Allocator) -> string
inputs_save       :: proc(s: Store, label, text: string, allocator: mem.Allocator) -> Store_Error
// Names whose digest differs or that are only on one side. ok is false without a usable last pass.
// lifetime: names belongs to allocator and borrows nothing.
inputs_difference :: proc(s: Store, label, now: string, allocator: mem.Allocator) -> (names: []string, ok: bool)
```

Text: `raven-verify-inputs 1\n`, `key HEX64\n`, then one line `HEX16 NAME\n` for each name in byte order, then
`sum HEX64\n` over all before it. `HEX16` is the first 8 bytes of a SHA-256 over the encoded facts of that name.
A tag that occurs more than once becomes one line: sort the pairs (name, fact digest), then hash each group.

A tool tree would give thousands of lines (Odin's `core`). Give `Fact` a field `group: string`. `add_tree` with
`tool = true` sets it for the facts it adds to the path of the tree, and restores the previous value at the end.
Such facts share the line `tree:PATH`. `group` must **not** enter `capture_end`: keys do not depend on it. A name
with a byte below 32 or with 127 makes the whole description `""`.

The file is `last.` + hex of the SHA-256 of the part label, in the directory of the records. It is written with
`write_record_temp` and `store_publish`, so it is replaced whole. There is one per part, of the newest stored pass.
`inputs_difference` accepts it only if it is a regular file within the limit, its sum is right, its key is a
digest, and `store_lookup` finds the record of that key intact. Otherwise a failed or pruned pass would be called
the last one.

`store_prune`: names with `last.` are not candidates and do not count. When it removed at least one record, it then
removes each `last.` file whose key has no intact record. Without that, their number is limited by the number of
part labels.

CLI:

- `Reuse_Choice` gains `inputs: string`. `verify_part_inputs` gains `describe := false`, and fills it only then.
  An ordinary run must not pay for descriptions of parts that are reused.
- `verify_after_part`: `recapture_part` passes `describe = true` only for the index that is stored, not for its
  needs. After a successful `store_publish`, call `inputs_save`. Ignore its error (E5).
- `reuse_list`: for a part with no reason that is not reusable and not `--fresh`, capture again with
  `describe = true` and the state's own cache (the files are not read again), call `inputs_difference`, and append
  `; changed since the last pass: A, B, C and N more`. At most three names. Empty or not ok: nothing appended.

Shown names (`input_name` in `cli/verify_reuse_list.odin`), in this order of rank, then by name, without duplicates:

| Fact | Shown |
| --- | --- |
| `raven-source-v1` | `Raven itself` |
| `environment X` | `environment X` |
| `file:P`, `absent:P`, `directory:P`, `tree:P` | `P` |
| `odin-flag.*` | `RAVEN_ODIN_FLAGS` |
| `step.*` | `its command` |
| `version.X`, `sdk`, `system`, `lean-audit-program` | `version of X`, `the SDK`, `the operating system`, `the Lean audit program` |
| `need.N` | `part LABEL`, the label of `after[N]` |
| anything else | the tag |

Move `replay_input_advice`, `reuse_list` and `reuse_announcements` to the new file `cli/verify_reuse_list.odin`.
`cli/verify_reuse.odin` has 586 lines and stays below that.

## 5. Part 2

### 5.1 Decision: the program store, in the directory of the passes

`reuse.Program_Store` (`reuse/program.odin`) already has a digest and size in the record, a check of both when
read, publishing by rename, locks, removal of the least recently used object, and cleanup of abandoned work. Open
it on the directory of the passes itself:

```odin
VERIFY_PRODUCT_LIMIT :: 512 * 1024 * 1024 // bytes, for each project
VERIFY_PRODUCT_MAX   :: 64 * 1024 * 1024  // bytes, for one product
reuse.Program_Store{state.store.dir, VERIFY_PRODUCT_LIMIT}
```

Its records **are** the records of the passes: `store_begin` takes the optional `program DIGEST SIZE` line, and
`store_lookup` ignores it. So a pass and its product share one record and one key. `objects/`, `work/` and `locks/`
appear beside the records; `store_prune` skips directories. This is no second store. `rule.may_reuse_program`
decides, which is already proven.

Measured sizes on this machine were 0.8 to 0.9 MB for a replay program. The
trace measurements below supersede the earlier 1.2 to 8.4 MB estimate. See
[raven-cut §1.1](raven-cut.md#11-products) for the compression timings.

| Emaki model | Raw | Zlib level 1 | Zlib level 6 |
| --- | ---: | ---: | ---: |
| `pdf_source/pdf.qnt` | 11.2 MB | 0.30 MB | 0.18 MB |
| `protocol/protocol.qnt` | 32.5 MB | 0.82 MB | 0.51 MB |

The brief suggests the shared program store for the replay program. Rejected: its key describes another command
(`raven builds odin`), so an entry says nothing about the program of this part.

### 5.2 Which products

See [raven-cut §4.1](raven-cut.md#41-which-cliverify_productsodin) for the current retention rule.

A Model or Build that at least one Replay of the plan needs stores its product when it passes. This also covers
replays with a key: after a change in Odin code only the build and the replay run, not the simulation.

| Part | Product name | Content |
| --- | --- | --- |
| Build | `runner` | the file `runner` of the part directory |
| Model | `traces` | one bundle of `random/*.itf.json` and `runs/*.itf.json` |

A record without a product (from a run before this change, or after its object was removed) is still a pass. Only if
a replay needs the product does the part run once more, and then stores it.

### 5.3 The bundle (new file `reuse/bundle.odin`)

```odin
Bundle_File :: struct {name: string, data: []byte}
bundle_encode :: proc(files: []Bundle_File, allocator: mem.Allocator) -> ([]byte, mem.Allocator_Error)
// lifetime: files belongs to allocator; names and data borrow bytes.
bundle_decode :: proc(bytes: []byte, allocator: mem.Allocator) -> (files: []Bundle_File, ok: bool)
```

Text: `raven-bundle 1 COUNT\n`, then for each file `SIZE NAME\n` and SIZE bytes. Nothing may follow. Decode is
strict: decimal without sign or leading zero, SIZE at most the rest (compare before adding), names strictly
ascending, and each name exactly `random/BASE` or `runs/BASE`. BASE ends in `.itf.json`, does not start with a
dot, and has no `/`, no byte below 32 and no 127. So a bundle can never write outside its two directories.
Encode refuses with the same name check and returns empty.

### 5.4 Store and restore (new file `cli/verify_products.odin`)

See [raven-cut §4](raven-cut.md#4-products) for the compressed format, bounds and single-read restore.

```odin
part_product_name :: proc(plan: formal.Plan, index: int) -> string // "" when no replay needs it
product_held      :: proc(state: ^Verify_Reuse, index: int) -> bool
product_restore   :: proc(state: ^Verify_Reuse, index: int, dir: string) -> bool
// lifetime: consumes nothing; the part directory still belongs to the run.
product_publish   :: proc(state: ^Verify_Reuse, index: int, dir: string, record: rule.Record) -> bool
restore_products  :: proc(state: ^Verify_Reuse, dir: string)
```

- **Decide.** In the second loop of `make_verify_reuse`, a Build or Model that a running replay needs runs with
  `rule.must_run(choices[need].reusable, !product_held(state, need))`. If it does not run, set
  `state.restore[need] = true` (new `[]bool`). Tool needs stay `must_run(…, true)`. The loop goes from the last
  part to the first, so the tools of a model that is restored are not started. `product_held` calls
  `program_open` with the choice's key and closes it at once: keeping one lock for each part could use up the 256
  descriptors of a macOS shell. It is false for `--fresh`, without a store, and when not reusable. It writes no
  bytes, so `--list` can use it.
- **Restore.** `run_project` decides whether something runs (split that from `reuse_announcements` as
  `reuse_runs`), makes the run directory, calls `restore_products`, and only then prints the announcements. For
  each `restore[i]`: make the part directory, `program_open` again, and copy the runner with
  `copy_odin_program`, or decode the bundle and write each file. Then check each step of `part_steps` of that
  model that has `count_dir`, with the rule of `after_step` (exact count, or at least one). Close the program on
  each path.
- **Failure.** If any of this fails, remove the part directory, set `run_parts[i] = true`, set `run_parts` of its
  Tool needs, and print `note: the stored traces of LABEL cannot be read; it runs again` (`the stored program of`
  for a build). It then runs like any other part.
- **Store.** `verify_after_part` gains `dir: string` (`r.dirs[p.part]`). When the pass may be stored and
  `part_product_name` is not empty, call `product_publish`: `work_begin`, write the bundle or copy the runner to
  `work.program`, `program_publish` with the record and the part label, `program_close`. If the product is empty
  or above `VERIFY_PRODUCT_MAX`, or any step fails, store the plain record as today (P3). One of the two ways
  writes the record, never both. Then `inputs_save` as in 4.6.
- `program_publish` writes the mode 0500 also for `traces`. That is harmless, and `program_open` requires it.
- `clean_run` (`cli/verify.odin:258`) skips reused parts, because they had no directory. Remove `r.reused ||`:
  the test `os.is_directory(path)` behind it is enough. Otherwise a failed run leaves restored traces behind.

Two runs at once: each has its own work directory, `program_publish` holds the store lock, and equal bytes are one
object. If another run removes an object between the decision and the restore, P2 applies.

### 5.5 Ownership

The command arena owns the state, choices, names and policies. `verify_after_part` keeps its local arena for the
capture, description and bundle; nothing of it leaves the procedure. `Work` and `Program` are closed by `defer` in the
procedure that opened them. In package `reuse` each procedure frees what it allocated with the allocator it was
given, because the unit tests run with `ODIN_TEST_FAIL_ON_BAD_MEMORY`. No threads are added.

## 6. Lean and Quint

Nothing new. `env_use` is a table without state; exhaustive unit tests are the right check. `reuse/rule` does not
change, so `proofs/extracted/ReuseRule.lean` stays fresh. The theorems that carry this work:

- `reuse_iff`, `stored_pass_reused_iff`: a pass is reused only under an equal key.
- `program_reuse_iff`, `missing_program_compiles`: a product is used only with an equal digest and size.
- `skipped_only_when_reusable`: a part is left out only if reusable and its product is not wanted. Here "wanted"
  is "wanted and not held".

They do not show that the lists in 4.2 are complete, or that a product was copied correctly. E1 and the tests cover
that. The store model `specs/verify_reuse.qnt` is unchanged: the order of begin, publish and drop stays the same.

## 7. Acceptance tests

Expectations come from the rules above, never from the output of the new program. `Lab` gives nine parts;
`BUILD`, `MODEL_M`, `LEAN`, `Q` are the sets of `tests/verify_reuse.py`. Let `REPLAYS = REPLAY_MODEL | REPLAY_TRACE`.

### 7.1 Preparation of the fakes

A declared replay no longer sees `FAKE_LOG`. In `FAKE` of `tests/project_verify.py`, the `odin` branch copies the
script to the runner. Write it instead with one line inserted after the first line, which sets the present
`FAKE_LOG`, `FAKE_CFG` and `FAKE_CONTROL` with `os.environ.setdefault`. `FAKE_PREFIX` of `tests/verify_reuse.py`
also appends the environment of each call that is not an identity query, as JSON, to `FAKE_CONTROL/environment.log`.

### 7.2 `test:verify-reuse`

| Test | Steps | Expected |
| --- | --- | --- |
| **u17** same tree, other shell | full run; then one run for each of `NODE_OPTIONS=--trace-warnings`, `ODIN_CHECK_CONTROLS=1`, `LANG=ja_JP.UTF-8`, `NODE_EXTRA_CA_CERTS=/c.pem`, `LC_ALL`, `TZ`, and one with all | each `0 ran, 9 reused` |
| u17 `SDKROOT` | `SDKROOT=/other` | runs `BUILD \| REPLAYS`, and `MODEL_M` until Part 2; reuses `LEAN` and the other models |
| u17 Lean | `LEAN_NAT_MAX_SIZE=1` | runs exactly `LEAN` |
| u17 Quint | `QUINT_RETRY_NONDET_SMALLER_THAN=1` | runs the three models and `REPLAY_MODEL`, and `BUILD` until Part 2 |
| u17 loader | `LD_X=1` | runs all nine |
| **u18** children | `--fresh` with all of the above and `MY_SECRET=1` | no Lean, Quint or Odin call saw `NODE_OPTIONS`, `NODE_EXTRA_CA_CERTS`, `ODIN_CHECK_CONTROLS`; no Lean or Quint call saw `SDKROOT`; each saw `LANG`, `LC_ALL` = `C.UTF-8`, `TZ` = `UTC`; the declared runner saw neither `MY_SECRET` nor `RAVEN_BUILD_ROOT`; its log names `MY_SECRET` and does not contain its value (keep the run with `RAVEN_KEEP_TEST_SCRATCH=1`) |
| u18 undeclared, no claim | the replay imports `core:sys/posix`, no `inputs`; the same shell | its runner saw `MY_SECRET`, `SDKROOT`, `NODE_OPTIONS`, `ODIN_CHECK_CONTROLS`, `LEAN_NAT_MAX_SIZE` and `QUINT_RETRY_NONDET_SMALLER_THAN` |
| u18 undeclared, claim | no `inputs`; `r/main.odin` imports only `../quint-odin`; `--fresh` in the same shell, then twice without `--fresh`, the second time with another `NODE_OPTIONS` | its runner saw `MY_SECRET` and none of the other five; both later runs give `0 ran, 9 reused` |
| **u19** `--list` | after a full run: `SDKROOT=/other`; edit `proofs/L.lean`; edit `raven.json` samples of `other.qnt` | the lines name `environment SDKROOT`; `proofs/L.lean`; `its command`. The proof that imports `L` names `proofs/L.lean` too |
| u19 limits | edit five files of the build | three names and `and 2 more` |
| u19 no guess | damage, then delete, the `last.` file; separately delete the record it names | old text without a suffix; never a failure |
| u19 privacy | `LEAN_X=hunter2` in a stored run, then another value | the list names `environment LEAN_X`; `hunter2` is in no file of the store and not in the output |
| **u20** products (Part 2) | the undeclared `core:sys/posix` replay, three runs | first all nine; second and third `REPLAYS` only, `7 reused`. The runner got the same trace names and bytes in each run |
| u20 damage | change one byte of the `traces` object; delete it; truncate it; the same three for `runner` | each time that part runs with the replays, all pass, and the next run is `REPLAYS` only |
| u20 failure | the runner exits 1 | exit 1; the model is not run; the restored directories of the replay's needs are kept, others not |
| u20 list | `--list` after the second run | `would reuse` for the model and build; no file changed its bytes |

u11 already checks the first run and `--fresh`; its expression stays valid.

Existing cases change in two steps. After Part 1, only the comment and the `LEAN_PATH` loop of u5: such a run now
runs exactly `LEAN`, in each iteration. After Part 2, apply one rule to each expectation: **a build or model whose own
key did not change is reused if it passed before in this store.** For u2 this gives, for example,
`specs/m.qnt` → `MODEL_M | REPLAY_MODEL`; `r/table.txt` → `BUILD | REPLAYS`; `r/saved.itf.json` → `REPLAY_TRACE`;
`@quint` → the three models and `REPLAY_MODEL`; u6 → `REPLAYS`. Derive each by hand; do not copy what the program prints.

### 7.3 `test:reuse-inputs`

| Test | Steps | Expected |
| --- | --- | --- |
| **real_environment** with the pinned Lean | one proof: `theorem q : 340282366920938463463374607431768211456 + 1 = 340282366920938463463374607431768211457 := by decide` | first run passes; `NODE_OPTIONS`, `SDKROOT=/nope` and `LANG` changed: reused; `LEAN_NAT_MAX_SIZE=1`: the part runs and **fails** with `kernel refused`; without it again: reused |
| existing cases | the rule of 7.2 for `integration`, `exceptions`, `scope_reuse` | `exceptions` takes two sets: first run and later runs |

### 7.4 Unit tests

- `cli/verify_reuse_test.odin`, `env_use_table`: the rows of 4.2 as literals, for each policy of 4.1.
- `cli/verify_reuse_test.odin`, `env_start_policy`: an undeclared replay is `Unclaimed` without a claim and `Replay`
  with one; a declared replay, a build and a proof have the same policy in both cases.
- `cli/verify_reuse_test.odin`, `env_lists_leave_no_gap` (E1): a literal copy of the base's names and prefixes (one
  example for each prefix). For each kind with a claim, including both kinds of replay, `env_use` with
  `part_env_policy` is Key or Remove, except for the three fixed names and the three `RAVEN_*` names listed in E1.
  The names exempt at the base were not in its key and are not in this list.
- `reuse/described_test.odin`: order of facts does not matter; `group` does not change the key; added, removed and
  changed names; equal tags; damaged, oversized and non-regular files; each failing allocation.
- `reuse/bundle_test.odin`: round trip with an empty file and binary bytes; each rule of 5.3 broken once, including
  `random/../x.itf.json`, `/x`, a size of 2^64 and trailing bytes; each failing allocation.

### 7.5 Mutation controls (`ODIN_CHECK_CONTROLS=1` only)

Add them to `INPUT_EDITS` and `input_mutant` of `tests/verify_reuse.py`. Their anchors are then checked in ordinary
runs too. Each must be rejected by the named test with the expected difference, not by a build error.

| Control | Change | Rejected by |
| --- | --- | --- |
| **M9** | `advance` ignores `removed` | u18: a child saw `NODE_OPTIONS`, although no key has it |
| **M10** | the Compile group loses its Key result (`SDKROOT` becomes Remove) | u17: `SDKROOT` gives `0 ran` |
| **M11** | `inputs_difference` does not look up the record | u19: a list names inputs of a pass that is gone |
| **M12** (Part 2) | `program_open` accepts any product of the right size (drop `same_digest` through a comparison of the size only) | u20: a changed byte in `traces` is used |

### 7.6 Task

`test:verify-reuse` exists and is in `[tasks.test] depends`. No task is added, and its content stays exactly:

```toml
[tasks."test:verify-reuse"]
depends = ["test:formal-unit", "test:reuse-unit", "test:reuse-proof"]
description = "Verify pass reuse with Lean, Quint, native replay, input changes and mutants"
run = "python -B tests/java_free.py python -B tests/verify_reuse.py --shared-baseline"
```

`test:reuse-inputs` also stays as it is.

## 8. Files

| File | Change |
| --- | --- |
| `cli/verify_environment.odin` | new: 4.1 to 4.4 |
| `cli/verify_reuse_list.odin` | new: list, announcements, names of inputs |
| `cli/verify_products.odin` | new, Part 2 |
| `cli/verify_reuse.odin` | loses the moved code; key, description, products |
| `cli/verify_run_posix.odin` | removed names, log line, directory for `verify_after_part` |
| `cli/verify.odin` | order in `run_project`; `clean_run`. `VERIFY_USAGE` does not change |
| `cli/builds_odin_inputs.odin` | `compile_env_name` taken out, same accepted names |
| `reuse/capture.odin` | `Fact.group` |
| `reuse/described.odin`, `reuse/bundle.odin`, their tests | new |
| `reuse/store.odin` | `last.` files in `store_prune` |
| `tests/project_verify.py`, `tests/verify_reuse.py`, `tests/reuse_inputs.py`, `cli/verify_reuse_test.odin` | section 7 |
| `README.md` (the paragraphs on reuse) | variables of each kind; what a declared replay sees; stored products and their limit |
| `docs/migration/raven-verify-reuse.md` 4.5 | one sentence: replaced by this document |

Dependencies stay as they are: `cli` imports `formal`, `reuse`, `support`; `reuse` imports `formal`, never `cli`. The
names of variables and the words for the user belong to `cli`, the file formats to `reuse`.

## 9. Instructions

After each edit run the type check of the brief (`typecheck.py … prebuild`). Build only for a test that runs.

Part 1:

1. Take out `compile_env_name`. Create `cli/verify_environment.odin` with the moved code, the types and `env_use`.
   Write `env_use_table`, `env_start_policy` and `env_lists_leave_no_gap`, and run only these.
2. Fix the locale in `verify_environment` (4.4).
3. Change the snapshot and the key (4.5). Give up for `Unclaimed` after the switch.
4. Add `Running.removed` with `start_env_policy`, the filtered start and the log line (4.5, 4.3).
5. Prepare the fakes (7.1). Write u17 and u18, and correct u5. Run `u5`, `u17`, `u18` by name.
6. Add `Fact.group` and `reuse/described.odin` with its tests; change `store_prune`.
7. Move the list code; add the description to capture, store and list (4.6). Write u19.
8. Add `real_environment` to `tests/reuse_inputs.py`. Add M9 to M11 and run each once by name.
9. Run `u1` to `u19`. Part 1 is now finished: write its section in `implementation.md` **before** Part 2, with one
   line for each of the points 1 to 4 and each test named in the brief: where the code is, which test shows it.

Part 2:

10. Write `reuse/bundle.odin` and its tests.
11. Write `cli/verify_products.odin`; connect it in `make_verify_reuse`, `run_project`, `verify_after_part` and
    `clean_run`.
12. Write u20 and M12. Change the old expectations by the rule in 7.2, each derived by hand.
13. Count the added Odin lines without tests: `git diff --numstat` and the new files. Above 400: stop, remove
    Part 2, and report it.

End:

14. Update the README and the pointer in `raven-verify-reuse.md`.
15. Run `check.py --base 9b7f50a51e2df9f4a6de11ba85180421ebbfe4ec` of the safety guide. Repair each finding on a
    changed line, or explain it with `// safety:`.
16. Run once: `verify:packages`, `verify:tidy`, `test:cli`, `test:reuse-inputs`, `test:project-verify`, `test:self`,
    `test:verify-budget`, `test:verify-reuse`. After a failure, only the failed one. Run M9 to M12 with
    `python -B tests/verify_reuse.py M9 M10 M11 M12`. Do not run `mise run test`.
17. Record in `implementation.md` the exit code and log of each, and what was not run.

## 10. Gekko gaps

None. This slice has no native interface code. No duplication between Emaki and Bukko was examined.

## 11. Left open

- **A list of variables in `raven.json`.** A declared replay that needs `DISPLAY` can today only drop its
  declaration. A key such as `replays.PATH.environment` would be a new format; wait for a real case.
- **Sharing passes between checkouts.** The project root stays in the key.
- **The identity of clang.** A Build part identifies `cc` (`.C`), while Odin starts `clang`. The value of
  `ODIN_CLANG_PATH` is in the key, the bytes of that program are not. This was so before; the shared program store does it
  right (`.Clang`). Changing it would refuse reuse on systems without `clang` on PATH, so it needs its own decision.
- **`HOME`, `PATH`, `TMPDIR`** are passed and not in the key, as before. Tools found through `PATH` are identified by
  their files.
- **Unknown variables** outside the listed families still reach the tools without being in the key, as before. A closed
  environment for tools would be stricter, but breaks systems such as Nix that pass compiler settings in their
  own variables.
- **First run after the upgrade.** The source of Raven is in each key, so all passes run once more.
- **Windows.** Project mode is refused there; the new files only have to compile.

## 12. Review

The first review had one finding, P1. It is correct and repaired: the `Replay` column of 4.2 inherited four families
that were in the key at the base, although an undeclared replay without runtime imports has a key. The column now says
Remove, and 4.5 separates replays with and without a claim. While checking E1 against the whole table, a second gap
was found that the review did not name: the three new Raven names were neither in the key nor removed. They are now a
stated exception.
