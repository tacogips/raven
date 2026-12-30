# Raven without the link `.raven`

Implementation for base commit `ff5530a` covers the first two steps in Raven:

1. every raven command uses the decided output directory directly;
2. raven gives that directory to every child process and has a command that prints it.

Step 3 removes the link from each project later. Section 11 says what a project must change then.

There is no Rust reference. The reference is the behaviour at the base commit.

Words used below: the **output directory** is the directory that raven's policy decides for one checkout. A **slot** is one of
the project entries `.raven` and `_apalache-out`. A project is **linked** when an entry `.raven` exists (link or directory),
else **unlinked**.

## 1. Verified gap

"Run" means observed with the base binary in a private directory, "read" means taken from the source.

| Gap | Where | Evidence |
| --- | --- | --- |
| Raven decides the directory, then reaches it only through relative `.raven/...` paths | `cli/ir.odin:32`, `cli/quint.odin:43`, `229`, `cli/lean.odin:340`, `429`, `cli/init.odin:30`, `cli/audit.odin:86`, `cli/codegen.odin:430`, `cli/shrink.odin:426`, `cli/renew.odin:114`, `cli/verify.odin:247`, `cli/run_dir_posix.odin:13` | read |
| Every command that writes output first creates both links in the project | 13 calls of `build_paths("prepare")` besides `raven init`, `install` and `self-link`: `cli/ir.odin:180`, `275`, `cli/lean.odin:368`, `428`, `cli/quint.odin:37`, `145`, `225`, `cli/codegen.odin:496`, `cli/shrink.odin:424`, `cli/renew.odin:107`, `cli/verify.odin:239`, `cli/run_dir.odin:18`, `cli/init.odin:58` | read |
| A read-only project cannot be checked: `quint simulate` ends with `Raven output setup failed: [Errno 13] Permission denied` on the link | `link_output`, `cli/build_paths.odin:180` | run |
| `raven lean audit-file` in a project without `.raven` creates a **real** directory `.raven` there. With an explicit policy every later command then refuses it as a conflict | `cli/audit.odin:86` | run |
| A real `_apalache-out` in the project (a direct `quint verify` leaves one) stops commands that never use it, such as `quint simulate` | `cli/build_paths.odin:254` | run |
| Apalache writes `_apalache-out` into the working directory. This is the only reason for the second link | section 2.3 | run |
| Apalache's start script creates `tmp/` in the working directory when `TMPDIR` is unset, which is common on Linux | section 2.3 | run |
| No variable names the directory for children. `RAVEN_RUN_DIR` is the disposable run directory, `RAVEN_BUILD_ROOT` the parent for all checkouts | `cli/run_dir_posix.odin:45`, `cli/build_paths.odin:66` | read |
| `raven home` prints the directory but does not create it, so `-out:"$(raven home)/x"` fails in a fresh checkout | `cli/build_paths.odin:385` | read |
| `raven lean olean`, `bindings`, `build` and `run` accept a file in the output directory only as `.raven/...` | `cli/lean.odin:205`, `335`, `452` | read |
| The embedded support files are used only when a slot exists | `cli/init.odin:104` | read |
| Windows: the path code knows only `/` as a root. The fallback becomes `CWD/C:\Users\...`, a config with `C:\...` is refused | `realpath`, `cli/compat_fs.odin:93`; `path_is_absolute`, `cli/compat_path.odin:57` | read, not run |
| Windows: `realpath` is wrong in every step, not only at the start. It pushes `C:` as a component, uses `\` text from the working directory and from links as one component, cuts `C:/x` to `C:` for `..`, and would join `C:/` and `x` to `C://x` | `cli/compat_fs.odin:98`, `105`, `117`, `122`, `155`; `cli/compat_fs_windows.odin:40`, `46` | read, not run |
| Windows: `same_file` compares device and inode, but `core:os` fills them only when it opened a handle, which it does for links and not for ordinary directories. Two different directories compare equal (0 = 0), a link and its target differ | `cli/compat_fs.odin:78`, `cli/compat_fs_windows.odin:29`; `core/os/stat_windows.odin`, `internal_stat` | read, not run |

Already right and kept: the hash of the resolved checkout path separates two checkouts (`checkout_dir`, `cli/build_paths.odin:29`);
run, trace and scratch directories have random names; published files are renamed into place.

## 2. Decisions

### 2.1 One lookup, absolute paths

A command asks once for the output directory and builds **absolute** paths from it. It passes absolute paths to its tools also in a linked project.
The alternative, "write `.raven` when it exists", keeps more test text but leaves two ways through every command and keeps the link in use. Rejected.

Text for people keeps the short form: where `.raven` exists, a printed path below the output directory is shown as `.raven/...`,
otherwise absolute. So `ITF directory .raven/traces.X (seed 42)`, `log .raven/verify.X/...` and `unused .raven/support/...` stay
as they are for the scripts of existing projects. Arguments and environment variables always hold the absolute path.

### 2.2 Which directory

| Entry `.raven` | Policy | Output directory |
| --- | --- | --- |
| absent | any | the configured destination |
| link to a directory | none explicit | where the link leads |
| link to a directory | explicit | the destination, if it is the same directory; else refused as today |
| real directory | none explicit | that directory |
| real directory | explicit | refused as today |
| anything else | any | refused as today |

Explicit means `RAVEN_BUILD_ROOT` or `build-dir`. The checks on the destination (a link, a file, an ancestor of the checkout, inside a slot) stay.

