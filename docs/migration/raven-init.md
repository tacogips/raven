# Raven without Python, mise tasks and links

Status: steps 1 and 2 implemented; steps 3 and 4 open. Base commit of step 1 `32b596f`. This document plans four steps.
Step 2 and the joined behaviour are described in [raven-native.md](raven-native.md), section 14.

Goal: the `raven` command alone runs every model check, proof, binding, replay
and freshness check of a project. mise may install tools. No step may depend on
a mise task, on Python, on a script copied into the project, or on a link into
the Raven source tree.

There is no Rust reference. The reference is the behaviour at the base commit.

## 1. Verified gap

### 1.1 Python started by the native command

State before step 2. Since step 2 raven starts no Python and the six files are gone.

| Helper | Lines | Started from |
| --- | --- | --- |
| `quint-odin/codegen.py` | 501 | `cli/quint.odin:172` |
| `cli/build_paths.py` | 374 | embedded at `cli/run_dir.odin:36`, run with `-c` |
| `quint-odin/shrink.py` | 264 | `cli/quint.odin:76`, `cli/quint.odin:204` |
| `lean-odin/bindings.py` | 163 | `cli/lean.odin:414` |
| `lean-odin/audit_axioms.py` | 115 | `cli/lean.odin:197`, `364`, `395`, `398` |
| `cli/run_dir.py` | 33 | embedded in `cli/run_dir_posix.odin`, run with `-c` |

### 1.2 Files that must lie in the project

State before steps 1 and 2.

The two `cli/` helpers are embedded already. Everything else is looked up
relative to the working directory, which is why projects need links:

| Lookup | Place | Without the file |
| --- | --- | --- |
| `ir/cmd`, all of `ir/**/*.odin` | `cli/ir.odin:83`, `87`, `149`, `179` | "ir/cmd not found; run from the repository root" |
| `lean-odin/audit_axioms.py` and, beside it, `Audit.lean` | `cli/lean.odin:29` | Python cannot open the file |
| `lean-odin/bindings.py` | `cli/lean.odin:414` | the same |
| `lean-odin/runtime.c` | `cli/lean.odin:486` | the C compiler fails |
| `quint-odin/codegen.py`, `shrink.py` | `quint_helper`, `cli/quint.odin:27` | falls back to `vendor/raven/quint-odin`, then fails |
| `tests/parity_native` (the `raven:spec` package) | `cli/ir.odin:214` | projects copy `spec/spec.odin` or set `RAVEN_SPEC_ROOT` |

Projects also import `quint-odin` as Odin source, and generated decoders import
`relpath("quint-odin", <output directory>)` (`quint-odin/codegen.py:105`).

### 1.3 Project layouts in use

| Class | Layout | Must keep working |
| --- | --- | --- |
| A | `vendor/raven` submodule, ignored links `ir`, `quint-odin` and four links in a real `lean-odin/`, created by `scripts/raven-setup.py`. `lean-odin/lean.odin` belongs to the project. | yes |
| B | `vendor/raven` submodule, tracked link `lean-odin -> vendor/raven/lean-odin`, sometimes also `quint-odin` | yes |
| C | `vendor/raven` submodule only; replays import `vendor/raven/quint-odin` | yes |
| D | an old copy of `cli`, `ir`, `quint-odin`, `lean-odin` as real files | reported by `raven init`, never deleted |

In the surveyed projects about nine in ten imports of the package name
`vendor/raven/quint-odin`; the rest name `quint-odin` at the project root.
One project reaches it through the submodule of another submodule.

### 1.4 The order of the steps and stale bindings

Models, proofs, replays and freshness checks are ordered by each `mise.toml`.
`raven verify` (`cli/main.odin`, `cmd_verify`) runs four fixed starter steps.
`raven lean build` compares one bindings file; no command knows all of them.
Steps 3 and 4 address this.

## 2. Decisions for step 1

### 2.1 How `quint-odin` is imported without a link

`raven init` writes **one real, self-ignoring directory `quint-odin/` at the
project root**. It holds the importable Odin files, a `.gitignore` containing
`*`, and `.raven-support`, a manifest with the SHA-256 of every file.

Evidence, measured with the pinned compiler:

- A package reached through a real directory and through a link to that same
  directory is **one** package. Mixed imports compile, so links keep working.
- Two **copies** of `quint-odin` in one program do not compile: "Duplicate
  declaration of 'package quint_odin'". One program must therefore use a single
  path. Raven must not write a second copy where a link exists.
- `raven-quint check-codegen` on a checked-in model succeeds in a directory
  without any Raven source. The generated import depends on the path only, so
  this layout keeps generated files byte-identical.

Rejected:

- *A collection flag printed by raven.* Plain `odin check`, `odin test`,
  editors and dependency checks would all need the flag, every import would
  change, and the name `raven:` already serves `raven:spec`.
- *A directory below `.raven`.* It is scratch, may be cleaned or migrated, and
  is often a link to other storage. Generated imports would change.
- *Writing to `vendor/raven`.* It needs no import change, but it cannot be told
  from a submodule that is not initialised yet.

Effect on existing imports: `quint-odin` imports do not change, whether the
path is a link or a written directory. `vendor/raven/quint-odin` imports work
while the submodule exists. A project that removes the submodule rewrites them
to `quint-odin` in one commit (step 4), never only part of one program.

### 2.2 Where the other support files come from

They are embedded in the binary with `#load_directory` and `#load`, so a
read-only or relocated installation works. Nothing has to be found on disk.

Lookup order for each support file:

1. the present path in the project, if it exists. This is the raven checkout
   and layouts A, B and D: the same arguments as today;
2. (removed by step 2: the `quint-odin` helpers are part of the binary and no support files;)
3. the embedded copy, published on first use as
   `.raven/support/<first 16 hex digits of the tree digest>/`, whose inner
   layout equals a Raven checkout.

A link that leads nowhere is an error with its own message. It never falls
through to rule 3: the project asked for a pinned version.

Rule 3 applies only in a **prepared project root**: an entry `.raven` exists in
the working directory (`lstat`, so a link counts). `raven init` creates it.
An entry `_apalache-out` counts too: `builds prepare` then runs and reports a
storage conflict exactly as at the base commit (`tests/placement_cli.py`); it
never adopts a real directory there.
Without it the command fails with exit 1 and creates nothing. Otherwise a
command started in a subdirectory, or in an unrelated directory, would silently
use the embedded sources and leave a `.raven` there. At the base commit
`raven-ir` refuses both cases, and `tests/adversarial/cli/run.py` checks that
(W02, W03). Rules 1 and 2 need no `.raven`, so a fresh Raven checkout and
layouts with links work as before.

The tool tree is a cache, not project state. `init` neither writes it nor
checks it. `raven:spec` is part of it, so `--fragment=advanced` works by
default in a prepared project. Test files (`*_test.odin`, `ir/adv_tests`) are not embedded.
Measured: the worker builds without them and extracts the gate controller
byte-identically. The embedded data is below 800 KB.

### 2.3 What step 1 does not change

Step 1 alone left the six helpers in Python; step 2 removed them. `raven verify` keeps
its meaning. No project may delete anything because of step 1 alone, except
where section 13 says so.

## 3. User journey

New project, in any directory, with or without git:

```text
$ raven init
created .raven
created _apalache-out
created quint-odin/.gitignore
created quint-odin/contract.odin
created quint-odin/driver.odin
created quint-odin/itf.odin
created quint-odin/json_strict.odin
created quint-odin/replay.odin
raven init: 8 changes
$ raven init
raven init: up to date
$ raven quint codegen models/lease/raven.model.json
$ raven ir check pkg && raven lean prove proofs/Lease.lean
```

After a Raven update, `raven init --check` exits 1:

```text
stale quint-odin/driver.odin
raven: project setup is not current; run raven init
```

Project with links: `raven init` prints `kept quint-odin (link)` and the same
for its other links, prepares storage as every command does, and exits 0.

Old copy: `raven init` exits 1 and changes nothing:

```text
refused quint-odin: not written by raven init; move the directory out of the project
refused ir: old copy of Raven's sources; move it out of the project, raven carries its own
raven: nothing was changed
```

### Command contract

`raven init [--check | --help]`, acting on the working directory. The first
unknown or extra argument gives exit 2 and the usage text on stderr.

| Exit | Meaning |
| --- | --- |
| 0 | set up; or, with `--check`, current |
| 1 | refused, failed, or, with `--check`, something is missing, stale or refused |
| 2 | usage |
| other | the exit code of `raven builds prepare`, unchanged |

Output lines, exact. stdout: `created P`, `updated P`, `removed P`,
`kept P (link)`, then `raven init: N changes` (`1 change`) or
`raven init: up to date`. `kept` lines do not count as changes. stderr:
`missing P`, `stale P`, `obsolete P`, `unfinished quint-odin`, `refused P: reason`
and the final `raven: ...` line. A change is printed after it happened.
Paths are relative to the project.

When `vendor/raven/quint-odin` exists and `quint-odin` is a written directory,
stdout also gets: `note: vendor/raven/quint-odin is a second copy; one program
must import only one of them`.

## 4. Invariants

1. **No loss.** Raven replaces or removes a file in `quint-odin/` only if the
   content there is recorded in the manifest, that is, Raven wrote it.
2. **Recognition.** After a crash between any two steps, also across several
   Raven versions, every file Raven wrote is recorded. The next `init` finishes
   the work and never refuses Raven's own content.
3. **Plan first.** Any refusal prevents every write, including storage links.
4. **Idempotence.** A second `init` writes nothing: same inodes and times.
5. **Check is read-only.** `--check` creates nothing, also in an empty directory.
6. **Atomic files.** A file becomes visible complete, by rename in its directory.
7. **Compatibility.** Where a support file exists at its present path, commands use it. Commands keep the arguments,
   exit codes and environment they had before; raven-native.md section 3 states what equality means for the ported helpers.
8. **Tool cache.** A published tool tree equals the embedded data, or the command
   fails and names the directory. It is never used after a change.
9. **Wrong directory.** Without a present support file and without `.raven`, a
   command that needs the file fails and creates nothing. Since step 2 only the IR worker and `lean build` and `run`
   need one.

Limit: between the last read of a file and the rename that replaces it another
program could write the file. POSIX offers no compare-and-rename. The window is
one system call pair and is stated here instead of hidden.

## 5. Packages and public API

New package `support` (directory `support/`). It imports only `core:`; `cli`
imports it. It is separate from `cli` because the replay and the unit tests run
the publication steps without a process, and `cli` is `package main`.

### `support/files.odin`

