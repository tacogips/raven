# Sharing passes between worktrees of one repository

Design for base commit `9fb5bc0`. There is no Rust reference: the reference is the behaviour at the base commit.
It extends [raven-verify-reuse.md](raven-verify-reuse.md); its words (part, pass, key, fact, witness, record, product) keep their meaning.

A part is **shared** when its key names the project, and **local** when its key names the directory of the checkout.
The **shared store** holds the shared passes of one project. The **checkout store** is today's `OUTPUT/verify-store/v1`.

## 1. Verified gap

| Gap | Where | Evidence |
| --- | --- | --- |
| The absolute root is a fact of every key | `verify_part_inputs`, `cli/verify_reuse.odin` (`"project"`) | read |
| The store lies in the output directory, whose name is a hash of the checkout's path | `make_verify_reuse`; `checkout_dir`, `cli/build_paths.odin` | read |
| All other facts of project files are relative already: steps use `@self`, `@need<k>`, `@raven`. The one absolute path, `LEAN_PATH` of Vectors, is in a local kind | `part_steps`, `file_fact` | read |
| In two Emaki checkouts 287 parts that are not builds or replays differ **only** in `project` | descriptions in two stores | measured |
| The choice of the evaluator in `refute_run` needs Veil's lock file; the key does not say whether it is there | `cli/check.odin`, `reuse_add_tool` | read and measured: lock removed, the pass is reused, `--fresh` fails |
| `raven: waiting for one of N compilations` is printed into captured output | `odin_compile_slot`, `cli/builds_odin_posix.odin` | read |

Seconds of the parts, summed: Emaki 5421 s in the kinds without builds and replays, 242 s builds, 549 s replays. Bukko 6302 s, 151 s and 2170 s. Checks with Veil, which stay local, are 12 s and 343 s of the first number. So sharing covers about 87 % of Emaki and 69 % of Bukko.

## 2. Trust

**What the key trusts today for a second run in one checkout it also trusts for a second checkout.** A tool with the same path, version and content, the same environment text and the same inputs under relative names gives the same verdict in both. This holds for Lean, Quint, its evaluator, the compiled audit and Veil's home, which all lie outside the checkouts and are the same files for both.

Not defended, as today: a tool or evaluator that branches on the working directory, a home spelled with `..` or through links, tools exchanged during a run. `--fresh`, release checks and hosted CI reuse nothing and remain the defence.

## 3. Which verdicts can depend on the place (point 1)

| Kind | Place | Evidence |
| --- | --- | --- |
| Model | shared | `quint check`, `run`, `test` with a relative file, fixed seed and counts. Quint has no expression for a file name. Same traces in two directories except `timestamp` and `description` (measured) |
| Refute | shared | The sources are copied to a private directory that differs in every run already (`veil_snapshot`). If the simulator finds nothing, Veil decides; its marker and workspaces are facts and the same files for both checkouts |
| Codegen | shared | Compares generated text. `cwd` only forms the relative import of `quint-odin`; the header names the relative spec |
| Proof, Definitions, Bindings | shared, except by the Lean rule of 3.1 | Operands are relative to `RAVEN_LEAN_SRC`; the verdict is the exit code, the audit and, for Bindings, a comparison of text without paths |
| Check (Veil) | local | Decision of the operator. No fact names the compiled checker that gives the verdict |
| Extraction, Vectors | local | The IR worker decides; it is built per checkout and no fact names it. Their Odin code can use `#file`, `#directory`, `#location`, `#load` |
| Build | local | The program holds absolute source paths: 20 of 20 stored runners do |
| Replay, both forms | local | It is a program that sees its path in `os.args[0]`, in the trace paths and in `#caller_location` |
| Setup; Check with TLC or Apalache | never reused | unchanged |

All Odin code of a closure belongs to a local kind, so Odin needs no rule of its own.

### 3.1 Rules within a shared kind

A part of a shared kind is local when one of these holds. The first reason is kept and shown by `--list`.