**Changed on purpose:** `_apalache-out` no longer decides whether a command may run, because raven does not write through it.
`builds prepare`, `builds migrate`, `install` and `self-link` keep judging both slots.

### 2.3 Apalache

Measured with the pinned Quint 0.35.0 and Apalache 0.62.4:

- `quint verify` starts `apalache-mc server --port=N` for both back ends. TLC gets `-metadir` in the system's temporary directory.
- The server writes `./_apalache-out/server/...`. It has no argument that Quint passes on, but it reads the variable `OUT_DIR`
  and then writes `$OUT_DIR/server/...`, also with spaces in the path and with a read-only working directory. Without it a read-only
  directory ends in `Could not find or create directory`.
- With `TMPDIR` unset the start script makes `./tmp`. With `TMPDIR=/tmp` it does not.

So `raven quint verify` runs its child with `OUT_DIR=<output>/_apalache-out`, and with `TMPDIR` set to the system's temporary directory if it is unset or empty.
`OUT_DIR` is a common name (build tools use it), so **only this child** gets it. Do not use the output directory for `TMPDIR`: the script does not quote it, and it can hold spaces.

One exception keeps old local projects migratable: `.raven` is a real directory **and** `_apalache-out` is a usable directory. Then `OUT_DIR` is
the resolved `_apalache-out`. Otherwise both places would fill and `builds migrate` would refuse to merge them (`cli/build_paths.odin:370`).

### 2.4 The variable and the command

`RAVEN_OUTPUT_DIR`: absolute path of the output directory. "Output directory" is the term of the existing help and documentation, and the
form follows `RAVEN_RUN_DIR` and `RAVEN_TRACE_DIR`. `RAVEN_HOME` reads like the installation. `RAVEN_BUILD_DIR` is too close to `RAVEN_BUILD_ROOT`.

- Raven **writes** it and never **reads** it. A task may enter another checkout and start raven there. An inherited value would then make two checkouts share output.
- Every child sees it. After a command prepared its output, the directory exists. A child of a command that prepares nothing
  (`quint check`) gets the name of the place, which may not exist yet. If the lookup fails, the variable is removed: a child never sees a stale value.

`raven home --create` creates the directory if needed and prints it. `raven home` stays read-only.

```sh
out="$(raven home --create)" || exit 1
odin test pkg -out:"$out/pkg-tests"
```

`raven home --create` applies the checks of 2.2; `raven home` only follows the slot, as today. When both succeed they print the same path.

### 2.5 Who creates the link

| Command | Project has `.raven` | Project states the link | Neither |
| --- | --- | --- | --- |
| `raven builds prepare` | as today | creates both links | creates both links |
| `raven builds migrate` | as today | as today | as today |
| `raven init` | as today | creates both links | creates **no** link, only the output directory |
| argument or raven setting that names a slot | as today | creates both links | creates both links |
| every other command | uses it | no link | no link |

- **`raven builds prepare` is the stated choice.** Tasks of existing projects call it and then write `.raven/...` with other tools, also in fresh clones. It stays unchanged. New projects do not call it.
- **A project states the link in its root `.gitignore`.** Many existing projects run only `raven init` in a fresh clone, because `quint-odin/` ignores itself.
  Raven must tell these from new projects by something that is tracked. An untracked link must be ignored, so an existing project has a line for `.raven`, and `raven init` never writes one.
  A line counts when, after removing trailing blanks, one leading `/` or `**/` and one trailing `/`, it is `.raven`. Comments and `!` lines do not count.
  In step 3 the project deletes this line.
- **An argument that names a slot asks for the link.** `raven ir extract-lean pkg -o .raven/G.lean` in a fresh clone works today because the link is made first.
  Without the link the file could not be written, or a real `.raven` directory would appear. This holds for: `-o` and `--native` of `raven ir`; `RAVEN_LEAN_OUT`, `_OLEAN`, `_BIN`, `_BINDINGS`;
  `NEW_FILE` of `quint shrink`; `OUT.json` of `lean audit-file exports`; the directory of `install` and `self-link` (as today). Input operands need no rule: they do not exist without the link.

`raven init --check` judges what raven needs. Raven no longer needs the links, so absent slots are not reported. A `.raven` that exists but is no directory is still `missing .raven`.
Consequence: `init --check` can pass while `init` would still add a link in a project that states it.

### 2.6 Removing the link

`raven builds unlink [--project DIR]` removes the slots that are links. It never touches output. Before removing anything it checks both slots:

- `.raven` absent, or a link that leads to the configured destination. "Leads to" means: same file, or, for a dangling link, the resolved text equals the destination.
- `_apalache-out` absent, or a link that leads to `<destination>/_apalache-out`.
- A real directory is refused: `run raven builds migrate first`. A real `_apalache-out` while `.raven` is absent is left alone, because then it is no raven slot.
- A link to another place is refused, because raven would look elsewhere afterwards and the output would seem lost. The message names both places and
  says to set `RAVEN_BUILD_ROOT` or `build-dir`, or to move the output.

`_apalache-out` goes first, then `.raven`, so an interruption leaves a valid linked project. Each removal prints `removed .raven`. With nothing to do it prints nothing and exits 0.
If `.gitignore` states the link, it adds `note: .gitignore names .raven; raven init makes the link again`.

### 2.7 Project root for embedded support files