```odin
package support

File :: struct {path: string, data: []byte}    // slash separated, sorted by path

IMPORT_DIR :: "quint-odin"

// Files of quint-odin/ in a project: *.odin without *_test.odin, and .gitignore ("*\n").
import_files :: proc(allocator: mem.Allocator) -> ([]File, Error)
// Files of the tool tree, laid out like a Raven checkout.
tool_files :: proc(allocator: mem.Allocator) -> ([]File, Error)

Hash :: [32]byte                               // SHA-256
hash_bytes :: proc(data: []byte) -> Hash
// SHA-256 over path, NUL, decimal length, NUL, data of each file in order.
tree_hash :: proc(files: []File) -> Hash
```

`tool_files` returns `ir/*.odin`, `ir/args/*.odin`, `ir/cmd/*.odin`,
`ir/kernel/*.odin` (all without `*_test.odin`), `lean-odin/runtime.c` and
`tests/parity_native/spec/spec.odin`. `#load_directory` is not a constant: call
it inside the procedure. It is not recursive: name each directory. Its data is
static; only the `[]File` array and joined paths are allocated.

### `support/publish.odin`

```odin
Error :: enum {None, Out_Of_Memory, Unreadable, Changed, Write_Failed}

Kind :: enum {Absent, Regular, Other}          // Other: link, directory, FIFO, device
Seen :: struct {kind: Kind, hash: Hash}        // hash only for Regular

Verdict :: enum {Keep, Create, Update, Remove, Refuse}
// Pure. wanted is nil when this release does not ship the file.
decide :: proc(seen: Seen, wanted: Maybe(Hash), recorded: []Hash) -> Verdict

Step_Kind :: enum {Make_Directory, Record_Intent, Write, Remove, Record_Final}
Step :: struct {
	kind:     Step_Kind,
	name:     string,                          // one path component, "" for the directory
	data:     []byte,                          // file or manifest text
	expected: Seen,                            // what the plan saw
	update:   bool,                            // Write replaces a file
}
Refusal :: struct {name, reason: string}
Plan :: struct {
	steps:      []Step,
	refusals:   []Refusal,                     // not empty: steps is empty
	unfinished: bool,                          // the manifest is in state "writing"
}

plan_directory :: proc(dir: string, files: []File, allocator: mem.Allocator) -> (Plan, Error)
apply_step :: proc(dir: string, step: Step) -> (Error, os.Error)

// Publishes files as parent/<16 hex digits> with one directory rename, or verifies it.
publish_tree :: proc(parent: string, files: []File, allocator: mem.Allocator) -> (dir: string, bad: string, err: Error)
```

All results of a call live in the given allocator and are released together by
its owner. `cli` passes the command arena; tests pass their own arena. Every
`make`, `append` and clone is checked. On `Out_Of_Memory` the result is empty,
so a lost refusal cannot look like permission. `os` calls that need memory use
the given allocator too. State this in a `// lifetime:` comment on `Plan`.

### `decide`

| Seen | Wanted hash | Recorded | Verdict |
| --- | --- | --- | --- |
| Absent | present | any | Create |
| Absent | nil | any | Keep |
| Regular, equal to wanted | present | any | Keep |
| Regular, in recorded | present, different | yes | Update |
| Regular, in recorded | nil | yes | Remove |
| Regular | any other case | no | Refuse |
| Other | any | any | Refuse |

### Manifest `.raven-support`

```text
raven-support 1
state ready
<64 lowercase hex> <name>
```

Lines are sorted by name, then hash; the file ends with a newline. State is
`writing` or `ready`. While writing, a name may occur several times, once for
each content Raven may have left. Names match `[A-Za-z0-9._-]+` and are not
`.`, `..` or `.raven-support`. The reader accepts at most 64 KiB and rejects
anything else as `Refusal{".raven-support", "unreadable manifest"}`.

### `plan_directory`

1. `lstat` the directory. Absent: `Make_Directory` first, then treat it as empty.
   Not a directory: refuse. (The caller handles links before.)
2. List the names, **then** read the manifest. This order matters: files exist
   only after an intent was recorded, so a concurrent `init` is recognised.
3. No manifest and any entry other than temporary names (`.raven-new.*`) and
   `.DS_Store`: one refusal for the directory, "not written by raven init; move
   the directory out of the project".
4. For the union of shipped and recorded names, sorted, call `decide`. Never
   open anything but a regular file. An unknown `*.odin` entry is refused: it
   would join the package. Other unknown entries are ignored.
5. Any refusal: return refusals only.
6. File steps needed: `Record_Intent` with the old lines plus the new ones and
   state `writing`; then `Write` and `Remove` in name order; then `Record_Final`.
   No file step, but manifest text differs from the final text: `Record_Final` only.
   Otherwise no steps.

### `apply_step`

- `Write`: read the target again. Already the wanted content: success, nothing
  written. Different from `expected`: `Changed`. Otherwise create
  `.raven-new.<16 random hex>` with `O_EXCL` and mode 0644, write all bytes,
  check the close, rename. Remove the temporary file on every failure.
- `Remove`: absent is success; different from `expected` is `Changed`.
- `Record_*`: like `Write`, but only the kind is checked: `Other` is `Changed`.
- `Make_Directory`: an existing real directory is success.

A process killed inside a step leaves at most one `.raven-new.*` file. It is
ignored by the compiler and by later runs, and not deleted, because it may
belong to a running `init`.

### `publish_tree`

If the final directory exists, compare every embedded file with it (`bad` names
the first difference; error `Changed`). Extra files in it are ignored except
`*.odin`, which are `Changed`. Otherwise write into
`parent/.new.<random>`, then rename it. If the rename fails because another
process was faster, remove the own temporary directory and verify the winner.

### `cli/init.odin`

