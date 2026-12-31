# Every Lean file is compiled once, and long chains start first

Design for base commit `eba1869`. There is no Rust reference: the reference is the behaviour at the base commit and the slices
[raven-verify](raven-verify.md), [raven-verify-reuse](raven-verify-reuse.md), [raven-lean-audit](raven-lean-audit.md) and
[raven-env](raven-env.md). Line numbers refer to the base.

- **Item 1**: `raven lean prove` and `raven verify` compile each Lean file once.
- **Item 2**: `raven verify` starts the ready part with the longest remaining chain first.

Item 1 comes first. It needs one thing of item 2: the scheduler that lets an import finish before its importer (4.1).

Words: a **part**, **pass**, **key**, **record** and **product** are those of the slices above. An **import** is a Lean file of the project that
another one imports. An **olean** is the file that Lean writes for a compiled module; its **module name** is its path below the root, `proofs/L.lean`
below `.` is `proofs.L`. The **entry** is the file a command was given. "Run" means observed for this design, "read" means taken from the source.

## 1. Verified gap

| Gap | Where | Evidence |
| --- | --- | --- |
| `prove` compiles the entry without keeping the result, then the audit compiles a private copy | `cmd_lean_modules` `cli/lean.odin:464-471`, `run_audit` `cli/audit.odin:181`, compile step `cli/audit.odin:56` | run |
| Each import is compiled for its olean, then again for its audit | `lean_build_module` `cli/lean.odin:196` and `:200` | run |
| Each importing part starts with an empty private directory, so it compiles and audits all its imports again | `part_steps` `cli/verify_steps.odin:101-104`, `cmd_lean_modules` `cli/lean.odin:445-452` | run |
| `bindings`, `build` and `run` compile the entry for the audit and again for the C text | `cmd_lean_native` `cli/lean.odin:553` and `:563` | read; Lean writes the same olean and the same C text when it gets `-o` and `-c` together (run) |
| An importing part can start before its import, because Lean parts have no order among themselves | `lean_parts` `formal/discover.odin:589` adds only extraction parts | read |
| An import that itself imports nothing is compiled under another module name than its importers use: `path_dir` resolves it at once | `lean_parts` `formal/discover.odin:566-575` | run: `proofs/self/IrKernelExtracted.lean` is written as `IrKernelExtracted.olean`, its importer needs `proofs.self.IrKernelExtracted` |
| `raven lean olean` publishes a split module without its other files, so nobody can import what it published, and nobody can see that it is split | `publish_oleans` `cli/lean.odin:89-103` moves only `*.olean`, `cmd_lean_modules` `:450` deletes the rest | run: with `module` in M's first line Lean writes `M.olean`, `.olean.server`, `.olean.private`, `.ir`, `.ir.sig`; only `M.olean` is published, and an import of it fails with `failed to open file '…/M.olean.server'` |
| The first ready part in inventory order starts, whatever it costs | `schedule_candidate` `formal/schedule.odin:63` | read |

### 1.1 Measurements

Nine files of this repository (`Verified`, `RateLimiter`, `ReuseRuleProofs`, `proofs/self/*`, two extractions without their headers), 10 cores, 2026-12-31.
The scripts are in `notes/raven-lean-once/prototype`.

| | Compilations | CPU s | Wall s | Load |
| --- | --- | --- | --- | --- |
| base, `raven verify --fresh --jobs 4`, two runs | 28 | 86.3 and 83.4 | 42.9 and 32.2 | 16 |
| each file compiled once and that olean audited, one after the other, without Raven | 9 | 21.5 (13.8 compile, 7.8 audit) | 16.0 | 14 |
| implementation, `raven verify --fresh --jobs 4`, two runs | 9 | 34.0 and 31.1 | 30.6 and 18.4 | 25.1 and 22.0 |
| implementation before the toolchain-shadow guard, under heavier load | 9 | 42.0 and 37.6 | 83.1 and 59.6 | 36.2 and 38.8 |

An implementation-session baseline of the same fixture compiled 28 times and
used 87.7 and 63.4 CPU seconds, with 52.9 and 21.8 wall seconds at loads 19.3
and 16.7. The audit executable was warm in the second run of each pair.
The driver counted compilations in the second run's retained command log.

The second row is a lower bound for Lean alone; Raven's own hashing is not in it. The sizes of the nine oleans are 0.3 to 6.7 MB.

**Is auditing the same olean the same audit?** Run over the 79 tracked `.lean` files: today's way (private copy, module `RavenAudited`) against the olean of
the file itself, copied to `RavenAudited.olean`. The result files are byte-identical for 78. In `PrivateNative.lean` only the prefix of a private name differs
(`_private.RavenAudited.0.` and the real module name); it is rejected both ways for the same reason. Files that fail to compile fail both ways.

### 1.2 Claims of the advisers

