# One built Raven for all checkouts

Base e0851f1. New: `support/build_raven.py`, `cli/keep_self.odin`. The store rules in `reuse/` do not change.

## 1. Gap (verified 2027-01-01)

- Each project compiles `vendor/raven/cli` into its own `bin/`. The reuse is only inside one checkout: gekko `scripts/build_once.py` (stamp beside `bin/raven`), bukko `scripts/publish.py`; ten small projects have a bare `odin build vendor/raven/cli -o:none`.
- `raven builds odin` cannot help: it needs a built raven, its store is per checkout (`cli/builds_odin.odin:305`, `out.dir/program-store`), and its key holds the project path (`cli/builds_odin_inputs.odin:227`).
- `raven verify` already shares passes below `<build root>/shared/<project id>/v1` (`cli/verify_shared.odin:46`). That is the place to follow.
- `raven install DIR` (`cli/main.odin:130`) renames the program into `DIR` in a child process and links the aliases after that. A child that outlives its caller can rename too late, so the script does not use it. `raven self-link` without an argument (`:114`) links the aliases beside the running binary; that is used in a private directory (tried: relative links, 0.7 s with the first start of a new file).

Measured, load 23, `-o:size`, two copies of the source tree in directories of different depth:

| | CPU s | wall s | SHA-256 of the output |
| --- | --- | --- | --- |
| copy a | 39.1 | 168 | `2f83b1df...` |
| copy b | 39.9 | 291 | `2f83b1df...`, the same |

With `-path-prefix-map:<source>=raven` the output is bit-identical and names no checkout path, so a binary from one checkout is right for every other one. Size 11.8 MB. Cost of the key inputs, each once: `odin version` 24 ms, `odin root` 24 ms, `clang --version` 110 ms, `xcrun` 25 ms, stat of `base` and `core` (1749 files) 23 ms, hash of the source directories (205 files, 2.6 MB) 44 ms.

## 2. User journey

`mise run build:raven` in a project runs `python3 -B scripts/build_raven.py`.
1. First checkout with this pin: compiles (about 38 CPU s), installs `bin/raven`, keeps a copy in the store.
2. Next new checkout, also of another project with the same pin: nothing compiles. stderr: `build_raven: reused KEY12`.
3. Two at the same time: the second prints `build_raven: waiting for another checkout that builds this Raven` and then reuses. If the first dies, the second compiles.
4. Nothing changed: no output, `bin/raven` is not touched.
5. A store that cannot be used never stops the build. One line `build_raven: not shared: REASON`, exit 0, `bin/raven` is installed.

A project adopts it once with `raven init --build-script`. After that each `raven init` keeps the file equal and `raven init --check` reports a stale one.

## 3. Invariants

- I1 `bin/raven` is replaced only by rename, with a complete program that was built from, or stored under, the key of this source tree, compiler, target, flags and toolchain. On both paths, hit and compilation, the inputs are compared once more when everything else is prepared, directly before the first change in `bin/`. If they differ, the run does not install that program. A change after this comparison is a change after the run: the stamp names the old key, so the next run sees it.
- I2 The bytes that are installed from the store are the bytes that matched the digest in its record. They are read once, under a shared lock.
- I3 A build is stored only if (a) the snapshot taken again after the compilation is the same, and (b) every file that the compiler reports is in the key.
- I4 One key has one compiler at a time. The lock is a `flock`, so it ends with its process.
- I5 Only the Odin code of `reuse` writes, evicts or cleans the store, and only in the directory that it derives from the build policy itself. Python reads, locks, and touches the time of a program.
- I6 `bin/raven` is a copy, not a link. Eviction, or deleting the store, cannot break a checkout or a running raven.
- I7 A failure of the store is a note. A failure of the compiler or of the installation is the exit status, and the old `bin/raven` stays: its rename is the last step that can fail.
- I8 Only the process that holds the checkout lock changes `bin/`. Its children write only into their private directory, so a child that outlives it cannot change `bin/raven`.

## 4. Key