```odin
cmd_init :: proc(args: []string) -> int
// Path of one support file, by the order in 2.2. rel is a path of the tool tree.
support_path :: proc(rel: string) -> (path: string, code: int)
```

`support_path` runs `build_paths("prepare")` only when it needs the cache, and
publishes at most once per process. It looks for `.raven` before that call,
because prepare creates it. Its failures:

- no present file and neither `.raven` nor `_apalache-out`: "`P` not found; run from the project root,
  or run raven init there first", exit 1, nothing created. For the IR worker `P`
  is `ir/cmd`;
- dangling link at `rel` or at its first directory: "`P` is a link to a missing
  file; initialise the Raven submodule or remove the link", exit 1;
- cache changed: "`DIR/FILE` was changed; remove `DIR` and run the command again".

`cmd_init` in order:

1. Parse the arguments.
2. Look for old copies, by `lstat` so that links do not count: `ir` real with
   `ir/cmd/main.odin`; `cli` real with `cli/build_paths.py` or `cli/raven-builds.md`;
   `lean-odin/runtime.c` as a regular file while `lean-odin` is not a link.
   Never mention `lean-odin/lean.odin`. Leftovers that raven no longer reads are
   reported as `unused` (raven-native.md 14.3).
3. Look at links: `quint-odin`, `ir`, `lean-odin` and `lean-odin/runtime.c`. One
   that resolves is `kept`; one that does not is refused. A `quint-odin` link
   must lead to a directory containing `itf.odin`.
4. `quint-odin` is not a link: `plan_directory`.
5. Storage state: `.raven` is a directory after following links, and, only if
   `.raven` itself is a link, `_apalache-out` likewise. (With a real local
   `.raven`, prepare deliberately creates no paired entry.)
6. Refusals: print all of them and `raven: nothing was changed`, exit 1. With
   `--check`, print the other findings as well.
7. `--check`: print findings, exit 0 or 1. It checks that storage exists, not
   that it follows the user's policy; every command still does that.
8. `build_paths("prepare")`, then name the entries that did not exist before.
9. Apply the steps. Print and count one line after each `Write` and `Remove`.
   Do not print or count `Make_Directory` and `Record_*`, with one exception: a
   plan that consists only of `Record_Final` prints
   `updated quint-odin/.raven-support` and counts one change.

A failing step prints `raven: cannot write P: ERROR; run raven init again`, or
for `Changed`: `raven: P was changed while raven init was running; nothing was
overwritten`. Exit 1.

In the Raven repository itself step 2 reports the sources as an old copy. That
is intended: the command is for projects.

## 6. Failure paths

| Situation | Result |
| --- | --- |
| Path with spaces | works; only argument arrays are used |
| Read-only installation or moved binary | works; support is embedded |
| Read-only project | `cannot write`, exit 1, nothing half-written |
| `.raven` is a link | followed, as today |
| Conflicting storage policy | message and exit code of `builds prepare`; `quint-odin` untouched |
| No git | works; git is never called |
| Command started outside a prepared project root | exit 1, "run from the project root", nothing created |
| Submodule not initialised | dangling links are refused, nothing written |
| Killed at any point | next `raven init` completes (invariant 2) |
| Several `raven init` of one version at once | all succeed with the same result |
| Two different versions at once | files are complete, but the last manifest may miss one version. `init` then refuses and names the file; removing `quint-odin/` repairs it |
| Edited support file | refused and named; no other file changes |
| Allocation failure | exit 1, no write after it |

## 7. What the model establishes

The protocol is a state machine with crashes, version changes and a second
writer, so a Quint model is warranted. No arithmetic needs Lean. The model
covers two files over three releases (the third drops a file), a crash before
every step, and user edits and deletions at any time.

Measured for the text in appendix A with TLC: 6,594 distinct states, the whole
state space, `safe` holds. Both reachability controls are violated as required.
Without the intent record `safe` is violated; without the second read `safe` is
violated.

The model does not cover the manifest parser, concurrent `init` processes,
partial writes inside one step or the file system. Tests cover the first two;
atomic rename is assumed.

The replay links the model to the code: it applies the real `plan_directory` and
`apply_step` to real files and compares disk, manifest and refusal after each
state. With 200 traces, 100 steps and seed 42 the walk contains 550 crashes
between files, 126 aborts at the second read, 6,188 refused starts, 100
completed runs and 2 removals of an obsolete file.

## 8. Acceptance tests

Expected values come from the repository files, Python's `hashlib` and
`git show`, never from the output of `raven init`.

`support/support_test.odin` (`odin test support`):

- U1 `decide`: all rows of the table, written out as literals.
- U2 manifest: round trip; rejects wrong version, unknown state, bad hex, short
  line, missing final newline, `../x`, `a/b`, `.raven-support`, 64 KiB + 1.
- U3 exhaustive crash test: for every ordered pair of releases (1, 2, 3) and
  every number of applied steps, stop, then start each release. Expect no
  refusal and exactly the files of the last release.
- U4 user content: edit each file before and during a run. The bytes survive,
  the verdict is a refusal or `Changed`.
- U5 a FIFO, a link and a directory in place of a file are refused without a
  blocking open.
- U6 `plan_directory` with an allocator that fails at allocation 1, 2, ... until
  success: `Out_Of_Memory` with an empty plan each time.
- U7 `publish_tree`: publish, reuse, changed file, missing file, extra `.odin`.
- U8 SHA-256 of `""` and `"abc"` against the published constants.

`tests/init_run.py` (independent cases in at most three workers, each with its
own temporary project whose path contains a space):