| Claim | Verdict |
| --- | --- |
| Astra 5, Gemini 5: Emaki full run 133 or 130 s shorter with the longest chain first | not repeated here. It is a simulation from logs. Fable expects under 25 s for Bukko |
| Gemini 3: add Lean `.after` edges | not used: they would block an importing part, add parts to a selection and change keys (2.3) |
| Gemini 3: leave out the `defs` audit of each import in `prove`, the entry's audit covers them | true (read: the loop in `Audit.lean` replays and checks every module outside the toolchain). Still not done for imports compiled here: the owner wants the audits to stay |
| Fable 6: a third product in `cli/verify_products.odin` | the store is used, that file is not: the second slice changes it |
| All: `-o` once with `--root` | true, with two traps: a file outside the root is refused (run), and a wrong root causes a collision (run, invariant L5) |

## 2. User journey

Nothing new is typed. The inventory, the `ok`, `FAIL`, `reused` lines and the exit codes stay the same. Differences that can be seen:

1. The order of the `ok` lines, which was never promised.
2. The log of a part names an import that it did not compile: `verified import: proofs/L.lean (compiled and audited by its own part)`. Without that line the import was compiled and audited here, as before.
3. In messages about private names of a proof, the prefix is the real module and not `RavenAudited`.
4. `raven lean build` with a file whose C text cannot be written exits 1 through the audit message instead of with Lean's code.
5. `raven lean olean` with a split `module` file publishes all its files, and removes those of an earlier split version (3.2).

`raven lean prove FILE` alone also compiles every file once. It reads and writes no shared olean.

### 2.1 Invariants

- L1 In one `raven verify` run each Lean file is compiled at most once, except where 3.6 says otherwise. The C text of a bindings part is one more compilation of its entry.
- L2 A file is accepted only if the olean that Lean wrote for it, with `-DwarningAsError=true`, passed the audit. The audited bytes are those of that compilation.
- L3 The audit of an entry still replays through the kernel, and checks for axioms, every import, shared or not.
- L4 A shared olean is used only if (a) the import's own part passed with a known key, and its inputs were the same before and after; (b) the bytes copied have the digest that was
  recorded then; (c) the source has, when it is used, the digest it had then; (d) the same is true for every import below it. Otherwise it is compiled here.
- L5 A shared olean is used only under the module name under which it was compiled.
- L6 Only imports of the entry are visible. An olean that nobody imports, or that the caller has on `LEAN_PATH`, never stands for a file of the project.
- L7 A failed import blocks nothing. The importing part runs and gives its own verdict, as today.
- S1 Durations change only which ready part starts next. They are in no key, no record and no decision about reuse.
- S2 Without usable durations the order is today's, except that an import comes before its importer.
- S3 A part never starts before its needs have passed and its imports have a result, and the run never stops while a part has none.

### 2.2 Decision: where a shared olean comes from

From the directory of the import's part if it ran in this run. From the program store (`verify-store/v1`, name `olean`, key and record of the part) if its pass is reused.
The bytes are checked in both cases, so there is one path into a consumer. If the store has lost the olean, nothing runs again: the consumer compiles the import. A lost olean therefore never changes `N ran, M reused`.

### 2.3 Decision: imports are a second kind of edge

`Part.after` means "must have passed". Lean imports become `Part.imported`: "must have a result". The verdict of an importing part does not depend on the other part, so it is not in its key;
the key already has the text of every import (`add_lean` `reuse/capture.odin:343`). A selection does not grow. An import that is not in the plan is compiled in the consumer.

## 3. Item 1

### 3.1 `cli/audit.odin`: audit what was built

```odin
// Everything of audit_compile after its compile step. DIRECTORY/RavenAudited.olean (and its split files) is the artifact.
audit_artifact :: proc(directory, file, mode, modules: string) -> (result: Json_Data, code: int)

// c_file "": no C text. printed: what Lean wrote on a successful compilation, for the caller to show.
audit_compile :: proc(directory, source_root, source, file, mode: string, modules := "", c_file := "") -> (result: Json_Data, printed: string, code: int)

// Copies OLEAN and those of X.olean.server, X.olean.private, X.ir.sig, X.ir that exist to DIRECTORY/RavenAudited.*
audit_take :: proc(directory, olean: string) -> bool
```

- `audit_artifact` is today's code from `at := Audit_Inputs{…}` on, unchanged: result store, compiled form, interpreted form.
- `audit_compile` keeps its compile step and error texts, adds `-c c_file` directly after `-o olean` when asked, then calls `audit_artifact`.
- `run_audit` (used by `audit`, `audit-file`) is unchanged: one compilation of the private copy.
- `audit_step` returns the output in addition to the code. Only the bindings path shows it, after the `axiom audit ok` line, where the second compilation printed it before.

### 3.2 `cli/lean.odin`: one compilation for an entry and for an import

`lean_build_module`: after the compilation, `audit_directory`, `audit_take`, `audit_artifact("defs")`, `validate_audit("defs")`, remove the directory. The compile command does not change.

`prove`:

1. If the real path of the entry is below the real `src_root` and ends in `.lean`: `directory = audit_directory()`, then
   `run({"lean", "-DwarningAsError=true", "--root=SRC_ROOT", "-o", DIRECTORY/RavenAudited.olean, FILE})` with the inherited output and `LEAN_PATH` as today. FILE is spelled as today
   (`canonical` in a managed run). A nonzero code is returned as it is. Code 0 without a regular olean: `fail(EXIT_FAILURE, "Lean wrote no module for %s", file)`.
   Then `audit_artifact(directory, file, "axioms", ctx.olean_dir)` and `validate_audit`.