SHA-256 of a JSON list, in this order:
1. `"raven-binary 1"`, `platform.system()`, `platform.machine()`.
2. Flags: `["-o:size", "-path-prefix-map"]` (without the path). They are constants; no option changes them.
3. Compiler: `shutil.which(RAVEN_TOOL_ODIN or "odin")`, made absolute, the order of `find_tool` (`cli/util.odin:59`). Exactly this path is hashed, asked and run. Its real path and SHA-256; its `version` and `root` output; real path and SHA-256 of `<root>/odin` if that exists (5 MB, 4 ms). Both are needed: two wrappers with other flags give the same `version` and `root` (tried). Relative path, size and `mtime_ns` of every file in `<root>/base` and `<root>/core`, sorted.
4. Toolchain: `ODIN_CLANG_PATH` or `clang` from PATH: real path, size, `mtime_ns`, `--version` output. On Darwin also `xcrun --show-sdk-path`, its real path and the SHA-256 of `SDKSettings.json` in it.
5. Environment, sorted: `ODIN_ROOT`, `ODIN_CLANG_PATH`, `ODIN_LLD_PATH`, `ODIN_NASM_PATH`, the names of `compile_env_name` (`cli/builds_odin_inputs.odin:19`), and the prefixes `CLANG_`, `LLVM_`, `DYLD_`, `LD_`.
6. Sources: relative path and SHA-256 of every file below `cli formal ir lean-odin quint-odin reuse support tests/parity_native/spec`, sorted. Left out: `cli/raven-boot` and `__pycache__`. A stray `.DS_Store` stays in: `#load_directory` embeds it, so it is an input.

Content and not git is the input: a dirty file, a new file or an exported tree has its own key. The directory list can become too short when Raven imports a new directory. I3(b) then stops sharing with a message, and T1 fails in Raven's own gate.
The subprocesses run at the same time. If one fails, the key is unknown: note, build for itself, no stamp.
A *snapshot* is the key and, outside the key, device, inode, size, `mtime_ns` and `ctime_ns` of each source file. It also finds a source that was changed and changed back during the compilation. Listing and stat of the sources are its last action, after digests and subprocesses, so nothing slow lies between them and the use of the result. Each snapshot resolves the requested source path again. The compiler uses the resolved tree selected for its build. Two snapshots are equal if that path and the captured inputs match. If both keys are unknown, only the sources (6) are compared; one known and one unknown key differ.

## 5. Store and API

Directory `<root>/shared/raven/v1`, the layout of `reuse.Program_Store`: records, `objects/DIGEST/raven`, `locks/`, `work/`. `raven` cannot collide with a project id (64 hex digits). `<root>` is the directory that holds the checkout directories of `policy_dir` (`cli/build_paths.odin:64`):
- `RAVEN_BUILD_ROOT`, if not empty;
- else `[build] build-dir` of `${XDG_CONFIG_HOME:-~/.config}/raven/config.toml`: the value, or its parent if the value contains `{`;
- else `~/.builds/raven`.

A config file with Python older than 3.11 (no `tomllib`), or with a value that is not an absolute path or `~/`: not shared. `shared`, `raven` and `v1` are made with mode 0700 and must be real directories of this user without write permission for group or others, as `reuse.private_directory`. So a second user of the same root builds for themselves. Python makes `<root>` if it is missing.

```text
python3 -B build_raven.py [--source vendor/raven] [--bin bin]
raven builds keep-self KEY            for build_raven.py; the caller holds the lock of KEY
raven init --build-script             write scripts/build_raven.py
```

```odin
// cli/keep_self.odin
RAVEN_STORE_MB :: u64(512)
cmd_builds_keep_self :: proc(args: []string) -> int
raven_store_dir :: proc(allocator: mem.Allocator) -> (dir: string, problem: string) // lifetime: dir owned by allocator
// cli/builds_odin.odin, taken out of cmd_builds_odin without a change of behaviour
program_store_limit :: proc(default_mb: u64) -> (limit: u64, soft: bool, code: int) // bytes; RAVEN_PROGRAM_STORE_MB makes it hard
// support/build_script.odin
BUILD_SCRIPT :: "build_raven.py"                      // in scripts/
build_script_text  :: proc(allocator: mem.Allocator) -> ([]byte, Error)   // lifetime: owned by allocator
plan_build_script  :: proc(dir: string, create: bool, allocator: mem.Allocator) -> (step: Step, verdict: Verdict, err: Error) // lifetime: step borrows allocator memory
```