| Rule | Where | Reason text |
| --- | --- | --- |
| A relative path of a fact has a component `..` | `file_fact` | `FILE is outside the project` |
| A component of a relative path is a symbolic link, wherever it leads | `lexical_witness` already looks at each component; `file_fact` asks it | `FILE is behind a symbolic link` |
| Lean code of the closure can ask for its file: it has a word of `Lean_Use.runs` **and** some file imports a module of `Init`, `Std`, `Lean` or `Lake` | `add_lean`, decided at depth 0 | `FILE runs Lean code that can name its file` |
| It needs a local part | `verify_part_inputs`, over `part.after` without tools | `it needs PART` |

Links inside the root are refused too, because that is simpler. The only one in Emaki and Bukko, `odin/gekko`, matters to Odin code only. Lean code with `IO`, `System`, `include_str` or `extern` that runs has no key, as today. `native_decide` or `#eval` without such an import cannot name the file and stays shared.

### 3.2 Other facts

| Fact | Treatment |
| --- | --- |
| A file below the root, also in `vendor/` and nested checkouts; the environment | relative name and content; name and text, as today |
| An absolute path (tools, `QUINT_HOME`, collections) | stays absolute, with content. If it lies in one checkout, the other one has another name or reads the same file |
| `project` | `PROJECT` (5.1) for a shared part, the absolute root for a local one |
| **New**, Refute only: `veil-lock` | `present` or `absent`, from `path_lexists` of Veil's lock file. Nothing else changes in the choice of the evaluator |

Nothing is searched and replaced in a fact. A forgotten absolute path costs reuse and never soundness.

## 4. Stored products (point 2)

| Product | Path in it | Decision |
| --- | --- | --- |
| Lean module (`olean`) | none: equal bytes from two directories; 0 of 42 stored modules hold a path | shared |
| Traces | none: 0 of 57 stored bundles | shared |
| Program (`runner`) | source paths | stays with its Build in the checkout store |
| Timings (`times`); descriptions (`last.*`) | none | timings measure one checkout and stay in its store; a description lies beside its record |

**Guard.** Before a product enters the shared store its bytes (traces before compression) are searched for the root and for the output directory. If one occurs, the pass is stored without the product.
**A shared pass without its product** behaves as it does today after an eviction. A model whose traces a running replay needs runs again and stores them. An importing proof compiles and audits the import itself. The pass stays reusable.

A shared model keeps its traces whenever a replay needs it, not only for replays that always run, because every replay runs once in a new checkout. That is about 30 MB for the 132 models of Emaki (215 KB each). Local parts keep today's rule in `part_product_name`.

## 5. The shared store (point 3)

```text
BASE/shared/PROJECT/v1/{RECORDS,last.*,objects,locks,work}     BASE is the parent of the output directory
```

### 5.1 Project

`PROJECT` is the SHA-256 in hex of two strings, each followed by NUL: the real path of git's common directory, and the path of the root below the top of its work tree. Both come from one call, `git rev-parse --path-format=absolute --git-common-dir --show-prefix`. It gives the same two lines in two worktrees, also through a symbolic link (measured).
It runs without `GIT_DIR`, `GIT_WORK_TREE` and `GIT_COMMON_DIR` of the caller, because a git hook sets them and they can name another repository (measured).

- All worktrees of one repository share. Separate clones do not: each has its own store, for itself and its worktrees. Two projects in one repository have two stores.
- A repository that is deleted and replaced by another one at the same path meets the old store. That is harmless: every input is in the key.
- Nothing is shared, and all parts are local, when git is missing or fails, when the directory is no git work tree, or when the output directory is not the one that the policy names. The last case is a local `.raven` directory: its parent is the user's checkout, where Raven must not write.

### 5.2 Private directories

Raven creates `shared`, `PROJECT` and `v1` with mode 0700. At the start of a command it uses the store only if `lstat` shows for each of them a real directory of this user that group and others cannot write.
Otherwise all parts are local and a run prints once: `note: passes are not shared: PATH is not a private directory`. Nothing is repaired with `chmod`. `--list` creates nothing; a missing directory is an empty store.

### 5.3 One lock

Use, publication, removal and pruning of the shared store each hold `locks/store`, the lock that publication of products already holds. Without it a run could prune a record that another checkout has just refreshed.