2. Otherwise (a file outside the root, another suffix, or a link that leaves the root) today's two steps stay. Lean refuses `-o` there, and another root could give the entry the module name of an import.

`publish_oleans` (the `olean` command): a split module is published whole. `LEAN_SPLIT_SUFFIXES :: [4]string{".olean.server", ".olean.private", ".ir.sig", ".ir"}` stands once in `cli/lean.odin`, for this
procedure, `audit_take`, `keep` and `lean_share_passed`; each suffix replaces `.olean` in the path. The list of modules is still the `*.olean` files in the scratch directory. For each of them, X:

1. Before anything is moved, and as today for all modules first: with `validate`, `lean_output_safe(root, X.olean)`. It checks the directories above the file, and the split files lie in the same directory, so this one call covers them.
   A split name that is a directory in the output is refused there too, with or without `validate`, with `EXIT_FAILURE` and the path.
2. Move each split file of X that exists in the scratch directory, then `X.olean`. In this order a reader never finds a new `X.olean` whose split files are not there yet.
3. Remove each split file of X in the output that the scratch directory did not have. Otherwise a module that is no longer split would keep the old files: Lean still accepts the new olean (run), but `lean_share_passed`
   would take it for split, and the audit's key looks at `.ir.sig` (`cli/audit_results.odin:139`). A link is removed, not followed.

A failed move or removal is `EXIT_FAILURE` with the path, as today for the olean. Two commands that publish the same module to one explicit `RAVEN_LEAN_OLEAN` at once can still mix their files, as they can mix modules today;
the parts of a run have their own directories.

`cmd_lean_native`: one call of `audit_compile` with `c_file = private_c`; the separate `-c` run goes. The entry is still a snapshot, and the C text belongs to exactly the audited compilation.

### 3.3 `formal`: which part gives which import

```odin
Part.imported: []int // indexes of the parts that compile its direct local imports; any index, also a later one. Not in the key.
```

At the end of `lean_parts`, after all `Lean_Info` are known:

1. **Root.** A Lean part without local imports and without an entry in `lean` of `raven.json` takes the root R of the files that import it, if all of them (rooted, not skipped) have the same R and its path below R satisfies the rule of
   `valid_module_path`. Only `Part.root` changes, not `Lean_Info.root`, which the bindings use. With different roots, or none, it keeps its own directory.
2. **Vectors.** A Lean `Vectors` part gets the `root` of the Lean part with the same path, else its directory.
3. **Imports.** For `Proof` and `Definitions`: for every local import, the part with that path if its root is equal. For a Lean `Vectors` part: the part with the same path. For `Bindings` (made in `bindings_parts`): the parts of the
   proof's local imports whose root is equal.

`finish` renumbers `imported` like `after` and drops the parts that are not wanted. It adds nothing to a selection.

In `cli/verify_steps.odin`, a Lean `Vectors` part uses `part.root` instead of `path_dir(part.path)`, and `--import` gets the path below it with dots, without `.lean`.
`verify_part_inputs` passes `part.root` too (`cli/verify_reuse.odin`, case `.Vectors`). The steps of the other parts do not change.

### 3.4 `cli/lean_share.odin` (new): the runner's side

```odin
Lean_Module_State :: enum {Unknown, Ready, Unavailable}
Lean_Module :: struct {
	state:         Lean_Module_State,
	source, olean: rule.Digest, // content digests
	path:          string,      // lifetime: the command arena; absolute path of the olean
}
Lean_Share :: struct {
	modules: []Lean_Module, // one for each part; lifetime: the command arena
	wanted:  []bool,        // some part of the plan imports it
}

lean_share_make    :: proc(plan: formal.Plan) -> (Lean_Share, bool)
lean_share_passed  :: proc(state: ^Verify_Reuse, cache: ^reuse.Cache, index: int, dir: string, record: rule.Record) -> (stored: bool)
lean_share_for     :: proc(state: ^Verify_Reuse, dirs: []string, index: int) -> (manifest: string)
```

`Verify_Reuse` gets the field `lean: Lean_Share`.

REL is the path of the import below its own part's root; because the roots are equal, it is also its path below the consumer's root.

**`lean_share_passed`** is called by `verify_after_part` after `rule.may_store` said yes, inside its arena, with the capture made after the part. It returns false for parts that are not wanted. It

1. takes the source digest from the capture: `reuse.captured_digest(cache, path)`, new in `reuse/capture.odin`, gives the digest of a regular file in the cache. The file is not read again, so (c) of L4 speaks of exactly the bytes that the key covers;
2. reads `DIR/olean/REL.olean`. A missing or irregular file, more than `VERIFY_PRODUCT_MAX` bytes, a split module (one of `LEAN_SPLIT_SUFFIXES` beside it), or a local toolchain shadow gives `Unavailable`. A standard module's name must not start resolving to the toolchain when its local source disappears after the producer passes. This relies on `publish_oleans` publishing those files (3.2); at the base they are lost, and a bare `X.olean` would look complete;
3. sets `Ready` with strings cloned to `state.allocator`;
4. publishes the olean as product `olean` of the part's record: `work_begin`, write, `program_publish(…, prune_records = false)`. Any failure returns false, and the caller stores the plain record as today. `Ready` stays: this run does not need the store.