Eviction is that of the program store, by `program_publish`: least recently used first, never one whose lock is held, and with the soft limit none that was used in the last 4 hours while 16 GiB are free. 512 MB are about 40 programs.

`scripts/build_raven.py` in a project is one header line and the embedded file:
`# Written by raven init; raven init updates it. sha256 HEX`, where HEX is the digest of everything after the line. A file whose header matches its body is ours and may be updated. Any other file is refused with `support.EDITED`; init then changes nothing, as for its other files. No manifest is needed.

## 6. Procedure of `build_raven.py`

1. Make `bin/`; take `flock` on `bin/.raven-build.lock` (several tasks of one checkout). Remove `bin/.raven-build-*` directories: their owner is dead. What a surviving child still writes there is ignored; a rest goes at the next run.
2. Take the snapshot; it is the *selected* one for the steps below. If `bin/.raven-build.json` equals `[key, inode, size, mtime_ns, aliases]` with the values of `bin/raven`: done; if one of the aliases is missing, Python makes it first: a link to `raven`, or a copy where links are not possible.
3. Open the store. Make PRIVATE, `bin/.raven-build-XXXX/` (`tempfile.mkdtemp`, removed in a `finally`). Look up the key (below). On a hit write the verified bytes to `PRIVATE/raven`, release the shared lock and go to 8.
4. Lock `locks/` + first 3 digits of the key. Open with `O_CREAT|O_RDWR|O_NOFOLLOW|O_CLOEXEC`, mode 0600. Try `LOCK_NB`; if busy, print the waiting line once and wait. Take the snapshot again after a wait and select it; if the key changed, release, remove PRIVATE and go to 3. Look up again: the other one may have published.
5. Compile into `PRIVATE/raven`: `odin build SOURCE/cli -o:size -path-prefix-map:REAL_SOURCE=raven -out:... -export-dependencies:json -export-dependencies-file:...`. A failure is the exit status.
6. Snapshot again. If it differs from the selected one, the program is stale or mixed and nothing of it is stored: release the key lock and *start over*. That is: remove PRIVATE, print `build_raven: inputs changed, starting again`, go to 2. Steps 6 and 9 share one count; the third change in a run is exit 1, `inputs keep changing`, and `bin/raven`, its aliases and its stamp are untouched.
7. The witness: every `source_files` and `load_files` entry is, by real path, in the hashed sources or below `<root>/base` or `<root>/core`. If not: note `not shared: the compiler read FILE`, and no stamp in step 9.
8. `chmod 0755`, then `PRIVATE/raven self-link`. A failure is the exit status. After a compilation with a good witness run `PRIVATE/raven builds keep-self KEY`; a failure there is a note. Release the key lock.
9. Snapshot again, after a hit as after a compilation: `self-link` and `keep-self` take time, and an edit or a moved pin takes no lock. If it differs from the selected one, start over as in step 6. What `keep-self` stored stays; it is right for its own key. Otherwise Python itself, with nothing in between and in this order: remove the stamp; `os.replace` each alias of PRIVATE into `bin/`; `os.replace` `PRIVATE/raven` to `bin/raven`; write the staged stamp by rename (a stamp failure is noted and the next run can reinstall). An `OSError` before the replacement of `bin/raven` is exit 1 with the old program in place. The links name `raven`, so an early one is right for the old and the new program. Without a stamp the next run installs again.