- **Use**, `store_use`: after all keys are known, look each shared key up and set its modification time. Only a record that is there and was touched is reused.
- **Publish**, `store_put` or `program_publish`: rename. **Remove** after a failure, `store_drop`. **Prune**, `store_prune`: read the directory and the times, choose, remove.
- No code takes the lock twice: `verify` calls `program_publish` with `prune_records = false`, as today. A second `flock` on a new descriptor would wait for itself.
- The system releases the lock when a process dies. It is held for file operations only, never while a part runs or an input is hashed. If it cannot be taken, nothing is reused or stored there, and the existing note `cannot store passes in PATH` names the directory.
- `--list` takes no lock and touches nothing. The checkout store keeps its behaviour and takes no new lock.

**Bound.** Above 4096 records prune removes the oldest by modification time, down to 3072, but never a record that was stored or used in the last 7 days and never a key of its own run.
So the store can be larger than 4096 while that many passes are in use; a record has a few hundred bytes. Objects keep today's rule: 512 MiB, least recently used first, never an open one. Losing one costs a product, not a pass.

### 5.4 Events

- **Form.** Records and objects as in the checkout store, with one more line after `at`: `from PATH`, the checkout that stored the pass. It is for people and decides nothing.
- **Two checkouts run the same part.** Both run it; the second publication replaces the first. Each takes the key and the witness again after its run, as today.
- **Crash.** Nobody reads a `.new.*` file; prune removes it after an hour. A work directory goes when its lock is free. **Failure.** A part that fails or exceeds its time removes the record of its key, also if another checkout stored it. That costs one run.
- **Deleted checkout.** Its passes stay valid: nothing in the store points into it. **Damaged or foreign files** count as missing, by the sum, key, type, size and digest checks of today. **Full disk.** The temporary file is discarded, the note is printed, and the verdict of the run stands.
- **The present store** is not moved. Each key holds the identity of Raven's sources, which this change alters, so no old pass could match.

## 6. What the user sees

```text
$ cd ../emaki-second && raven verify --list
would reuse  proof odin/rich/proofs/Row.lean (passed in /work/emaki-first)
would run    proof odin/x/proofs/T.lean: no stored pass for these inputs; its pass stays with its checkout: odin/x/proofs/T.lean runs Lean code that can name its file
raven verify: 231 would run, 291 would be reused
```

- `(passed in PATH)` stands only in `--list`, behind a pass that another checkout stored. Ordinary runs, the summary and exit codes keep their form.
- `its pass stays with its checkout: REASON` stands for the rules of 3.1, and only when the shared store is in use. For a local kind nothing is added; the README lists the kinds.
- If nothing can be shared, `--list` says so once: `note: passes are not shared: REASON`. The line about compile slots is printed only when stderr is a terminal, also with `--verbose`.

## 7. Invariants

I1 to I7 of `raven-verify-reuse.md` hold for both stores; I8, the bound, is that of 5.3 for the shared one.

- S1 A reused pass was made with the facts that the consumer has now, and a part whose verdict can depend on the place is local.
- S2 A local key contains the absolute root, a shared one `PROJECT`. They differ: a root begins with `/`.
- S3 The second capture decides the place again. If it changed, the key changed and nothing is stored.
- S4 No product in the shared store holds the root or the output directory.
- S5 Pruning removes no record that was used in the last 7 days. A reused record was touched under the lock when the run decided.
- S6 `--list` changes no file.

## 8. Packages and API

`reuse` learns what a local capture is and how to use a store under its lock. `cli` knows git, projects and kinds. `reuse/rule` and `formal` do not change, so their proofs and extractions stay.