**`lean_share_for`** is called when a Lean part starts. It collects the closure over `imported`. An `Unknown` module whose pass is reused is restored: `reuse.program_open` with the key `choices[i].before`, name `olean`, limit `VERIFY_PRODUCT_MAX`;
while the lock is held, read the file, require that the digest of `olean`, a zero byte and the bytes equals `program.product.digest`, write the bytes to `dirs[i]/olean/REL.olean`, `Ready`. The source digest comes from `state.cache`. Every failure gives `Unavailable`.
It writes `dirs[index]/imports.txt` and returns its path, or "" if there is nothing to say or it cannot be written.

`clean_run` removes the directories of reused parts already, because their result is `Passed`.

### 3.5 The manifest, and the command's side

The runner sets `RAVEN_LEAN_VERIFIED=PATH` for every `raven lean` child, empty when there is no manifest, in `advance`, where it sets `RAVEN_AUDIT_RESULTS`. So it is in no step and no key.

```text
raven-lean-modules 1
root ROOT
keep
module SOURCE_DIGEST OLEAN_DIGEST REL.lean<TAB>ABSOLUTE_PATH
sum DIGEST
```

`root` is the `RAVEN_LEAN_SRC` of the part. `keep` is there only for a `Proof` part that somebody imports. `sum` covers all lines before it. Digests have 64 lower case hex digits.

```odin
// cli/lean_verified.odin (new). lifetime: all strings belong to the command arena.
Lean_Row      :: struct {source, olean: rule.Digest, rel, path: string}
Lean_Verified :: struct {root: string, keep: bool, rows: []Lean_Row}

lean_verified_parse :: proc(text: string) -> (Lean_Verified, bool)        // pure
lean_verified_read  :: proc() -> Lean_Verified                            // reads and unsets the variable
lean_take_verified  :: proc(ctx: ^Lean_Ctx, rel: string) -> bool
```

`lean_verified_parse` accepts exactly this form. It refuses the whole text for: a wrong sum or first line, an unknown or missing line, a path that is not absolute, a control byte, a `rel` that is not a `valid_module_path` with `.lean`,
a first piece `Init`, `Std`, `Lean` or `Lake`, and two rows whose `rel` are equal after lower-casing (the usual macOS file system is not case-sensitive).

`cmd_lean` reads the variable first, next to `audit_read_environment`, and unsets it, so user code that Lean elaborates does not see it. The rows are ignored if the caller has a `LEAN_PATH`, or if `root` is not the `src_root` of the command.

`lean_build_module` asks `lean_take_verified(ctx, rel)` before it compiles. That decides once for each `rel` and remembers the answer:

1. there is a row; the source below `src_root` has its digest now; every local import of the source, found with the same scanner used in the key capture, is accepted too (a cycle is refused);
2. nothing is at the place in the private directory yet (`path_lexists`);
3. the olean is a regular file, read **once** into memory; those bytes have the digest and are written to the private directory, imports first;
4. print the line of section 2.

If anything is missing, the module is compiled and audited as today. This is never an error.

With `keep`, `prove` copies the audited `RavenAudited.olean` to `RAVEN_LEAN_OLEAN/REL.olean` after `validate_audit` passed, unless it is a split module (one of `LEAN_SPLIT_SUFFIXES` beside `RavenAudited`). An output that includes a local `Init`, `Std`, `Lean` or `Lake` module is also excluded. In either case the runner finds no olean: `Unavailable`. The `olean` command publishes through `publish_oleans` with the change of 3.2.

### 3.6 What is still compiled more than once

- The entry of a bindings part: once in its proof part, once here for olean and C together (three times before).
- A file whose importers have different roots, a split `module` file, a file built against a local toolchain shadow, and a file whose part has no key or did not pass.
- An import that is not in the selection (`raven verify proofs/P.lean`): once in each selected part that imports it.
- `Vectors.lean` is generated and is not a file of the project.

### 3.7 Ownership and failure

| Thing | Owner | On failure |
| --- | --- | --- |
| `Lean_Share` and its strings | command arena, through `state.allocator`. `verify_after_part` works in its own arena, so every string that is kept is cloned | no memory in `lean_share_make`: nothing is shared |
| store lock | `reuse.Program`, `program_close` in a `defer` directly after the open | not opened: compile |
| `reuse.Work` | consumed by `program_publish`, else `work_discard` in a `defer` | plain record |
| `dirs[i]/olean` of an import | the run directory, removed by `clean_run` | consumers copy, so it can go at any time |
| private directory and audit directory | the command, `os.remove_all` in a `defer` | as today |

A consumer writes only to its own private directory. Two consumers can read the same olean at once. No threads are added.

## 4. Item 2

### 4.1 `formal/schedule_order.odin` (new) and `formal/schedule.odin`