Look-up, a generator-based context manager `stored(store, key)` that yields verified bytes or None and holds the lock through the copy: accept at most 4096 bytes of `STORE/KEY`. Accept only: the last 69 bytes are `sum SHA256(body)\n`; the first three lines are `raven-verify-record 1`, `result passed`, `key KEY`; the last line of the body is `program DIGEST SIZE` (`reuse/store.odin:56`). Open `objects/DIGEST/raven` with `O_NOFOLLOW`, take `LOCK_SH`, compare device and inode with `os.lstat` of the path. SIZE and SHA-256 of `b"raven\0"` + content must match. `os.utime(fd)` records the use. Anything else is a miss.

`keep-self`: exactly one argument, KEY by `reuse.parse_digest`; else usage error 2. The store is not an argument, because `work_begin` deletes unlocked directories below `work/` (`reuse/program_scan.odin:83`), which in a wrong directory would be somebody's work. `raven_store_dir` takes the parent of `policy_dir(".").target`, appends `shared`, `raven`, `v1`, and makes and checks each with `reuse.private_directory`, as `shared_open` does; all this before any call of the store. Then `work_begin(s, "raven")`, `os.copy_file(work.program, own executable)`, `program_publish(s, &work, rule.record_of(.Passed, {known = true, key = key}), "raven", "raven", allocator, fault = &fault)`, `program_close`. `unshared` stays false. Errors go through `odin_program_error`, exit 1. On Windows: fail, "needs POSIX". If Python and Odin derived different directories, there would be no hits but no harm; T1 compares them.

Without `fcntl` (Windows) the locks, the store and `keep-self` are left out: it builds for itself. Steps 5, 6, 8 and 9 stay; aliases are then copies.

## 7. Ownership and failures

| Event | Result |
| --- | --- |
| Script killed | its locks end; a surviving compiler, `self-link` or `keep-self` has only its private directory and the store protocol, and a store record names the bytes of its own key; the waiting one compiles |
| `keep-self` killed | `work/` entry with a free lock, removed by the next `work_begin`; no record |
| Killed in step 9 | `bin/raven` is the old or the new program, complete; no stamp, so the next run installs again, from the store if it is shared |
| Alias cannot be replaced | exit 1, old `bin/raven`, no stamp |
| Inputs change during the compilation, or after it or a hit but before the installation | the run starts over with the new key; at the third change exit 1 and the old `bin/raven` |
| Object removed or damaged, also with the same size | miss: compile, `share_program` replaces the damaged object (`reuse/program.odin:529`) |
| Disk full in the store | note; `bin/raven` is installed if the checkout has room |
| Old script with a newer Raven, or the reverse | no record is found or `keep-self` is unknown: note, builds for itself |
| Another task overwrote `bin/raven` | the stamp does not match: installed again from the store |

Lock order: checkout, key, object, store. `keep-self` takes only the store lock and the lock of its own work and object. All descriptors are `O_CLOEXEC`, so a surviving child holds no lock, and by I8 it needs none.

Package boundaries: `support` still imports only core; `reuse` is unchanged; `cli` composes both. No new import edge.

## 8. Lean and Quint

Nothing new. `specs/program_store.qnt` already models two callers of one key with `want`, `share`, `compile`, `publish`, `remove` and `leave` (killed at any point), and `proofs/ReuseRuleProofs.lean` proves the reuse and eviction rules. The script is another caller of the same protocol: steps 3, 4 and 8 are `hit`, `share` and `publish`. Step 9 only refuses an installation and does not touch the store. The model does not cover the Python code; T3, T4, T6, T8 and T9 do.

## 9. Tests: `tests/shared_binary.py` (10)

Each test has its own `RAVEN_BUILD_ROOT`, HOME and project directories in a temporary directory below `.raven`. `odin` on PATH is a Python wrapper that logs each `build` and can hold, fail or change a file. T1 passes `-o:none` instead of `-o:size` to the real compiler and checks the original flag in the log. In the other tests the wrapper copies the output and the dependency list of T1, rewritten to the current paths, so they compile nothing. The mode of the wrapper comes from a file, not from its own text, which is in the key. Where a test must hold or tell apart programs, the "output" is a small Python program that makes the links for `self-link` and ends `keep-self` with 0 without a record. Cases that check records use two real ravens, `bin/raven` and that of T1. For a hit on a program that holds its `self-link`, the test itself writes that Python program as object and record in the format of `parse_record` (`reuse/store.odin:56`), with the key from the imported script.