`support_path` today asks "does a slot exist?". New: a directory is a prepared project root when a slot exists, **or** `quint-odin/.raven-support` is a file, **or** the output directory of this checkout exists.
The third is what a slot meant before: raven has prepared output here. The rule is evaluated before the command creates anything, so a command in a subdirectory or an unrelated directory still fails and creates nothing (cases W02, W03 and I18).

## 3. User journey

New project:

```text
$ raven init
created quint-odin/.gitignore
...
raven init: 6 changes
$ raven quint test && raven lean run
$ git status --short        # only the project's own files
```

`.raven` and `_apalache-out` do not appear. Existing project: nothing changes, neither with a link nor in a fresh clone whose task runs `raven builds prepare`, or `raven init` with `.raven` in `.gitignore`.

Later, per project (step 3): replace `.raven/` in tasks, delete two lines of `.gitignore`, run `raven builds unlink`.

## 4. Invariants

1. **Project untouched.** No command creates, changes or removes an entry in the project except files the user named or asked for, and the links in the cases of 2.5. With a read-only project every command whose result lies outside it works.
2. **One directory.** All output of a command goes below the directory of 2.2. Paths in argument arrays and variables are absolute.
3. **Same place.** Where a slot `.raven` exists, the output is where it leads, and `.raven/X` as an argument is the same file as before.
4. **Separation.** The directory depends on the resolved checkout path. No inherited `RAVEN_OUTPUT_DIR` or `RAVEN_RUN_DIR` moves output to another checkout.
5. **Children know.** Every child has the right `RAVEN_OUTPUT_DIR` or none.
6. **Refuse before writing.** A conflict of 2.2 is reported before any tool starts and before anything is created.
7. **Concurrency as today.** Creating the directory accepts a concurrent creator, then requires a real directory. Run and trace directories keep their identity checks, including "`.raven` was replaced during the run" in linked projects.
8. **Unlink never deletes output** and removes nothing if it refuses.

Known limit, unchanged: a checkout copied together with its `.raven` link shares the output of the original unless a policy is explicit. Raven cannot tell this from a moved project. Unlinked projects do not have this problem.

## 5. Packages and API

All code stays in `package main` in `cli/`. It needs the policy, the error type and the spawn helpers there, and nobody else imports it. `support` and `formal` do not change: `publish_tree(parent, ...)` already takes the parent directory. No new import.

### `cli/output.odin` (new)

```odin
// The decided output directory of one checkout. All strings live in the command arena.
Output :: struct {
	dir:      string,     // absolute, links resolved
	apalache: string,     // OUT_DIR of Apalache's server
	linked:   bool,       // the project has an entry .raven
	slot:     Entry_Stat, // identity of that entry; zero value when not linked
}

OUTPUT_ENV :: "RAVEN_OUTPUT_DIR"

// Read-only. Follows .raven and does not compare it with the policy: raven home.
find_output :: proc(x: ^Attempt, project: string) -> (out: Output, ok: bool)

// Read-only. Also refuses what 2.2 refuses. root is the build root of a test; "" asks the policy.
check_output :: proc(x: ^Attempt, project: string, root := "") -> (out: Output, ok: bool)

// Creates out.dir with its parents. An existing real directory is success, anything else a conflict.
create_output :: proc(x: ^Attempt, fs: Fs_Ops, out: Output) -> bool

// For commands: check, create, remember for this process and set RAVEN_OUTPUT_DIR. code is non-zero after a reported failure.
use_output :: proc() -> (out: Output, code: int)

// For lean audit-file alone, which never compared .raven with the policy: find and create. Not remembered.
follow_output :: proc() -> (out: Output, err: Text_Error)

// Before the first child of a command that did not call use_output. At most once per process.
export_output :: proc()

// path as people read it: .raven/... when linked and below out.dir.
shown_path :: proc(out: Output, path: string) -> string

// Whether path has a component .raven or _apalache-out whose parent is the working directory.
names_slot :: proc(path: string) -> bool

// Makes both links when a path names a slot that is absent. Empty paths are ignored.
link_for_operands :: proc(paths: ..string) -> int

// Whether the text of a .gitignore states the link (2.5).
states_link :: proc(gitignore: string) -> bool

unlink_slots :: proc(x: ^Attempt, fs: Fs_Ops, project: string) -> (removed: []string, ok: bool)
```

The remembered value is a package variable like `tool_tree_dir`. It must live until the process ends, and `context.allocator` does not promise that:
`cmd_codegen` (`cli/codegen.odin:461`) swaps the `backing` **inside** the shared `Fatal_Allocator` for each manifest. Everything allocated there, also through a saved copy of `context.allocator`, dies with that manifest, and the second manifest would read freed memory.
Therefore `main` stores the arena's own allocator, `command_arena: mem.Allocator = virtual.arena_allocator(&arena)`, before `dispatch`. `use_output` and `export_output` clone what they keep with it and check the error (`out_of_memory()` on failure).
Unit tests run without `main`: when `command_arena.procedure` is nil, use `context.allocator`. `// lifetime:` owned by the arena in `main`, which is destroyed after `dispatch` returned. `os.set_env` keeps its own copy. Test D13 runs two manifests.

### `cli/build_paths.odin`

`active_home` becomes a call of `find_output`. The part of `prepare_paths` that judges `.raven` and the destination moves into one procedure used by `prepare_paths` and `check_output`, so both give the same messages. `prepare_paths` keeps its order of checks and writes; the recorded path cases prove that.
New actions `create` (for `raven home --create`) and `unlink`.