- I1 fresh project without git: exact stdout of section 3; each file equals the
  repository file; hashes in the manifest equal `hashlib`; second run says up to
  date with unchanged inodes and times.
- I2 `--check` in an empty directory: exit 1, a snapshot of the directory and of
  the build root is unchanged, also with Python removed from `PATH`.
- I3 the embedded tool tree equals a list that Python builds from the repository
  by the rules of 5; `raven init` output contains no path outside the project.
- I4 layouts A, B and C with links to this repository: snapshot unchanged except
  storage, `--check` exits 0 for A and A names the three `unused` files. `check-codegen`,
  `shrink --runner`, `lean prove` and (A) `ir build-worker` pass while a failing Python is first on `PATH`.
- I5 dangling links; I6 old copies of each kind: exit 1, all named, nothing
  written, no storage link.
- I7 an edited file next to a stale one: refused, the stale one not updated.
- I8 an older release (other content plus a file that is no longer shipped, with
  a correct manifest): updated and removed, each named.
- I9 manifest in state `writing` and a left `.raven-new.*`: completed.
- I10 project directory with mode 0555: exit 1 and message; a read-only `quint-odin/` fails on the manifest, its first write. I11 the binary copied
  to a read-only directory. I12 `.raven` linked to other storage.
- I13 eight simultaneous `raven init`: all exit 0, then `--check` exits 0.
- I14 a changed file in `.raven/support/<digest>`: the command refuses.
- I15 usage errors exit 2; `raven --help` lists `raven init`.
- I16 **a project without any Raven source**, with copies of `examples/kv_lease`,
  `examples/gate_controller`, `counter`, `src`, the specs, proofs and
  `lean-odin/lean.odin`. After `raven init`: `check-codegen`, `quint test` with
  `RAVEN_RUNNER=examples/kv_lease`, `ir check-quint` and `ir check-lean` against
  the checked-in extractions, `ir check --fragment=advanced` on a copy of
  `tests/parity_native/packages/01_fixed_arrays`, `lean prove` and `lean run`.
  Every command exits 0. This fails at the base commit.
- I17 trace coverage, called through `--after-replay`: at least one refused
  start, abort, crash between files, completed run and obsolete removal.
- I18 wrong directory: in an empty directory and in a subdirectory of a prepared
  project, `ir check`, `ir extract-quint PKG -o FILE`, `ir build-worker`,
  `lean build` and `lean run` each exit 1, name the project root and create nothing.
- I19 in a directory without `.raven`, `check-codegen`, `shrink --runner` and `lean prove` succeed; a missing
  manifest or trace exits 1 and creates nothing.
- I20 every command (the list is read from the sources) runs while `python` on `PATH` records and fails.
- I21 a project prepared by the `raven` of step 1 (and a fabricated one) is updated; its old tool tree is reported
  `unused` and left unchanged.
- M6 `builds run` starting Python is rejected by I20; M7 treating `audit_axioms.py` as a support link again by I4.

Mutation controls. Each copies `support/`, its replay and `quint-odin` to a
scratch tree, changes one place with the exactly-once rule of
`tests/replace_once.py`, and must fail in the named way. The unchanged copy
must pass first.

- M1 skip `Record_Intent`: the replay reports a step mismatch, and U3 fails.
- M2 remove the second read in `apply_step`: the replay reports a mismatch after
  an edit, and U4 fails.
- M3 `decide` returns Update for unrecorded content: U1 and U4 fail.
- M4 the model without the intent, and M5 without the second read: TLC reports a
  violation of `safe`. The controls `neverReady` and `neverRefused` must be
  violated too.

Run the mutants and the model controls in the same bounded pool.

### Task

```toml
[tasks."verify:init"]
depends = ["build:cli"]
description = "raven init: embedded support, publication model, native replay, old layouts and mutants"
run = [
  "odin test support -vet -o:none -out:.raven/init-unit -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
  "bin/raven quint verify specs/init_publish.qnt --backend tlc --invariant safe",
  "python -B tests/init_run.py replay",
  "python -B tests/init_run.py",
]
```

`init_run.py replay` runs, with `RAVEN_RUNNER=tests/init/replay`:
`bin/raven quint test specs/init_publish.qnt safe 200 100 42 --after-replay
PYTHON -B tests/init_run.py coverage`. Python sets the variable, so the task
needs no shell syntax.

`verify:init` is appended to `depends` of `[tasks.test]`. Nothing else is
removed from that list.

## 9. Files

| File | Change |
| --- | --- |
| `support/files.odin`, `support/publish.odin`, `support/support_test.odin` | new |
| `cli/init.odin` | new |
| `cli/main.odin` | usage line, one `case "init"` |
| `cli/quint.odin` | `quint_helper` returns `(string, int)`, three callers |
| `cli/lean.odin` | audit, bindings and runtime paths through `support_path`; create the parent of the default bindings file (not of an explicit `RAVEN_LEAN_BINDINGS`: case L38) |
| `cli/ir.odin` | root of the worker sources and default of `RAVEN_SPEC_ROOT` |
| `specs/init_publish.qnt`, `tests/init/replay/main.odin`, `tests/init_run.py` | new |
| `mise.toml` | new task, one dependency, more `sources` of `build:cli`, one `verify:packages` line |
| `tests/cli/main.odin`, `tests/adversarial/cli/run.py`, `tests/runner_isolation_matrix.py` | fixtures only, see instruction 8 |
| `README.md`, `ODIN-PACKAGES.md` | one short section each |

Do not touch `.claude`, `.codex` or `.agents` skills: they are mirrored byte for
byte, and other work may be pushed at the same time.