| | Test | Expectation |
| --- | --- | --- |
| T1 | real compile in project A, then project B at another depth; the store root against `raven builds path` for the three policies of section 5 | 1 build; equal bytes; A's path is not in them; `bin/raven version` is `raven-cli 1`; the same roots; the witness is complete |
| T2 | second run; then a missing alias; then a foreign `bin/raven` | 0 builds; same inode; alias back; raven back |
| T3 | two checkouts, compiler held | the second prints the waiting line; 1 build; both work |
| T4 | (a) the first killed with SIGKILL while compiling; (b) the script killed while the `self-link` of program A is held, then the source changes and a second run installs B, then A's child is released and waited for; (c) a directory in the place of an alias | (a) 2 builds started, the second installs; the first checkout then reuses, no `.raven-build-*` directory is left; (b) `bin/raven` is B; (c) exit 1, old `bin/raven` unchanged; directory removed: the next run repairs |
| T5 | one changed byte in `reuse/`, a new file in `cli/`, a touched file in another Odin root, another `SDKROOT`; `RAVEN_TOOL_ODIN` switched between two wrappers with equal `version` and `root` output, one adding `-define:RAVEN_TEST_FAULTS=true` | 1 more build each, and for the second wrapper its own output in `bin/raven`; the original state again: 0 |
| T6 | (a) the source changes from A to B during the first compilation; (b) a source changed and changed back; (c) a source that changes in each compilation; (d) A is in the store, a hit holds A's `self-link`, the source becomes B and stays B, the child is released with its parent alive; (e) the same after a compilation of A; (f) a hit as in (d), and the source changes in each `self-link`; (g) the source symlink moves to another pin during a hit | (a) 2 builds, `bin/raven` is B, one record, under B's key and with B's digest; (b) 2 builds; (c) 3 builds, exit 1, old `bin/raven` unchanged, no record; (d) 0 builds when the hold is reached, which proves the hit; then 1 build, exit 0, `bin/raven` is B and the next run does nothing; success with A fails the test; (e) 2 builds, the same end; (f) exit 1, old `bin/raven`, aliases and stamp unchanged; (g) retry and install the new pin |
| T7 | the compiler reports a file outside the key | installed, note with the file name, no record |
| T8 | object truncated; one byte of the object changed, same length; store with mode 0770; unresolvable store root; `RAVEN_PROGRAM_STORE_MB=1`; failing compiler; `<root>/work/project/sentinel` with `keep-self KEY` and with `keep-self <root> KEY` | for both damages first 1 more build and an object with the right digest, and only then is `bin/raven` started; each store failure reports a note and exits 0; its status, old `bin/raven` unchanged; the sentinel stays in both, the second is exit 2 and changes nothing |
| T9 | limit 20 MB, two different ravens (`bin/raven` and that of T1), the first held by `stored()` from the imported script, then released | held: it stays and the second is not shared; released: it goes, and the checkout that used it still runs its copy |
| T10 | `init --build-script`; older body with a valid header; edited file; project without the script | written and runnable; `--check` fails, init updates; refused and unchanged; nothing is written |

Expectations come from sections 2 and 3, the build count from the log of the wrapper. Hold and release use files, never sleeps as proof.

Controls through `fault_controls.gate` (source anchors always, run with `ODIN_CHECK_CONTROLS=1`): C1 source digests left out of the key → T5. C2 no second look-up after the lock → T3. C3 no snapshot in step 6 → T6 (a), on the record under A's key. C4 no witness → T7. C5 digest of the object not compared, its size still is → T8, on the build count of the same-length case. C6 `stored()` without `LOCK_SH` → T9. C7 (Odin) `plan_build_script` accepts a header without comparing the digest → T10. C8 the selected compiler left out, `<root>/odin` kept → T5. C9 `bin/raven` renamed by a child after its hold instead of by the script → T4 (b). C10 no snapshot in step 9 → T6 (d) and (e). C1 to C6 and C8 to C10 edit a copy of the script and cost no compilation.