### `cli/compat_path.odin`, `cli/compat_fs.odin` (Windows branch)

```odin
// Length of the root of a normalized path: "/" 1, "//" 2, on Windows also "C:/" 3; 0 for a relative path.
path_root :: proc(p: string, windows := ODIN_OS == .Windows) -> int
```

`py_path`, `path_parent`, `path_is_absolute`, `path_join` and `realpath` take the same defaulted `windows` parameter. It lets the tests run the Windows rules on the development machine.
With `windows = false` every result is unchanged.

```odin
// Windows: "\" becomes "/", and "\\?\" goes away in front of a drive root only. Else text as it is.
native_path :: proc(text: string, windows := ODIN_OS == .Windows) -> string

// Where resolving text starts and what is left to walk. base is the absolute directory for a text without its own start.
// ok = false: a network path or a drive-relative path.
path_start :: proc(text, base: string, windows := ODIN_OS == .Windows) -> (start, rest: string, ok: bool)

// path with one component added. "" and "." change nothing, ".." is path_parent.
path_step :: proc(path, name: string, windows := ODIN_OS == .Windows) -> string
```

Lexical rules on Windows:

- `py_path` applies `native_path`, keeps `text[:path_root]` and normalizes the rest. `path_join` applies `native_path` to `b`; a `b` with a root replaces `a`.
- `path_parent`: no `/` gives `.`; a path that is only its root gives itself; else cut at the last `/`, but never into the root. So the parent of `C:/x` and of `C:/` is `C:/`.
- `path_is_absolute` is true only for a drive root. `/x` depends on the current drive, so a `build-dir` like that is refused.

`path_start` takes text and base after `native_path`:

| Text | Start | Rest |
| --- | --- | --- |
| not Windows, begins with `/` | `/`, also for `//x`, as today | without the root |
| not Windows, relative | base | all |
| `C:/x` | `C:/` | `x` |
| `/x` on Windows | the drive root of base | `x` |
| relative on Windows | base | all |
| `//server/share`, `//?/UNC/...`, `C:x`, `C:`, or a base without a drive root | `ok = false` | |

`realpath` uses these procedures in every step, on all systems:

1. The start is `path_start(native_path(filename), base)`. The base is `native_path(current_directory(x))`. Ask for it only when the text needs one: an absolute path must resolve also when the working directory is gone, as today.
2. `push` gets `rest`, never the whole text. So no root and no drive becomes a component.
3. `..` and the join are `path_step`. It adds `/` only when `path` does not end with one.
4. A link target is `path_start(native_path(target), path)`: `path` is the directory that holds the link. An absolute target starts at its own root, `\x` at the drive root of `path`.
5. `ok = false` raises `ValueError`: `network and drive-relative paths are not supported: ` and the text. It is raised also when `strict` is false. A wrong start would send output to another place without a message.

The loop handling, the error of each step and the order of system calls do not change.

`same_file` keeps the comparison of device and inode. If an inode is 0, the system did not tell, and it compares `realpath(a, strict)` with `realpath(b, strict)` instead. That never happens on POSIX file systems used here.
Without this, on Windows `builds unlink` would refuse the right link, and two different real directories would count as the same.
`Trace_Owner` already treats inode 0 as "not owned" and keeps the traces. This stays, also for the new `lstat(out.dir)`: cleanup never removes what it cannot identify.

Network paths are not supported: they are refused with the message above. Today they fail later or lead to a wrong place, because the fallback directory is already wrong.

### Command line

```text
raven home [--create] [--project DIR]     options in any order, each at most once
raven builds unlink [--project DIR]
```

Other arguments: exit 2 with the present messages; `BUILDS_ACTIONS` also names `unlink`. Failures: exit 1, `Raven output setup failed: ...`.

## 6. Changes per command

| File | Change |
| --- | --- |
| `cli/util.odin` `run`, `run_capture`; `cli/spawn_posix.odin`, `cli/spawn_windows.odin` `run_captured` | call `export_output()` first. If the caller of `run_captured` passes `env`, it was built by `env_with`; call `export_output()` in `env_with` too |
| `cli/ir.odin` | `IR_WORKER`, `IR_STAMP` become names in the output directory. `ensure_ir_worker(force, root) -> (worker: string, code: int)`: look with `find_output`; a fresh worker there is used without any preparation, as today; else `use_output`. `cmd_ir` starts `worker`. Line 275: `link_for_operands(parsed.output, native prefix)` instead of prepare |
| `cli/quint.odin` | runner, `runner.*`, `traces.*` and `RAVEN_RUNNER_BIN` below `out.dir`. `ITF directory` prints `shown_path`. `verify` passes the variables of 2.3 through `extra_env` |
| `cli/quint.odin` `Trace_Owner` | `trace_owner(out, dir)`: `parent` is `lstat(out.dir)` and must be a directory; `placement` is `lstat(".raven")` when `out.linked`, else empty. The comparison before cleanup stays. An unlinked project ignores a `.raven` that appears later |
| `cli/run_dir.odin`, `cli/run_dir_posix.odin` | open `out.dir` with `NOFOLLOW`; `finish_run` opens the same absolute path again and compares device and inode; it compares the slot only when `out.linked`. `managed_run_root` uses `find_output` |
| `cli/lean.odin` | defaults `<output>/olean` and `<output>`. A file whose resolved path lies in the output directory and not in the managed run: for `olean` the default source root is `out.dir`; for `bindings`, `build` and `run` the module is the path relative to `out.dir`, and the `-c` call gets `--root=<out.dir>`. This covers `.raven/X.lean` and the absolute path alike and replaces both prefix tests. `prove` and `audit` keep `.` as the root of imports. `link_for_operands` for the four settings, after the checks that end with exit 2 and before the first `mkdir_p` |
| `cli/audit.odin` | `<output>/audit`: the remembered output if there is one, else `follow_output` |
| `cli/codegen.odin`, `cli/shrink.odin`, `cli/renew.odin` | scratch below `out.dir`. The order of checks stays: a missing spec or trace is reported before anything is prepared |
| `cli/verify.odin` | run directory below `out.dir`; `FAIL`, `failed` and `log` lines use `shown_path`; no link is made |
| `cli/init.odin` | tool tree below `<output>/support`; rules 2.5 and 2.7; `missing_storage` as in 2.5 |
| `cli/main.odin` | the two command line forms, help texts; `prepare_managed_directory` is not changed |
| messages `cannot create ... under .raven` | name `shown_path(out, out.dir)`, which is `.raven` in a linked project |