```odin
Schedule_Order :: struct {
	imported: [][]int, // lifetime: borrowed; must have a result first. nil: none
	chain:    []i64,   // owned; milliseconds of the part and of the longest way through what waits for it. nil: none
}
// ms: 0 is unknown, and also the value for a part that does not run. ok is false for a cycle, a bad index or length, or no memory; then use {}.
schedule_order :: proc(after, imported: [][]int, ms: []i64, allocator: mem.Allocator) -> (order: Schedule_Order, ok: bool)
schedule_order_destroy :: proc(o: ^Schedule_Order, allocator: mem.Allocator)

schedule_make :: proc(after: [][]int, jobs: int, allocator: mem.Allocator, order: Schedule_Order = {}) -> (s: Schedule, ok: bool)
```

- `schedule_order` sorts the graph of both kinds of edge topologically (Kahn) and goes back over it: `chain[p] = clamp(ms[p], 0, DAY) + max(chain of the parts that need or import p)`, with `DAY = 86_400_000`. The sum saturates at `max(i64)`.
- `schedule_candidate`: a part is ready if it waits, each need has `.Passed`, and each imported part is `.Passed`, `.Failed` or `.Blocked`. Of the ready parts take the longest chain, on a tie the smallest index. Without `chain` the first ready part is taken, as today.
- Blocking uses `after` only. `schedule_make` refuses an `order` whose lengths do not fit. The default argument keeps all existing callers and tests as they are.
- S3: the joint graph has no cycle, so among the waiting parts there is one that waits for no other waiting part. When nothing runs, its needs have passed (else it would be blocked) and its imports have results. It is ready.

A cycle of Lean imports is an error in the project. The run then uses today's order, and both parts fail in Lean.

### 4.2 `cli/verify_times.odin` (new)

File `verify-store/v1/times`. `store_prune` ignores the name. It contains

```text
raven-verify-times 1
MILLISECONDS LABEL
sum DIGEST
```

```odin
verify_times_parse :: proc(text: string, allocator: mem.Allocator) -> (map[string]i64, bool) // pure
verify_times_read  :: proc(state: ^Verify_Reuse) -> []i64    // one for each part, 0 unknown or not running
verify_times_write :: proc(state: ^Verify_Reuse, results: []Part_Result)
```

- A label is `part_label`. A value is 1 to 86400000 without a leading zero. A wrong sum or line, a label twice, a control byte, more than 4096 lines or more than 1 MiB: the whole file counts as missing, without a message.
- `run_plan` reads before it makes the schedule and writes after the last part. Only parts that ran and passed get a new value: the wall time without the wait for a slot, rounded, at least 1. Others keep theirs. If there would be more than 4096, labels that are not in the plan go first.
- It is written with `publish_files` in a private temporary directory and renamed into place, so damaged history cannot redirect the write through a link. Two runs at once: the last one wins. An error is ignored; the next run has the older order.
- `--list` and a run in which everything is reused neither read nor write it.

An unknown part counts 0, but what depends on it still counts. So a new part comes late once.

## 5. Package boundaries

`formal` gets the pure parts: edges, roots, order. `cli` gets files, environment and processes. `reuse` gets only `captured_digest`. `reuse/rule` does not change, so its extraction and proofs stay current.
No new import between packages; `verify:packages` keeps its rules. Metal, windows and fonts are not touched.

**Gekko gaps:** none. Duplicated code between Emaki and Bukko: not looked at in this slice, which only changes Raven.

**Not touched, because the second slice changes them:** `cli/verify_products.odin`, `cli/verify.odin`, `cli/check.odin`, `cli/builds_odin_inputs.odin`, `formal/lean_use.odin`. This slice uses `VERIFY_PRODUCT_LIMIT` and `VERIFY_PRODUCT_MAX` from the first of them.
If the second slice renames these two constants, the join must follow. `VERIFY_REMOVED_ENV` is in `cli/verify.odin`, so `verify_environment` unsets the new variable itself.

## 6. Files

| File | Change |
| --- | --- |
| `cli/audit.odin` | 3.1 |
| `cli/lean.odin` | 3.2, with `publish_oleans`; `Lean_Ctx` gets `verified` and `taken`; one sentence in `LEAN_USAGE` |
| `cli/lean_verified.odin`, `cli/lean_share.odin`, `cli/verify_times.odin` | new |
| `cli/lean_once_test.odin` | new: T1, T2 |
| `cli/verify_steps.odin` | root and `--import` of the Lean vectors |
| `cli/verify_reuse.odin` | field `lean`; `lean_share_passed` before `product_publish`; root of the vectors |
| `cli/verify_run_posix.odin` | manifest when a Lean part starts, variable in `advance`, order and durations in `run_plan` |
| `cli/reuse_identity.odin` | Include the new CLI files in Raven source identity so their changes invalidate pass keys. |
| `cli/verify_environment.odin` | unset `RAVEN_LEAN_VERIFIED`; the name beside `RAVEN_AUDIT_RESULTS` in `env_use` |
| `reuse/capture.odin` | `captured_digest` |
| `formal/discover.odin`, `formal/discover_lean_order.odin` | `Part.imported`, roots, `finish` |
| `formal/schedule.odin`, `formal/schedule_order.odin`, `formal/schedule_order_test.odin` | 4.1 and its tests; the last two are new |
| `specs/verify_order.qnt`, `tests/verify_order/replay/main.odin` | new, section 7 |
| `tests/lean_once.py` | new, section 8 |
| `tests/project_verify.py` | the model replay also for the new spec; the fake's proof gate |
| `tests/verify_reuse.py`, `tests/reuse_inputs.py`, `tests/lean_audit.py`, `tests/cli/main.odin`, `tests/adversarial/cli/expected.json`, `tests/native_helpers/golden/real-quint.json` | expectations of section 8.4 |
| `mise.toml` | section 9 |
| `README.md`, `ODIN-PACKAGES.md` | what is shared, that `times` may be deleted; schedule order in `formal` |