```odin
// reuse/capture.odin
Capture :: struct {..., local: string, lean_toolchain: bool} // local: "" or the first reason; owned like `reason`
Entry   :: struct {..., linked: bool}                        // a component of a relative path is a symbolic link
stay_local :: proc(c: ^Capture, reason: ..string)              // keeps the first reason
// reuse/store.odin. origin "" is a checkout store: no lock, no `from` line, today's pruning
Store :: struct {dir, origin: string}                        // borrowed
STORE_LIVE_SECONDS :: 7 * 24 * 3600
store_lookup_from :: proc(s: Store, key: rule.Digest, allocator: mem.Allocator) -> (rule.Record, string)
store_use  :: proc(s: Store, keys: []rule.Digest, used: []bool, allocator: mem.Allocator) -> Store_Error
store_put  :: proc(s: Store, r: rule.Record, label: string, allocator: mem.Allocator) -> Store_Error // begin and publish
// reuse/store_posix.odin, with refusing twins in store_windows.odin
private_directory :: proc(path: string, create: bool, allocator: mem.Allocator) -> bool // 5.2
Program_Store :: struct {dir: string, limit: u64, origin: string} // reuse/program.odin
// cli/verify_shared.odin (new)
shared_open      :: proc(state: ^Verify_Reuse, out: Output, create: bool) // sets shared and project, or unshared
project_identity :: proc(root: string) -> (project, problem: string)
kind_is_local    :: proc(kind: formal.Part_Kind) -> bool                  // a switch without default
part_store       :: proc(state: ^Verify_Reuse, index: int) -> reuse.Store
product_portable :: proc(state: ^Verify_Reuse, index: int, data: []byte) -> bool
// cli/verify_reuse.odin; failed_store replaces write_failed; is_local: by kind, by rule or because nothing is shared
Verify_Reuse :: struct {..., shared: reuse.Store, project, unshared, failed_store: string}
Reuse_Choice :: struct {..., is_local: bool, local, from: string}
make_verify_reuse :: proc(plan: formal.Plan, out: Output, fresh, create: bool) -> Verify_Reuse
```

**Ownership and failure.** The command arena owns all strings of `Verify_Reuse` and its choices. The second capture has its own arena, and none of its strings may leave it. An allocation failure while the place is decided gives up the key; it never yields "shared". There are no new threads and no new lock files.

## 9. What Quint and Lean establish (point 4)

Two small models lie in the shared notes under `prototype/` and are copied to `specs/`. `specs/verify_reuse.qnt` stays as it is: it covers one checkout, damage and failures.

- `shared_passes.qnt`: two checkouts with one store; edit, begin, finish, write, publish, crash at any point, prune. A `bound` part is accepted in one checkout only and stands for any local part. `safe`: a pass is stored and reused only where the tools accept. Controls that must be violated: `neverAcross`, `neverBoth`, `neverOrphan`. Four fixed histories are `run` definitions.
- `shared_prune.qnt`: the lock of 5.3 with separate steps for choosing and removing. `safe`: no live record is removed. A run of more than 7 days is not covered.

Observed on 2027-01-01: `raven quint verify --invariant safe` holds for both with Veil (266 s and 75 s under load 31), and `raven quint refute` violates each control. In the simulator the key without the checkout and `locked = false` violate `safe`. Repeated for this revision: no violation in 20,000 samples of 30 steps for each model, and the 4 fixed histories pass. The native replay passed 160 seeded traces and the four fixed histories.

**Replay.** `tests/shared_passes/replay`, built like `tests/verify_reuse/replay`, uses two input directories and one `reuse.Store` with an origin through the public API. It compares all slots, with the `from` line, and both phases after every step. `crash` forgets the `Pending`, so its file stays. `prune` makes the record old and calls `store_prune` with the other keys in `keep`.

**Lean.** Nothing new: the decisions in `reuse/rule` are unchanged.

## 10. Files and mise task

Add: `cli/verify_shared.odin`, `specs/shared_passes.qnt`, `specs/shared_prune.qnt`, `tests/shared_passes/replay/main.odin`, `tests/shared_passes.py`.

Change: `reuse/{capture,capture_posix,store,store_posix,store_windows,program}.odin`, `cli/{verify_reuse,verify_reuse_list,verify_products,lean_share,verify,reuse_identity,builds_odin_posix}.odin`, their unit tests,
`tests/build_reuse.py`, `tests/verify_reuse.py`, `tests/native_helpers/golden/real-quint.json` (it lists every `specs/*.qnt`), `mise.toml`, `README.md`, `ODIN-PACKAGES.md`, sections 4.1 and 13 of `raven-verify-reuse.md`, line 68 of `raven-build-reuse.md`.