## 7. Ownership and failure

| Case | Result |
| --- | --- |
| Output cannot be created (permission, file in the way) | exit 1, `Raven output setup failed: ...`, no tool started |
| Home directory unknown, invalid config | exit 1 for commands that need output; commands that need none run, and their children do not get the variable |
| Output directory replaced during a run | the run ends with exit 1 and keeps its files, as today |
| Output removed between two commands | the next command creates it again; the worker and the tool tree are caches and are rebuilt |
| `unlink` fails at the second link | exit 1 with the system's message; `.raven` still leads to the output |
| A slot changes between check and `unlink(2)` | `unlink(2)` does not remove a directory. On Windows check the kind again directly before the call, because the call there also removes empty directories |
| Allocation failure | the command allocator ends the process (as today); only the output directory may already exist |

No threads, no new handles beyond the two of `run_in_private_directory`. The safety rules apply to `use_output` (one owner, stated lifetime) and to checked `os.set_env`: a failure to set the variable ends the command with exit 1.

## 8. Lean and Quint

No new model or proof. The state is one idempotent `mkdir`, which has no intermediate state, and two removals whose only intermediate state (`.raven` alone) is an existing valid layout and has its own test. There is no arithmetic. The directory name is a hash that the tests compute independently.
The existing models (`init_publish`, `verify_schedule`) do not mention links and stay valid.

## 9. Tests

### 9.1 `tests/direct_output.py` (new)

Standard library, conventions of `tests/init_run.py`: drop all `RAVEN_*`, private `HOME` and `XDG_CONFIG_HOME`, `QUINT_HOME` set to the real Quint cache, real tools resolved first, a time limit for each child, at most two workers, one line per case. Every project path has a space and is entered through a link to its parent; the build root has a space and is itself reached through a link.
The scratch parent comes from `bin/raven home --create`. The fixture resolves Java with `mise which java` so the local checker uses the configured JDK.

The expected directory never comes from raven: `realpath(root) / (slug(name) + "-" + sha256(realpath(project))[:16])` with `hashlib`, as in `tests/build_paths.py`. The snapshot helper lists every entry with type, content hash, mode and link text, without following links.

| Case | Checks |
| --- | --- |
| D1 read-only project | An unlinked project (after `raven init`) made read-only at every level. `quint check`, `simulate`, `test`, `replay`, `verify --backend tlc`, `check-codegen`; `ir check`, `check-quint`; `lean prove`, `audit`, `run`; `verify .`; `builds run` succeed. The snapshot is unchanged. The output directory holds `raven-ir`, `olean`, `audit`, `_apalache-out/server` |
| D2 no link in a writable project | the same commands plus `ir extract-quint -o new.qnt`: exactly `new.qnt` is added |
| D3 Apalache | `quint verify` with `TMPDIR` unset and `OUT_DIR=/nowhere` inherited: neither `_apalache-out` nor `tmp` in the project; a fake `quint` records `OUT_DIR`; a fake `odin` in the same project sees the inherited value |
| D4 the variable | children of `builds run`, the runner of `quint test`, the program after `--after-replay` and a fake `quint` of `quint check` record it. The caller sets it to another existing directory: the child sees the computed one, and that other directory stays empty. With `.raven` as a dangling link `quint check` still runs, and its child has no such variable |
| D5 two checkouts | two projects of the same name in different parents, one started from a child of the other's `builds run`: different directories, each with its own files only. Two linked git worktrees likewise |
| D6 `home --create` | creates and prints the computed path; twice gives the same; `home` alone creates nothing; both agree in the layouts absent, link, local; exit 1 in every refused row of 2.2; usage errors exit 2 |
| D7 old project | `raven` of the base commit, built once from `git archive` after its `mise.toml` is removed from the unpacked copy, prepares a project, runs `quint test` with `RAVEN_QUINT_KEEP_ALL=1` and builds the worker. The new binary uses the same directory and prints `ITF directory .raven/traces.`. With the same IR sources it reuses the worker (same inode and time). Selecting the updated embedded sources rebuilds the worker once and the extraction records the updated relative source label. The new binary accepts `-o .raven/G.lean`, checks freshness and then compiles `lean olean .raven/G.lean` at the computed path. Links and their text are unchanged. In a shallow clone the case reports a skip. |
| D8 local `.raven` directory | without explicit policy output goes there; with a real `_apalache-out` beside it `OUT_DIR` is that directory, and `builds migrate` succeeds afterwards |
| D9 operands | unlinked: `ir extract-lean -o .raven/G.lean` and `RAVEN_LEAN_OUT=.raven/x` make both links and the file, never a real `.raven`. `lean olean` and `lean bindings` accept `<output>/Gen.lean` |
| D10 who links | `init` in an empty project makes no slot; with `.gitignore` lines `.raven`, `/.raven/` or `**/.raven` it makes both; with `#.raven`, `!.raven` or `.ravenous` none; `init --check` passes without slots; `builds prepare` makes both |
| D11 unlink | the output snapshot is identical before and after; afterwards `home` prints the same path and D1's `quint test` runs; again: exit 0, no text. Refused with nothing removed: real directory, link elsewhere, good `.raven` with a foreign `_apalache-out`. A dangling link to the destination is removed. `.raven` alone (interrupted) works and can be unlinked |
| D12 concurrency | in a fresh unlinked project eight `builds run` and two `quint test` at once: all succeed, all directories differ, none is left, no slot appears |
| D13 two manifests | `quint check-codegen A B` with a fake `quint`: both scratch paths lie in the computed directory |
| D14 wrong directory | `ir check` in a subdirectory and in an unrelated directory fails with `project root` and creates nothing, neither there nor in the build root |
| D15 stale `_apalache-out` | a real one with a file in it in an unlinked project: commands run, the file is unchanged |