## 10. Implementation instructions

1. Read the odin-safety guide and the `odin-coding`, `odin-package-design` and
   `raven-quint` skills. Run the prebuild type check after every edit.
2. Add `support/files.odin`. Use `#load_directory` in the procedures for the five
   Odin directories and `#load` for single files. Skip names ending in
   `_test.odin` and, for `quint-odin`, everything that is not `.odin`. Sort by path.
3. Add `support/publish.odin` as in section 5. Close each descriptor on each
   path, handle short writes, and never free or assign a named result in a
   `defer`. Then write U1 to U8. Tests create their directories with
   `os.make_directory_temp` below `.raven` and remove them.
4. Copy appendix A to `specs/init_publish.qnt` and run
   `bin/raven quint verify specs/init_publish.qnt --backend tlc --invariant safe`.
5. Write `tests/init/replay/main.odin` with `q.Model` (compare `replay/main.odin`,
   import `../../../quint-odin` and `../../../support`). The state owns one
   directory made below `.raven` and an arena. Release `v` ships `a.odin` with
   `"a<v>\n"` and, for 1 and 2, `b.odin` with `"b<v>\n"`; user content is
   `"user\n"`. `init` empties the directory; the directory itself exists.
   `start` calls `plan_directory`; a refusal sets `refused`. `step` applies the
   next step; `Changed` sets `refused` and drops the plan, any other error fails
   the replay. `crash` drops the plan. `edit` and `delete` change file `arg`.
   `refused` is 0 after every other action. After each state compare `a`, `b`,
   `r1` to `r3`, `ready` and `refused` with values read from disk by code in the
   harness that parses the manifest text itself, and compare "a step is left"
   with `phase != 0`. `r<v>` is 1 when the manifest lists the hash of `"a<v>\n"`.
   Remove the directory at the end.
6. Add `cli/init.odin`. Keep all wording of section 3 and 5 exact.
7. Change the lookups. `quint_helper`: local, vendored, then `support_path`.
   Resolve every helper **before** the command's own `build_paths("prepare")`:
   prepare creates `.raven` and would defeat the check of 2.2. For the implicit
   shrink this is before the prepare in `run_with_runner`; a plain replay needs
   no helper.
   `lean.odin`: replace the constant `AUDIT` by a call. Resolve after the
   existing argument, file and module path checks, which keep their exit 2 (W04,
   L07, L25, L26), and before prepare: the audit script for all six commands,
   also `bindings.py` for `bindings`, `build` and `run`, and also `runtime.c` for
   `build` and `run`. `ir.odin`: `ir_root()` returns `"ir"` when `ir/cmd`
   is a directory, otherwise the `ir` directory of the tool tree; pass it to the
   fingerprint, which must hash the same relative names as today, and to
   `odin build`. `cmd_ir` calls `ir_root()` after `irargs.parse` and before its
   own prepare for commands that write files; `build-worker` calls it too.
   Spec root, resolved only for the advanced fragment: `RAVEN_SPEC_ROOT`, then
   `tests/parity_native` if `tests/parity_native/spec` is a directory, then
   `<tool tree>/tests/parity_native`. The collection root is the parent of
   `spec`, never the tool tree itself. A dangling `ir` link is an error, not a
   fallback.
8. Repair fixtures without changing one assertion:
   - `test_bootstrap` in `tests/cli/main.odin` and `bootstrap` in
     `tests/adversarial/cli/run.py` copy only `cli` and `ir`. Also copy `support`,
     `quint-odin`, `lean-odin` and `tests/parity_native/spec`, which are now
     inputs of the binary.
   - `test_inputs` in `tests/cli/main.odin` expects the arguments
     `quint-odin/codegen.py`, `quint-odin/shrink.py` and
     `lean-odin/audit_axioms.py`. Write these files, empty, at its start, and
     remove the two `quint-odin` files again just before the "consumer builds
     raven from its submodule" block.
   - `make_tree` in `tests/adversarial/cli/run.py`: add, empty,
     `quint-odin/codegen.py`, `quint-odin/shrink.py`,
     `lean-odin/audit_axioms.py`, `lean-odin/bindings.py` and
     `lean-odin/runtime.c`, and `tests/parity_native/spec/spec.odin` with
     `package spec`. `expected.json` names `lean-odin/runtime.c` in 18 cases (R13,
     R14, R20, R21, L23, L24, L27, L30 to L33, L42, L46, L47, L49 to L52) and
     `-collection:raven=tests/parity_native` in I25, I27, I30 and I32.
   - Leave `snapshot` alone. It is only used to compare the trees of the alias
     and the dispatch run of one case, and both come from `make_tree`; skipping
     the new files would only hide a command that changes them. Measured in a
     scratch copy at the base commit with these fixtures and an unchanged
     `snapshot`: 210 checks pass, 0 defects; the bootstrap part was not run.
   - `expected.json`, W02, W03 and W04 stay unchanged. W02 and W03 pass because
     of the prepared-root rule in 2.2: neither directory has a `.raven`. If one
     of them fails, the lookup is wrong, not the test.
   - `tests/runner_isolation_matrix.py` expects `quint-odin/shrink.py` in a work
     directory that lacks it: write it there, empty. `tests/runner_isolation.py`
     already copies the file.