`[tasks."test:shared-passes"]` has `depends = ["test:prepare", "test:formal-unit", "test:reuse-unit", "test:cli-unit"]` and `run = "python -B tests/java_free.py python -B tests/shared_passes.py"`.
Its description names models, replay, facts, local rules, products, lock, bound and mutants. Append it to `depends` of `[tasks.test]`.

## 11. Acceptance tests

`tests/shared_passes.py` uses `Lab`, `command` and `expect` of `tests/verify_reuse.py` with its fake tools and the production `bin/raven`. One Lab has one `RAVEN_BUILD_ROOT` and a git repository in three worktrees: A `my project`; B `second checkout with a much longer name`; C, entered through a symbolic link. Literal sets: `SHARED` = definitions L, proofs P and Q, three models (6). `LOCAL` = the build and both replays (3).
Each control is an edit of a source copy that compiles and must fail its case. Controls run with `ODIN_CHECK_CONTROLS=1` and in the release check; an ordinary run checks their anchors.

| | Case and expected result | Controls |
| --- | --- | --- |
| T1 | **Share.** A runs 9. B and C run `LOCAL` and reuse `SHARED`, without a Lean compilation or simulation in the log. Then each reuses 9. `--list` in B before its run gives the same sets, names A, and changes no name, byte or time below `RAVEN_BUILD_ROOT` | `project` is always the root; `kind_is_local` is always false (B reuses a build it never made); `--list` passes `create = true` |
| T2 | **Every kind, real tools.** A project with Setup, Codegen, Extraction, Vectors, Bindings, Proof with an import, Definitions, Model, Check, Refute, Build, Replay. B runs exactly the local kinds and Setup. After an edit of the importing proof, its log in B says `verified import:` | `kind_is_local` is false for Check; for Extraction and Vectors |
| T3 | **Each fact.** In B change each source, option, `LEAN_X`, `QUINT_X`, and the version or content of each tool: the parts that U2 lists run. After a change of a project file A still reuses 9. `--fresh` in B runs 9 | `file_fact` leaves out the content |
| T4 | **Veil's lock, real Quint** (after `prototype/seventh_probe.py`). A refutation passes in A with the lock file. Without it `--list` says `would run` in A and B; with it back, both reuse | the fact `veil-lock` is left out |
| T5 | **Local rules.** One project each: a Quint file behind a link; an import with `..`; `import Std` with `native_decide`; a model that needs an extraction. B runs the part and `--list` gives the reason. The twin without the feature is reused | each of the four rules removed |
| T6 | **Projects.** A separate clone, a second project in a subdirectory, a directory without git, and a local `.raven` directory reuse nothing from A; the last has no `shared` beside it. With `GIT_DIR` of another repository B still shares with A | `PROJECT` without the common directory; without the prefix; `GIT_DIR` kept |
| T7 | **Parallel, edit, crash.** A and B held in the same proof both pass and all records are valid. A file changed and changed back in B during the run: not stored. B killed in Q: A passes, and B then reuses `SHARED` | the second capture is skipped |
| T8 | **Damage.** A is deleted: C still reuses `SHARED`. A damaged record runs again. Each of the three directories as a link or with mode 0777: 9 ran, the note once, the target unchanged. `v1` without write permission, for the full disk: exit 0 and the note | `private_directory` is always true |
| T9 | **Products.** Without the objects, B runs only the model that a replay needs. One changed byte in a bundle: the same. A trace that holds the root of A: its record names no product | `product_portable` is always true |
| T10 | **Lock and bound.** While the test holds the lock, a prune and a run in B wait. 4200 records unused for 30 days and 10 used yesterday: the 10 and the keys of the run stay. A run that only reuses makes an old record live | `store_prune` without the lock; `store_use` without the lock; without the touch; prune ignores the 7 days |
| T11 | **Slot line.** `raven builds odin` waits for a slot: the line is absent in a file, also with `--verbose`, and present on a pseudo terminal | printed always |
| T12 | **Models.** Veil for both, the controls of section 9, and the replay of 160 random and the four fixed traces | the key of a bound part without the checkout; `locked = false` |