## 7. What Quint and Lean must establish

**Quint.** The order is a state machine with two kinds of edges. `specs/verify_order.qnt` is `prototype/verify_order.qnt` from the shared notes; use it as it is. Six parts, two jobs, an import that has a larger index than its importer,
a tie, and chains computed by hand in the header. Run with Veil: `safe` holds for all **494** reachable states. `neverSettled`, `neverAfterFailedImport` and `neverOutOfOrder` are violated.
`specs/verify_schedule.qnt` stays as it is and now describes the order without durations.

The replay `tests/verify_order/replay` follows `tests/verify_schedule/replay`. It gives `formal.schedule_order` the milliseconds of the header, never the chains, and compares the part that `schedule_next` chose and all six states.

**Lean.** Nothing new. Opening a stored olean is decided by `may_reuse_program`, storing it by `may_store`, both proved. The chain is a saturating sum of clamped numbers and influences no verdict; T4 tests its limits.

## 8. Acceptance tests

### 8.1 Unit tests

| | Case | Expected |
| --- | --- | --- |
| T1 | `lean_verified_parse`: a good text written out in the test, then one test text for each refusal of 3.5 | the rows; `false` |
| T2 | `verify_times_parse`: good, then each refusal of 4.2, with 0, 01, 86400000, 86400001 and -1 | values; `false` |
| T3 | `discover` with a table of sources: P in `proofs/` imports `proofs.L`; `a/L` and `b/L`; an import with two different importer roots; an entry in `lean`; vectors; a selection of only P | roots and `imported` written by hand; the selection has one part |
| T4 | `schedule_order`: the graph of the model; a cycle of two imports; an import of itself; `max(i64)` and negative values; an allocator that fails at each allocation | 12, 9, 10, 11, 10, 6; `false`; no overflow; an empty result |
| T5 | All graphs of `f6_schedule_exhaustive` for up to four parts, with every set of `imported` edges that leaves no cycle and two sets of durations | the final states of the existing oracle, which knows neither imports nor durations |

### 8.2 `tests/lean_once.py`

Real Lean, called through a script that logs its arguments. A **compilation** is a logged call with a `.lean` source and without `--run`. Each case has its own project, HOME, store and slots; the compiled audit is shared.
The base project: `proofs/M.lean` (definition with a private helper), `proofs/L.lean` (theorem, imports M), `proofs/P.lean` (theorem, imports L), `proofs/Q.lean` (theorem, imports M). The expected counts come from this list of four files.

| | Case | Expected |
| --- | --- | --- |
| O1 | `verify --fresh --jobs 4 .` | exit 0; exactly one compilation for each of the four; none of `RavenAudited.lean` |
| O2 | The same with generated bindings for P | one more compilation, of the snapshot, with `-o` and `-c`; the C text equals the output of a direct `lean -c` |
| O3 | A warning, `sorry`, a custom axiom, `native_decide`, `@[csimp]`, `@[extern]`, a skipped kernel check: once as M, once as P | exit 1, `FAIL` and the reason, taken from the fixture. As M: M, L, P and Q all `FAIL`, none `blocked` |
| O4 | `a/L.lean` and `b/L.lean`, both with `private def helper`, imported by one proof | exit 0. With wrong module names Lean says `environment already contains '_private.L.0.helper'` (run) |
| O5 | M: `n := 1`, P: `n = 1`. After a passing run M becomes `n := 2` | P `FAIL`; the message names the changed value |
| O6 | The same change while P is held before its compilation, after M's own part passed | P `FAIL`, and its log has no `verified import: proofs/M.lean` |
| O7 | After a run only P is changed | `1 ran, 3 reused`; one compilation; two `verified import` lines |
| O8 | As O7, but the stored olean of M is one bit different, cut, missing, or the valid olean of another M with `n := 2` | exit 0 with the true theorem; M is compiled once, inside P; still `1 ran, 3 reused` |
| O9 | As O8, but the olean in M's part directory, while P is held | the same, `4 ran` |
| O10 | A `LEAN_PATH` with a foreign `proofs/M.olean`; `RAVEN_LEAN_VERIFIED` in the caller's shell that names it | the first: nothing shared, P is judged by the source. The second: ignored |
| O10-shadow | Remove a project-local `Std.lean` after M passes with syntax defined in that module | P fails because the local syntax disappeared. M's old artifact is unavailable for sharing. |
| O11 | M with `module` in its first line, a `Definitions` part; A imports B imports A | exit 0; M is compiled in its own part and in L, P and Q; no log has `verified import: proofs/M.lean`, and the store has no `olean` product for M; both `FAIL`, the run ends |
| O12 | `raven lean prove proofs/P.lean`, and a proof outside the root | one compilation for each file; two for the one outside; the lines of the base commit on stdout |
| O13 | `raven lean olean` with M split into an empty directory; then with M without `module` into the same one; a split M with a directory in the place of `M.ir` | the five files that a direct `lean -o` writes, byte for byte, and P, checked by Lean alone with that directory as `LEAN_PATH`, passes; only `M.olean`, and P passes; exit 1 and the old `M.olean` unchanged |
| D1 | `--fresh --jobs 1`, six independent proofs and a `times` file that the test writes with its own Python code | the order of the `ok` lines, written by hand; imports first |
| D2 | The same with a missing file, a wrong sum, half a file, a value 0, a label twice, a foreign first line, or a symlink | inventory order, imports first; the same verdicts; a symlink is replaced without changing its target |
| D3 | Everything passed; then `times` is deleted, and written with a day for every label | `0 ran, 4 reused` each time; `--list` is identical |
| D4 | One proof fails | `times` has the passed labels and not the failed one; after the next pass it has all |