The unpacked base tree has its own `mise.toml`, which nobody trusted, and the test uses a private `HOME`. When a mise shim named `clang` comes before the system compiler in `PATH`, the link step of `odin build` runs that shim in this tree and mise refuses the configuration. `odin check` does not link, so it passes. Removing the file from the private copy makes D7 independent of the order of `PATH`; `step1_binary` in `tests/init_run.py` does the same. Do not trust the copy and do not change the user's mise settings.

The real-tool part of D1, D2, D3 and D7 shares projects where the checks allow it. Aim for about one minute per task line; report the measured time.

### 9.2 Mutation controls

`--mutants` builds `cli` with `-o:none` from a copy with one edit (method of `cli_mutant` in `tests/init_run.py`), at most two builds at once. First the unchanged copy must pass the named cases. Each mutant must fail in the named case for the named reason.

| Mutant | Edit | Rejected by |
| --- | --- | --- |
| X1 | `find_output` and `check_output` return `<project>/.raven` when the slot is absent | D2: an entry `.raven` |
| X2 | `OUT_DIR` is not passed | D3: an entry `_apalache-out` |
| X3 | `TMPDIR` is not set | D3: an entry `tmp` |
| X4 | `use_output` trusts an inherited `RAVEN_OUTPUT_DIR` | D4: the foreign directory is not empty |
| X5 | the digest covers the checkout's name only | D5: same directory |
| X6 | `unlink` skips the comparison with the destination | D11: a link to another place was removed |
| X7 | `init` always links | D10: a slot in the empty project |

### 9.3 Unit tests, `cli/output_test.odin` (new)

- `test_output_layouts`: the rows of 2.2 through `check_output(root = ...)`, with a literal expected result for each.
- `test_output_directory_replaced`: `Fs_Ops.mkdir` answers "exists" while a link, then a file, is there: conflict.
- `test_unlink_second_failure`: `Fs_Ops.unlink` fails for `.raven`: `_apalache-out` is gone, `.raven` still leads to the output.
- `test_states_link`: the lines of D10, CRLF, trailing blanks, no final newline, empty text.
- `test_windows_paths`: `windows = true` with literals: `C:\Users\u` and `.builds/raven` give `C:/Users/u/.builds/raven`; the parent of `C:/x` is `C:/`, of `C:/` itself; `C:/x` is absolute, `x` and `C:x` are not; `\\?\C:\x` is `C:/x`; `C:\` joined with `x` is `C:/x`. The same inputs with `windows = false` keep today's results.
- `test_windows_realpath`: a loop over `path_start` and `path_step` as in `realpath`, with `windows = true` and literal results:

  | Text | Base | Result |
  | --- | --- | --- |
  | `C:\Users\u` | `D:\w` | `C:/Users/u` |
  | `C:\Users\..\..\x` | `D:\w` | `C:/x` |
  | `C:\` | `D:\w` | `C:/` |
  | `..\..\..` | `C:\a\b` | `C:/` |
  | `x\y` | `C:\` | `C:/x/y` |
  | `x` | `C:\a b` | `C:/a b/x` |
  | `.` | `\\?\C:\a` | `C:/a` |
  | `\x` | `D:\w\z` | `D:/x` |
  | `\\?\C:\x` | `D:\w` | `C:/x` |
  | `C:x`, `C:`, `\\server\share\x`, `\\?\UNC\server\share` | `C:\w` | refused |
  | `x` | `\\server\share` | refused |

  Then `realpath` itself with `windows = true` and `strict = false`: `C:\absent\..\other\x` gives `C:/other/x`, and `\\server\share` and `C:x` give `ValueError`. This proves that `realpath` uses the procedures; the drive does not exist on the test machine, so every step takes the "missing" branch.
  With `windows = false`: `//x/../y` gives `/y`. `test_realpath` must pass unchanged; it covers links, loops and `strict`.