9. `mise.toml`: add the task of section 8 and the dependency. Extend `sources` of
   `build:cli` by `support/*.odin`, `ir/*.odin`, `ir/cmd/*.odin`,
   `ir/kernel/*.odin`, `quint-odin/*.odin`, `quint-odin/*.py`, `lean-odin/*.py`,
   `lean-odin/Audit.lean`, `lean-odin/runtime.c` and
   `tests/parity_native/spec/*.odin`; otherwise mise keeps a binary with old
   support files. Add to `verify:packages`:
   `python "$deps" support --forbid cli --forbid ir --forbid quint-odin`.
10. Write `tests/init_run.py` with the standard library only. Remove `RAVEN_*`
    from the environment, set `RAVEN_BUILD_ROOT`, `HOME` and `XDG_CONFIG_HOME` to
    the scratch directory, and keep it below `.raven`. For I16 resolve real tool
    paths before changing `HOME`. Restore modes before cleanup. Print one line
    per case and exit 1 with the output of a failed one. Give every child a
    timeout. Compile each mutant once with `-o:none`.
11. README: a section "Set up a project" with the journey, the exit codes and the
    import rule of 2.1. `ODIN-PACKAGES.md`: why `support` is separate, and its
    dependency command.
12. Run, in this order and in the foreground: the type check; `verify:packages`;
    `verify:init`; `test:cli`; `test:lean`; `test:extract-lean`; the safety check
    against the base commit; `python tests/adversarial/cli/run.py`. Report each
    result with its log. State every check that did not run.

## 11. Step 2: port the Python helpers

Done; see [raven-native.md](raven-native.md). The plan below is the one made before it.

Order, from small and isolated to large. Each is one commit: port, differential
test, switch the caller.

| # | Helper | Main risks |
| --- | --- | --- |
| 1 | `run_dir.py` | removal relative to directory handles; must not follow links; identity checks stay |
| 2 | `build_paths.py` | slug and hash of the resolved path as bytes, non-ASCII names; exclusive rename on macOS and Linux; metadata, FIFOs and links on migration across volumes; rollback; `config.toml` needs a strict TOML subset that fails on what it cannot read |
| 3 | `bindings.py` | ASCII `\w`; error texts; order of checks |
| 4 | `audit_axioms.py` | isolation directory, `PATH` for the selected Lean, newline translation of captured output, JSON indentation without ASCII escapes |
| 5 | `shrink.py` | offsets count code points after replacement decoding; the JavaScript space set; numbers of any length; exclusive creation; two equal probes |
| 6 | `codegen.py` | JSON escaping and duplicate keys as in Python; name order; SHA-256 over spec, NUL and manifest; working directory rules |

Differential test: one Python driver runs the old helper from `git show` of a
fixed commit and the new command over all manifests, exports, traces, Lean files
(including `tests/codegen_negative`, `tests/lean_negative`, `tests/regression`,
`tests/itf`) and the placement cases. It compares stdout, stderr, exit code and
every written byte; temporary names are normalised, and texts of the Python
runtime itself (`[Errno 2] ...`) are listed explicitly as allowed differences.
A fixture list that is shorter than the files on disk fails. At least one
mutant for each port must be detected.

Deletion comes last, in its own commit. Projects start
`vendor/raven/cli/build_paths.py` directly, before `raven` is built, and some
tests call `quint-odin/shrink.py`. A project sees the deletion only when it moves
its pin, so the pin commit must contain the matching part of step 4. Before
deletion add `raven builds prepare --project DIR`, which those callers need, and
move the package dependency checks from `deps.py` to a raven command or drop
their storage lookup. After step 2 the tool tree holds only `ir`, `Audit.lean`,
`runtime.c` and `raven:spec`.

## 12. Step 3: `raven verify` for a project

- One optional file `raven.json` at the root lists extractions, models, proofs,
  bindings, code generation manifests and replays with their arguments. Without
  it `raven verify` behaves as today. Unknown keys and missing files are errors.
- `raven verify --list` also searches for `raven.model.json`, `*.gen.odin` and
  files whose header says a raven command generated them, and fails on any that
  the file does not list. Unlisted work must not pass silently.
- Freshness first, then models and proofs, then builds and replays. Independent
  parts run at once, at most `--jobs N` (default: the smaller of 4 and the number
  of cores). Output is collected and printed in file order; all parts finish and
  every failure is reported.
- Each part gets a private output. Today `.raven/replay` and `.raven/raven.c` are
  shared names, and the worker build must happen once before the pool.
- A stale file is reported with the exact command that renews it.
- `raven lean bindings --all [--check]` regenerates or compares every listed
  bindings file; each entry has its own proof file, package and library.
- `raven init --check` becomes the first part.
- The scheduler gets a model: bound respected, no part starts before its
  prerequisites, no failure lost.

## 13. Step 4: migrate the template and the projects

Template first, then one project of each class, then the rest.

| Class | After step 1 | May delete after steps 2 and 3 |
| --- | --- | --- |
| A | when the pin passes step 2: take `Audit.lean`, `audit_axioms.py`, `bindings.py` out of `LINKS` of `raven-setup.py`, which fails on a fresh clone otherwise (raven-native.md, section 10) | `scripts/raven-setup.py`, the links and their `.gitignore` lines, tasks that only order raven commands, the copied `raven:spec` |
| B | may drop the tracked `lean-odin` link if nothing imports it | the same tasks |
| C | nothing has to change | the same tasks |
| D | moves the copies out, then `raven init` | the copies |

For each project: remove the links, run `raven init`, rewrite
`vendor/raven/quint-odin` imports to `quint-odin` in one commit, write
`raven.json`, run `raven verify`, compare its list with the old tasks, then
delete. `lean-odin/lean.odin` is project code and stays.