```toml
[tasks."test:shared-binary"]
depends = ["build:cli"]
description = "One built Raven for all checkouts: real compile, parallel and killed builders, changed inputs, damage, eviction, init and mutants"
run = "python -B tests/shared_binary.py"
```

and `"test:shared-binary"` after `"test:sdk-once"` in `[tasks.test] depends`.

## 10. Implementation

1. `cli/builds_odin.odin`: take out `program_store_limit`; `cmd_builds_odin` calls it with 2048.
2. `cli/keep_self.odin`: section 6. Dispatch `keep-self` in `cli/main.odin` beside `odin`. One line in `BUILDS_USAGE`; leave `BUILDS_ACTIONS` as it is.
3. Add `cli/keep_self.odin` to the list in `cli/reuse_identity.odin:31`. The two files in `support/` are covered by its `#load_directory` (`:135`).
4. `support/build_raven.py`: sections 4 to 6, standard library only, syntax of Python 3.9, `tomllib` imported inside a `try`. Keep it below 330 lines. `main()` only under `__name__ == "__main__"`.
5. `support/build_script.odin`: `#load("build_raven.py")`, header, plan with `read_regular` and `decide`-like verdicts: absent is Create only with `create`, else Keep.
6. `cli/init.odin`: option `--build-script`; the plan is made before anything is written and its refusal joins `findings`; apply with `support.apply_step("scripts", step)` after a `.Make_Directory` step; `--check` prints `stale scripts/build_raven.py`. Count it in `changes`. Update `INIT_USAGE` and `ROOT_USAGE`.
7. `mise.toml`: add `support/build_raven.py` to `sources` of `build:raven`; add the task of section 9 and the dependency.
8. Write T1 to T10, then the controls. Unit tests are not needed besides them.
9. README, "Set up a project": the three commands, the store directory, and the mise task for projects: `run = "python3 -B scripts/build_raven.py"`.
10. Run the prebuild check after each edit, `check.py --base`, `verify:tidy`, `verify:packages`, `verify:init`, `test:cli`, `test:build-reuse`, `test:verify-reuse`, `test:shared-binary`, and once with `ODIN_CHECK_CONTROLS=1`.
11. Measure in two new directories with the real `-o:size`: first run, second checkout, unchanged run; CPU and wall time and the load. Write the numbers into section 11. Expected from section 1: about 39 CPU s, then below 2 s (a hit starts a new file once, 0.7 s, and takes two snapshots), then below 0.5 s.

## 11. Measured after the implementation

macOS arm64 with the pinned Odin compiler and `-o:size`. The measurements used fresh exported checkout trees. The baseline invoked Odin and linked aliases directly.

| Run | CPU s | Wall s | Starting load |
| --- | ---: | ---: | ---: |
| Before, direct per-checkout build | 38.379 | 105.403 | 27.62 |
| After, empty store | 40.296 | 179.593 | 32.92 |
| After, second checkout | 0.562 | 1.774 | 38.27 |
| After, unchanged checkout | 0.277 | 0.587 | 38.27 |

The shared copies matched byte for byte (11,819,640 bytes), contained neither checkout path, and the second copy reported `raven-cli 1`. T1–T10 passed and C1–C10 were rejected on macOS. The native CLI also type-checked for Linux and Windows. Bootstrap behavior on those targets remains unmeasured.

## 12. Left open

- Projects change their own `build:raven` task and remove `build_once.py` or `publish.py` after the pin moves. That is a change in each repository.
- Raven's own `build:raven` stays `-o:none` with mise sources: its checkouts differ in source.
- The copy in `bin/` is not an APFS clone: Python writes the bytes that it verified (I2). 11.8 MB for each checkout, as today.
- Sharing between users or machines.

Gekko gaps: none, this slice has no graphics. Emaki and Bukko both carry a private build script or wrapper for Raven; this file replaces that part.