- `test_same_file_without_identity`: move the decision into `same_identity(first, second: Entry_Stat) -> (same, known: bool)`. Two values with inode 0, and one with and one without, are not known; equal and different real identities are known.

The link targets and the working directory of a real Windows system stay untested.

`odin check` for `linux_amd64` and `windows_amd64` passes at the base commit. These targets are checked and read, **not run**; say so in the report.

### 9.4 Existing tests that change

Rule: a test of an old layout keeps its assertions and gets that layout by `raven builds prepare` where it relied on the implicit link. Only the spelling in argument arrays changes from `.raven/` to the absolute path. Compare it by replacing the independently resolved output path with `.raven`.

| File | Change |
| --- | --- |
| `tests/cli/main.odin` | fixtures run `builds prepare`; expected `-out:`, `--out-itf`, `RAVEN_RUNNER_BIN` and probe paths absolute. The usage test keeps "does not create `.raven`". Builds help lists `unlink`, and all six usage errors expect the full action list `path, prepare, migrate, unlink or run` |
| `tests/placement_cli.py` | Commands other than `install`, `self-link` and `prepare`: the conflict comes from a real `.raven` under the explicit policy instead of `_apalache-out`; "blocked before any write" stays. `test_raw_verify_prepares_and_forwards`, `test_standalone_verify_...` and `test_verify_reports_...` check `OUT_DIR` and that no slot appears |
| `tests/builds_run_edges.py`, `tests/retention_faults.py`, `tests/trace_consumer.py`, `tests/runner_isolation.py` | `builds prepare` first; the child environment also has `RAVEN_OUTPUT_DIR`; the cases "link replaced during the run" stay |
| `tests/runner_isolation_matrix.py`, `tests/simulate_managed.py`, `tests/lean_run.py`, `tests/retention_external.py` | spelling only |
| `tests/builds_help.py` | the help names `builds unlink` and `home --create` |
| `tests/init_run.py` | a fresh `init` prints 6 changes and no slot lines; I2 has no `missing` slot lines; output is looked up with the hash formula. I12, I21 and layouts A to C keep the link. I20 probes `home --create --project .` and `builds unlink`. The command inventory reads only the command-level cases of each dispatch switch |
| `tests/project_verify.py` | `leftovers`, `logs` and the pattern in P9 use the computed directory. P11 loads the recorded calls with the same output path normalization as the adversarial CLI suite |
| `tests/native_helpers/` | new allowed difference N9: scratch paths are absolute, and output goes to the decided directory. Shrink messages and the two "is a file" audit cases get it. Audit cases without a `.raven` get `folder("p/.raven")` in their setup, or N9. **Do not** change recorded results by hand: recording runs the programs of the base in `run.py`. All `paths/*` cases must pass unchanged |
| `tests/port_regression.py` | the audit scratch and shrink leftovers are looked up in the computed directory |
| `tests/adversarial/cli/run.py` | the live logs and the records loaded from `expected.json` both map `<T>/.raven/` to `.raven/` before comparing calls, and give the C-generation argument `--root=<T>/.raven` the same spelling as `--root=.raven` |

### 9.5 The task

Add to `mise.toml` and add `"test:direct-output"` to `[tasks.test] depends`:

```toml
[tasks."test:direct-output"]
depends = ["build:cli"]
description = "Direct output, linked layouts, child environment, and mutation controls"
run = [
  "odin check cli -vet",
  "odin check cli -target:linux_amd64",
  "odin check cli -target:windows_amd64",
  'out="$(bin/raven home --create)" && odin test cli -o:none -keep-executable -out:"$out/direct-output-unit" -define:ODIN_TEST_TRACK_MEMORY=false -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -- -tests:main.test_output_layouts,main.test_output_directory_replaced,main.test_unlink_second_failure,main.test_states_link,main.test_windows_paths,main.test_windows_realpath,main.test_same_file_without_identity,main.test_realpath',
  "python -I -B tests/direct_output.py",
  "python -I -B tests/direct_output.py --mutants",
]
```

`ODIN_TEST_TRACK_MEMORY=false` matches the other tests of `cli`: the command arena is never freed piece by piece.

### 9.6 Implemented verification

Gate attempt 1 failed in the CLI harness because six usage assertions omitted
`unlink`, and in D7 because the compiler launcher encountered the archived
base tree's untrusted `mise.toml`. The focused reruns passed all 530 CLI harness
checks and D7's base-binary compatibility checks.

The final macOS run of `mise run --jobs 2 test:direct-output` exited 0 after
1357.28 seconds. All eight selected CLI unit tests and all 15 acceptance cases
passed. Acceptance took 1221.6 seconds, including D7 and the read-only TLC check
using the cached Apalache distribution. The unchanged mutation baseline passed
its selected cases, and X1–X7 were rejected for their expected reasons in 121.8 seconds.

The complete default init and project verification runs found one failure each.
I20 and P11 passed their focused reruns after the command inventory and golden
normalization fixes. All 172 adversarial CLI comparison checks passed after
restoring the proof-only Lean invocation and keeping the absolute C-generation root.
The Odin safety checker reported zero findings.

Linux and Windows passed `odin check` and were not run. The existing POSIX path
golden cases, focused audit and shrink comparisons, and all 55 CLI unit tests
passed on macOS. The independent gate rerun and the per-project work in
section 11 remain open.