The submodule itself can go only when `raven` can be installed as a pinned
binary. Until then it remains the build source of `bin/raven`, and the `sources`
list of each project's build task must include all inputs of instruction 9.

## 14. Gekko gaps

None. This slice contains no window, GPU, text or input code.

## 15. Deliberately open

- `--check` does not compare linked Raven sources with the running binary. Step 3
  should report a version mismatch.
- User builds of packages that import `raven:spec` still need their own
  `-collection` flag; only raven's own compiler check finds the package itself.
- Old directories in `.raven/support` are not removed. Each is below 1 MB.
- Windows compiles, but `raven init` is tested on macOS only; Linux needs a run.
- A lock against two different Raven versions at the same time.
- How `raven` is distributed as a pinned binary.

## Appendix A: `specs/init_publish.qnt`

```quint
// Publication of the raven-written import directory (support/publish.odin).
// Two files over three Raven releases. Release 3 no longer ships b.
// Disk values: 0 absent, 1..3 content of that release, 9 content written by the user.
module init_publish {
  var op: str
  var arg: int
  var a: int
  var b: int
  // Releases whose hashes the manifest names, as flags, and its final state.
  var r1: int
  var r2: int
  var r3: int
  var ready: int
  // 0 idle, 1 record the intent, 2 files, 3 record the result.
  var phase: int
  var target: int
  // Content the plan saw for a file it will change, or -1 when it leaves it.
  var ta: int
  var tb: int
  var refused: int
  var lost: int

  pure def wantB(v: int): int = if (v == 3) 0 else v
  def known(x: int): bool = or { x == 0, x == 1 and r1 == 1, x == 2 and r2 == 1, x == 3 and r3 == 1 }
  def only(v: int): bool = and {
    r1 == (if (v == 1) 1 else 0), r2 == (if (v == 2) 1 else 0), r3 == (if (v == 3) 1 else 0) }

  action disk_same = all { a' = a, b' = b, lost' = lost }
  action record_same = all { r1' = r1, r2' = r2, r3' = r3, ready' = ready }
  action plan_same = all { target' = target, ta' = ta, tb' = tb }

  action init = all {
    op' = "init", arg' = 0, a' = 0, b' = 0, r1' = 0, r2' = 0, r3' = 0, ready' = 0,
    phase' = 0, target' = 0, ta' = -1, tb' = -1, refused' = 0, lost' = 0 }

  action start(v: int): bool = {
    val ok = (a == v or known(a)) and (b == wantB(v) or known(b))
    val files = a != v or b != wantB(v)
    all {
      phase == 0,
      op' = "start", arg' = v, disk_same, record_same,
      target' = v,
      ta' = if (ok and a != v) a else -1,
      tb' = if (ok and b != wantB(v)) b else -1,
      refused' = if (ok) 0 else 1,
      phase' = if (not(ok)) 0 else if (files) 1 else if (ready == 1 and only(v)) 0 else 3 } }

  action intent = all {
    phase == 1, op' = "step", arg' = 0, disk_same, plan_same, refused' = 0, phase' = 2,
    r1' = if (target == 1) 1 else r1, r2' = if (target == 2) 1 else r2,
    r3' = if (target == 3) 1 else r3, ready' = 0 }

  action write_a = all {
    phase == 2, ta != -1, op' = "step", arg' = 0, record_same, b' = b,
    target' = target, ta' = -1, tb' = tb,
    // Read again directly before replacing. Finding the wanted content is not a conflict.
    if (a == ta or a == target) all { a' = target, refused' = 0, phase' = 2, lost' = if (a == 9) 1 else lost }
    else all { a' = a, refused' = 1, phase' = 0, lost' = lost } }

  action write_b = all {
    phase == 2, ta == -1, tb != -1, op' = "step", arg' = 0, record_same, a' = a,
    target' = target, ta' = ta, tb' = -1,
    if (b == tb or b == wantB(target)) all { b' = wantB(target), refused' = 0, phase' = 2, lost' = if (b == 9) 1 else lost }
    else all { b' = b, refused' = 1, phase' = 0, lost' = lost } }

  action finish = all {
    or { phase == 3, phase == 2 and ta == -1 and tb == -1 },
    op' = "step", arg' = 0, disk_same, plan_same, refused' = 0, phase' = 0, ready' = 1,
    r1' = if (target == 1) 1 else 0, r2' = if (target == 2) 1 else 0, r3' = if (target == 3) 1 else 0 }

  // The process dies between two steps. A step publishes with one rename.
  action crash = all {
    phase > 0, op' = "crash", arg' = 0, disk_same, record_same, plan_same, refused' = 0, phase' = 0 }

  // The user edits or removes a file at any time.
  action user(file: int, value: int): bool = all {
    op' = if (value == 9) "edit" else "delete", arg' = file, record_same, plan_same, lost' = lost,
    a' = if (file == 1) value else a, b' = if (file == 2) value else b,
    refused' = 0, phase' = phase }

  action step = any {
    nondet v = 1.to(3).oneOf()
    start(v),
    intent, write_a, write_b, finish,
    crash,
    nondet f = Set(1, 2).oneOf()
    nondet x = Set(0, 9).oneOf()
    val now = if (f == 1) a else b
    all { x != now, user(f, x) } }

  // Raven never replaces user content and always recognises its own.
  val safe = lost == 0 and (known(a) or a == 9) and (known(b) or b == 9)
  // Reachability controls: both must be violated.
  val neverReady = ready == 0
  val neverRefused = refused == 0
}
```