### 8.3 Mutation controls (only with `ODIN_CHECK_CONTROLS=1`)

An ordinary run checks the anchors through `scripts/fault_controls.py`.

| | Change | Must fail |
| --- | --- | --- |
| N1 | `lean_take_verified` does not compare the digest of the source | O6: a false theorem passes |
| N2 | it does not compare the digest of the olean | O9 with the olean of another M |
| N3 | two edits, two anchors: an import keeps its own directory as root, and the edges ignore that the roots differ | O4: collision |
| N4 | `prove` returns after the compilation, without the audit | O3 with P |
| N5 | `schedule_candidate` ignores `imported` | replay of `verify_order`, O1 |
| N6 | `schedule_candidate` takes the first ready part | replay of `verify_order`, D1 |
| N7 | `publish_oleans` moves only the `.olean`, as at the base | O13; O11, where L, P and Q fail with `failed to open file` |

### 8.4 Expectations that change

Each is an effect of "one compilation". Nothing else in these files may change.

| File | Change |
| --- | --- |
| `tests/adversarial/cli/expected.json` | the 45 cases with Lean calls. `prove`: the calls `lean -DwarningAsError=true FILE` and `… RavenAudited.lean` become one with `--root` and `-o …/RavenAudited.olean`. Imports: their second call goes. `bindings`, `build`, `run`: `-c` joins the first call, the second goes. L43 exits 1. L13's prefix now also matches the entry; its result is still 9 |
| `tests/cli/main.odin:700-711`, `:751` | the list becomes compile C, audit run, compile B, audit run, compile A with `--root` and `-o`, audit run |
| `tests/verify_reuse.py:81`, `tests/project_verify.py:135` | the fakes recognise a proof by its source and not by the missing `-o`. The fake of `project_verify.py` imports `os` and not `Path`, so it compares `os.path.basename(args[-1])` |
| `tests/project_verify.py`, controls | M2 must be rejected by P6 for the overlap (`overlapped` in the message), not for any failure; the clean control M0 also runs P6 |
| `tests/reuse_inputs.py` `N-compile-vectors` | the anchor and its replacement use `part.root` instead of `dirname(part.path)` (3.3). The mutation stays `compiled_only = true`, and `strict_vectors` still rejects it |
| `tests/lean_audit.py` `SLOT_LEAN`, L8, L11 | `P…` is tested before `-o`, and then writes the olean; L11: one `definition audit ok: ./X.lean` and two `verified import: X.lean` |
| `tests/native_helpers/golden/real-quint.json` | one new entry for `specs/verify_order.qnt` with the text of `verify_schedule.qnt` |

`tests/port_regression.py` tests `audit-file`, whose steps do not change. L12 (three rejections, one audit) must pass **unchanged**: it proves L7.

### 8.5 Runs that go away, and what finds the same defect

| Gone | Defect | Still found by |
| --- | --- | --- |
| second compilation of an entry or import, as `RavenAudited` | warning, `sorry`, type error | the first compilation, same options (O3) |
| the same | the audited bytes are not those of the file | they are now exactly the bytes that Lean wrote for it; before, the audit saw a second result (O3, N4) |
| compilation of an import in each importing part | an import that does not compile or has a warning | its own part, and each importing part, because a failed import is not shared (O3) |
| `defs` audit of a shared import in the importing part | axiom, unsafe, extern, csimp, implemented_by, a wrong kernel term | its own part on the same bytes, and the entry's audit, which replays every import (L3; O3; `l3` in `tests/lean_audit.py`) |
| separate `lean -c` | C text and proof differ | one process writes both from one snapshot (O2; ABI and tamper cases of `tests/stage4_lean_abi.py`) |