## 10. Files

Add: `cli/output.odin`, `cli/output_test.odin`, `tests/direct_output.py`.

Change: the files of sections 5, 6 and 9.4; `mise.toml`; `README.md` (storage section, table of variables, `home --create`, `unlink`); `cli/raven-builds.md` and its three copies `.agents`, `.claude`, `.codex` `/skills/raven-builds/SKILL.md`, byte-identical;
`.agents/skills/odin-package-design/SKILL.md` and `scripts/deps.py`; notes in `docs/migration/raven-init.md` (2.2, 3, 5), `raven-verify.md` (invariant 5) and `raven-native.md` (N9) that point here.

`deps.py` now demands the link (`active.is_symlink()`), so it would stop working in an unlinked project. New: `work = query("home", "--create")`, which refuses conflicts itself; the comparisons of the link go. Without any raven it uses the system's temporary directory instead of creating a real `.raven`.

This repository itself stays linked: its tasks and tests write `.raven/...` and call `builds:prepare`. That is its own step 3.

## 11. What a project changes in step 3

Nothing has to change now. To drop the link later:

1. Tasks and scripts: replace `.raven/X` as an output path by `"$out/X"` with `out="$(raven home --create)"`, or by `"$RAVEN_OUTPUT_DIR/X"` in anything started by raven. Quote it: the path can hold spaces.
   Disposable files belong in `raven builds run -- ...` and `RAVEN_RUN_DIR`.
2. A task that starts `quint verify` itself: use `raven quint verify`, or set `OUT_DIR="$out/_apalache-out"`.
3. Remove `raven builds prepare` from tasks. Tasks that relied on the implicit link of another raven command need step 1 or an explicit `raven builds prepare`. This is the one point where a fresh clone behaves differently **today**.
4. A project that builds its own `.raven/raven` moves the binary to an ignored `bin/`.
5. A task that changes `HOME`: an unlinked project has no link that pins the place. Set `RAVEN_BUILD_ROOT`, or read `RAVEN_OUTPUT_DIR` before the change.
6. Parsers of `ITF directory`, `log` and `Retained verification output` lines must accept an absolute path with spaces.
7. Delete the lines `.raven` and `_apalache-out` from `.gitignore`.
8. With a real `.raven` directory run `raven builds migrate` first. Then `raven builds unlink` once in each checkout.

## 12. Instructions

After each edit run the type check of the workflow. Build only for the tests named here.

1. `cli/compat_path.odin`, `cli/compat_fs.odin`: `path_root`, `native_path`, `path_start`, `path_step`, `realpath` and `same_file` by section 5. Write `test_windows_paths`, `test_windows_realpath` and `test_same_file_without_identity` first. The recorded `paths/*` cases must not change.
2. `cli/build_paths.odin`: move the check of `.raven` and the destination out of `prepare_paths` without changing the order. Run the unit tests of `cli` and `python -I -B tests/native_helpers/run.py`.
3. `cli/output.odin`: the API of section 5 with `lifetime` comments, and `command_arena` in `main`. `active_home` calls `find_output`. Write the other unit tests.
4. `cli/main.odin`, `build_paths`: `home --create`, `builds unlink`, help texts. `home` rejects a repeated option.
5. `export_output` in `run`, `run_capture`, `run_captured` (both platforms) and `env_with`. It must not start a process and must not fail a command.
6. Convert `run_dir*`, then `quint` with `Trace_Owner` and the variables of 2.3, then `shrink`, `codegen`, `audit`, `ir`, `lean`, `renew`, `verify`. After each file run the existing test of that command.
7. `cli/init.odin`: tool tree, `support_path` (2.7), `missing_storage`, `states_link`, no link for new projects.
8. `link_for_operands` at the places of 2.5. Call it after all usage checks: a command that exits 2 creates nothing.
9. Search `cli/*.odin` for `".raven` and `build_paths("prepare")`. What may remain: the slot code in `build_paths.odin`, `build_migrate.odin`, `output.odin`, `prepare_managed_directory`, the scanners in `verify_sources.odin`, temporary names such as `.raven-new.`, `init` for linked projects, `link_for_operands`, and help texts. List the rest in the report.
10. `tests/direct_output.py` with cases and mutants, the task, the `depends` entry.
11. The existing tests by 9.4. Never weaken an assertion about a conflict, a cleanup or an identity. If one seems to need it, stop and report.
12. `deps.py`, the skills, README and the notes. No machine path or user name in a tracked file.
13. Run, at most two builds at once: `test:direct-output`, `verify:packages`, `test:cli`, `test:helpers`, `test:lean`, `test:quint`, `verify:init`, `test:project-verify`, `test:native-helpers`, `python tests/build_paths.py`, `python tests/adversarial/cli/run.py`, and the safety check of the workflow. Report each exit status, and that Linux and Windows were checked but not run.

## 13. Left open

- Step 3 in every project, this repository included.
- Network paths (refused, section 5) and case differences on Windows, the drive letter included; `builds run`, `builds migrate` and project mode of `verify` stay POSIX only.
- The shared names `<output>/replay` and `<output>/raven.c` of the default commands are as shared as today.
- A copied checkout with its old link (section 4). `raven builds unlink` refuses such a link and names both places; the project then removes it by hand.
- Removing `RAVEN_PREPARE_CALLBACK` and old tool trees.

## Gekko gaps

None. This slice has no user interface and no platform code beyond file system calls.