Unit tests beside the code belong to these cases: `kind_is_local` as a literal table, `linked`, the record with and without `from`, `private_directory`, and failing allocations of `stay_local` and `store_use`.

**Measurement (point 6).** In a clone below `$TMPDIR` with two linked worktrees of Emaki (or Bukko, if its submodules are complete locally) that differ by one commit; no other checkout is touched and no network is used.
With the base binary and the new one, each with an empty `RAVEN_BUILD_ROOT` and `--jobs 4`: first worktree, then second. Report parts, seconds and load. Expected for Emaki: about 230 run and 290 reused in the second. The bounded Emaki comparison is recorded in [implementation evidence](../../impl-plans/raven-shared-passes.md).

## 12. Implementation instructions

1. Read `AGENTS.md`, its skills and the safety guide. Run the type check of the notes after every edit. Copy the two models; write the replay and T12 first. Until step 3 gives `from`, compare without it.
2. `reuse/capture*.odin`: `linked` from `lexical_witness`; `stay_local` in `file_fact` for a path that does not begin with `/`; `lean_toolchain` where `add_lean` accepts a toolchain import, and the Lean rule at depth 0.
3. `reuse/store*.odin`, `program.odin`: `from PATH` between `at` and `program` (`?` for control characters, left out if it does not fit the record), `store_use`, `store_put`, `private_directory`. With an origin, `store_put`, `store_drop`, `store_prune` and `store_use` take `store_lock`, and prune follows 5.3.
4. `cli/verify_shared.odin`; add it to `singles` in `cli/reuse_identity.odin`. `shared_open` runs after `state.root` is known and compares `out.dir` with `policy_dir(".").target`.
5. `verify_part_inputs`: for a shared kind, `stay_local` for a need that is local; the fact `veil-lock` for a Refute; the fact `project` last, when the place is known. Give `input_name` a text for `veil-lock`.
6. `make_verify_reuse`: capture all parts first, then look up local parts as today and shared ones with one `store_use`, or with `store_lookup_from` for `--list`. Then the loop over needs. Every use of `state.store` for records, products and descriptions, also in `lean_share.odin`, goes through `part_store`; timings do not.
7. `part_product_name`: a shared model that a replay needs gives `traces`. Ask `product_portable` in `write_trace_bundle` before packing and in `lean_share_passed` after `lean_share_ready`, so that the running plan still uses the module. `reuse_finish` prunes each store that was written.
8. `odin_compile_slot`: print only when stderr is a terminal (`posix.isatty(2)`). `b15` in `tests/build_reuse.py` then reads the line from a pseudo terminal. The line about verification slots stays.
9. `tests/verify_reuse.py`: `Lab` sets `GIT_CEILING_DIRECTORIES` to its directory, so that a Lab below a local `.raven` is no part of Raven's own repository. Its cases then test the checkout store as before.
10. README: what is shared and what is not, worktrees and not clones, where the store lies, that `BASE/shared/PROJECT` of one project can be deleted when no run is active, the texts of `--list`, the bound.
11. Run `test:shared-passes` with its controls, `test:verify-reuse`, `test:build-reuse`, `test:reuse-inputs`, `test:project-verify`, `test:cli`, `verify:packages`, `verify:tidy`, the safety check and the measurement. Report what did not run.

## 13. Left open

- Builds, replays, extractions, vectors and checks run once in every new checkout: about 13 % of Emaki and 31 % of Bukko.
- Separate clones do not share. Neither do submodules verified from inside in two worktrees: git gives each worktree its own directory for them.
- If Veil's home is ready but its lock file is gone, the ordinary evaluator decides a Refute and its files are not in the key. The new fact only separates this state from the usual one.
- Two checkouts that start together do not wait for each other's parts. The store of a deleted repository stays until someone deletes it.

**Gekko gaps:** none. This slice has no window, GPU or text code, and no code of Emaki or Bukko was compared for duplicates.