No sample, step, seed, trace, witness or test goes away.

## 9. mise tasks

`test:verify-reuse` exists at the base and is in `[tasks.test] depends`. It keeps its name and all it does, and gets the new driver:

```toml
[tasks."test:verify-reuse"]
depends = ["test:formal-unit", "test:reuse-unit", "test:reuse-proof", "test:cli-unit"]
description = "Verify pass reuse with Lean, Quint, native replay, input changes and mutants; one compilation for each Lean file and the order of parts"
run = [
  "python -B tests/java_free.py python -B tests/lean_once.py",
  "python -B tests/java_free.py python -B tests/verify_reuse.py --shared-baseline",
]
```

`test:project-verify` gets one line, after the one for `specs/verify_schedule.qnt`:

```toml
  "python -B tests/java_free.py python -B tests/veil_real.py model specs/verify_order.qnt 494",
```

`python -B tests/project_verify.py replay` replays both specs. No other task changes.

## 10. Implementation instructions

After every edit run the type check of the slice. Build only for the tests named here. Item 1 is steps 1 to 9 and the edges of step 10.

1. Read `odin-safety/SKILL.md`, GUIDE sections 3 to 6 and 10. Save the baseline: run `prototype/count_compiles.py` (arguments: checkout, real `lean`, an empty scratch directory) and note compilations, CPU seconds and load.
2. `cli/audit.odin`: split `audit_compile`, add `audit_take`, the parameter `c_file` and the returned output (3.1). Adapt the two callers. No behaviour changes yet.
3. `cli/lean.odin`: `lean_build_module`, `prove`, `cmd_lean_native`, `publish_oleans` (3.2). Change the expectations of 8.4 except L11. Run `mise run test:cli`, `python tests/adversarial/cli/run.py` and `python tests/stage4_lean_abi.py`. Look at each changed line of `expected.json`; do not accept a regenerated file unread.
4. `formal/discover.odin`: `Part.imported`, roots, `finish`; T3. Then the vectors in `cli/verify_steps.odin` and `cli/verify_reuse.odin`.
5. `reuse/capture.odin`: `captured_digest(cache: ^Cache, path: string) -> (rule.Digest, bool)`, false unless the entry is `.Regular`.
6. `cli/lean_verified.odin` with T1; call `lean_verified_read` at the start of `cmd_lean`; `lean_take_verified` in `lean_build_module`; `keep` in `prove`.
7. `cli/lean_share.odin`. Hooks: `lean_share_make` in `make_verify_reuse`; in `verify_after_part` the condition becomes `!lean_share_passed(…) && !product_publish(…)`; in `fill`, before `part_steps`, `lean_share_for` for `Proof`, `Definitions`, `Bindings` and Lean `Vectors`, into a new field `Running.manifest`; the variable in `advance`.
8. `cli/verify_environment.odin`: unset the variable in `verify_environment` and add it to the list with `RAVEN_AUDIT_RESULTS`.
9. `tests/lean_once.py` with O1 to O13, at most three cases at a time, the fixtures from `tests/lean_negative` and `tests/lean_audit`. The holds use files, never times. Change L11. O1, O7 and O13 must fail with the base binary; record that. The scheduler does not know `imported` before step 10, so O1 can only pass after it. In held cases wait for the `ok` line of the import before the change.
10. `formal/schedule_order.odin`, `formal/schedule.odin`, T4, T5, `specs/verify_order.qnt`, the replay, and the replay line in `tests/project_verify.py`. Then `run_plan`: `schedule_order` with `after`, `imported` and the durations; if it says false, use `{}`.
11. `cli/verify_times.odin` with T2, then D1 to D4.
12. N1 to N7 with `Anchor` and `gate`. Run them once with `ODIN_CHECK_CONTROLS=1`; each must fail for the reason in the table.
13. `mise.toml`, `README.md`, `ODIN-PACKAGES.md`, `real-quint.json`. `mise run verify:packages`, `mise run verify:tidy`, the safety check with `--base eba186927cd42de1eae266157627f31ec7f69637`.
14. Run `test:formal-unit`, `test:reuse-unit`, `test:cli-unit`, `test:lean-audit`, `test:reuse-inputs`, `test:project-verify`, `test:verify-reuse`. The gate runs the rest.
15. Repeat step 1 with the new binary, twice, and add a row to 1.1. Expected: 9 compilations. If CPU seconds do not fall by at least half at a similar load, find out why before you finish. Also record how long `test:verify-reuse` takes; the budget is five minutes. If it is above, run the two drivers' cases with more workers, do not remove any.

## 11. Left open

- Sharing an import that is not in the selection. It needs a key for a part outside the plan.
- Sharing split `module` files (several files for one module) and the bindings' C text between parts.
- Restoring the olean of an entry for `raven lean prove` outside `raven verify`.
- Project scripts that call `lean` or `raven lean prove` themselves (Emaki, Gekko, Bukko). They belong to the projects.
- `lean -c` for the compiled audit is separate and runs once for each machine and toolchain.
- The gain of item 2 in a real project. It must be measured after the pin moves; the numbers in 1.2 are the advisers'.
