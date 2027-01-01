# Sharing compiled programs: `raven builds odin`

Design for base commit `2017ad1`. There is no Rust reference: the reference is `odin build` and `odin test` of the pinned compiler
(dev-2026-12) and the accepted slice [raven-verify-reuse](raven-verify-reuse.md).

A **program** is an executable made from one Odin package. Its **key** is a SHA-256 over everything that can change it. A **record**
is a file of `reuse.Store` that says which program a successful compilation of a key gave. An **object** is a stored program, named
by the SHA-256 of its name and bytes. A **caller** is one running `raven builds odin`.

The CLI bootstrap uses these program store rules in
[`shared/raven/v1`](raven-shared-binary.md) under the configured build root.
It installs a private copy in each checkout.

"Run" below means observed for this design, "read" means taken from the source.

## 1. Verified gap

| Gap | Where | Evidence |
| --- | --- | --- |
| Raven stores passes, never a program. A replay whose build is unchanged still compiles it | `must_run` `reuse/rule/rule.odin:66`; `make_verify_reuse` `cli/verify_reuse.odin:434`; `raven-verify-reuse.md` section 13 | read at the base commit. Project replay products now use the verification store described in [raven-env.md](raven-env.md). |
| No command compiles a package for a caller. `raven builds` only manages directories | `dispatch` `cli/main.odin:393`, `BUILDS_USAGE` `cli/main.odin:39` | read |
| A record cannot name a product | `parse_record` `reuse/store.odin:57`, `store_begin` `reuse/store.odin:99` | read |
| The store removes the oldest record without asking whether somebody uses it. That is right for a record, not for a program | `store_prune` `reuse/store.odin:157` | read |
| The capture reports a framework or library directory only as present, not its content | `odin_source`, case `.Foreign, .Load` `reuse/capture.odin:427` | read |
| The C toolchain is identified as `cc`. Odin starts `clang`, or `ODIN_CLANG_PATH` | `reuse_tool_info` `cli/verify_reuse.odin:84` | run: `-show-system-calls` |
| Names in `system:` are not resolved, but Odin passes `-L/usr/local/lib` and `-L/opt/homebrew/lib`, so a library there can win | `odin_operand` `reuse/capture.odin:372` | read, strings of the compiler |
| A missing test is an empty pass: `prog -tests:nope` prints `No test found for the name: "nope"`, then `No tests to run.`, and exits 0. With `-tests:nope,one` it runs `one` and exits 0 | `core/testing/runner.odin:520` | run |
| The runner takes only the names at run time. Threads and seed are `#config` values | `core/testing/runner.odin:35`, `:58`, `:609`, `:759` | run |

What exists and is used: `reuse.Capture` with `add_odin`, `rule.may_store` with its witness, `reuse.Store`, `reuse_tool_info`,
`resolve_real_tool`, `use_output`. No second closure and no second record store is written.

### 1.1 Measurements and facts

| Question | Result |
| --- | --- |
| Hashing `core` and `base` | 37 MB, 0.6 s with `shasum` on a loaded machine |
| `-overlay:FILE` replaces `core/testing/runner.odin` in a test build | run: works; the dependency list still names the original path |
| `-export-dependencies:json` during a build | run: `source_files` and `load_files`, absolute paths; it does not name foreign libraries |
| Two builds of the same source | run: different bytes. The key cannot be replaced by a hash of the program |
| `ODIN_BUILD_PROJECT_NAME`, `#file`, `#directory` | run: they follow the package path as written, not `-out`, and do not resolve a link |
| The compiler with only `PATH`, `HOME`, `TMPDIR` and `ODIN_CLANG_PATH` | run: works. A wrong `ODIN_CLANG_PATH` fails, so the variable decides which clang runs |
| `-debug` on Darwin | run: `dsymutil` writes `NAME.dSYM` beside the program |
| `vendor` of the compiler | 85 MB, 118 different `system:` names. Most C bindings use `#exists(CONSTANT)` or `foreign import {CONSTANT}`, which `odin_references` calls uncertain. Vendor is therefore added as a whole tree, as today, and not followed |
| `libs/libLLVM.dylib` of the compiler | 125 MB; identified by the compiler version, not hashed |

## 2. User journey

```text
$ raven builds odin test tests/layout -o:none -define:SMALL=true -- -tests:layout.wraps -threads:2 -seed:7
...output and exit status of the test program...

$ raven builds odin build tools/gen -o:none
/abs/output/program-store/v1/objects/3f…/gen

$ raven builds odin build tools/gen -o:none -out:bin/gen
```

`raven builds odin build|test PACKAGE [compiler arguments] [-- program arguments]`

| Rule | |
| --- | --- |
| `build` | prints the absolute path of the program and a newline on stdout, nothing else. With `-out:FILE` it puts a copy there by rename and prints FILE as given |
| `test` | compiles with `-build-mode:test` and **becomes** the program (`execve`). So the streams, terminal, signals and exit status are those of the program |
| `--` | everything after it belongs to the program. With `build` it is a usage error |
| `-tests:A,B`, `-threads:N`, `-seed:N` | after `--`, read at run time (4.6) |
| `--fresh` | compiles and stores the result. Written anywhere before `--` |
| `--slots N` | at most N compilations at once on this machine for this user, see 5.4. `RAVEN_COMPILE_SLOTS=N` does the same; the option wins; without either there is no limit |
| `--verbose` | one line on stderr: `raven: reused PATH`, or `raven: compiled PATH`. Before it blocks on the lock of another caller, once: `raven: waiting for another compilation` |

Raven is silent when a program is reused. When it compiles, everything the compiler prints goes to stderr. If the inputs are not certain,
one line follows on stderr: `raven: compiled each time: REASON`. While it waits for a slot, it prints `raven: waiting for one of N compilations` once when stderr is a terminal.

Refused with exit 2 and a line that says what to write instead:

- `-define:ODIN_TEST_NAMES=`, `-define:ODIN_TEST_THREADS=`, `-define:ODIN_TEST_RANDOM_SEED=` with `test`: use `-- -tests:`, `-- -threads:`,
  `-- -seed:`. They are never part of a key;
- `-out:` with `test`; `-build-mode:`; `-overlay:`; `-export-*`; `-show-*`; `-print-linker-flags`; `-keep-temp-files`; `-keep-executable`:
  they write other products, or print something a reused program could not print;
- a missing PACKAGE, a PACKAGE that starts with `-`, a bad number.

Exit status: that of the program for `test`; that of the compiler when it fails; 1 for a failure of Raven; 2 usage; 127 no compiler.
Warnings of a compilation are shown once, not again on reuse. `RAVEN_ODIN_FLAGS` is not read: the arguments are the whole truth.
Windows: `raven builds odin` says that it needs POSIX and exits 1.

## 3. Invariants

- P1 A program is reused only when `rule.may_reuse_program` holds: not fresh, all inputs known, an intact record of a successful
  compilation of exactly this key, and the file in the store hashed now is the one that the record names.
- P2 No test result is stored. Every `test` runs the program.
- P3 Uncertain inputs give no key: the program is compiled and no record is written.
- P4 A record is written only if the inputs did not change during the compilation, including a change that was undone.
- P5 A failed or killed compilation publishes nothing.
- P6 At most one caller compiles a key at a time. A caller that waited looks again before it compiles.
- P7 A running program and a path printed less than an hour ago stay in the store. A new program never overwrites an old file.
- P8 Publication honors a hard limit. If held or recently printed programs prevent publication, the caller runs its own program and leaves the existing objects alone. The default limit can be exceeded under the free-space and age rules in section 5.3.
- P9 Names, threads and seed are not in the key. A requested test that is not in the program is a failure and no test runs.
- P10 No decision to reuse depends on a time. Times only order the removal.

## 4. The key

Facts of `reuse.Capture`, with one cache per capture. Before and after the compilation as for a part: `cache.previous`, `project_root`.

### 4.1 Fixed facts

`kind` = `odin-build` or `odin-test`; `project` = the working directory; `system` = `verify_system()`; the
[embedded Raven source identity](raven-reuse-inputs.md#14-part-c-raven-source-identity); `operand` = the absolute clean path of PACKAGE; one `flag.INDEX` per compiler argument in order, without `-out:`, `--fresh`, `--slots`,
`--verbose`; for `test` the digest of the patched runner (4.6), or `runner` = `original`.
The operand is passed to the compiler in the same absolute form, so `x`, `./x` and `x/` share a program.

### 4.2 Sources

`reuse.add_odin(operand, collections)`, unchanged in what it follows: every `.odin` file of each package whatever its build tags,
`#load`, `#load_hash`, `#exists`, `#load_directory`, foreign files, all resolved with the `-collection:` flags. `#config` needs nothing of its own: the default is in the
source and the value in a flag. Additions, active for programs only through a new field `Capture.link: bool`, except the first:

- a foreign operand that is a directory (a framework) is added with `add_tree`. This is right for `raven verify` too, so it is not conditional;
- a foreign file ending in `.asm`, `.s` or `.S`: no key, `assembler source can include other files`;
- a foreign file that starts with `!<thin>`: no key, `thin archive names other files`;
- a project source with the word `ODIN_COMPILE_TIMESTAMP`: no key;
- every literal `"system:NAME"` of a project source is collected for 4.4.

If the closure uses `vendor:` or `shared:`, that tree of the compiler is added as today, and the literals `"system:NAME"` of all its `.odin` files
are collected too. That is a superset, which costs at most a compilation.

### 4.3 Compiler and linker

`reuse_add_tool(.Odin)` as today, and a new `Reuse_Tool.Clang`: the file in `ODIN_CLANG_PATH`, else `resolve_real_tool("clang")`; its
`--version`; on Darwin also `xcrun --show-sdk-path`. The compiler is started with `ODIN_CLANG_PATH` set to that file, so the identified clang is the one that links.
If either tool cannot be identified there is no key. If only clang is missing the compiler runs anyway and reports it.

### 4.4 System libraries

For each collected NAME, except names ending in `.framework` or `.lib`: for each directory D of the search list and each of `libNAME.a`,
`libNAME.dylib`, `libNAME.tbd`, `libNAME.so`: `add_file(D/…)`, content or absent. The search list is every `-L` of the flags, every entry of `LIBRARY_PATH`,
`/usr/local/lib`, `/opt/homebrew/lib`, `/opt/local/lib`; on Linux also the directories of `clang -print-search-dirs`, line `libraries: =`.
A framework of the system is covered by the SDK path and the system release. Names used only inside `core` and `base` are trusted to be of the system.

### 4.5 Flags and environment

`-collection:` as in `odin_input_flags`. `-extra-linker-flags:TEXT` is split with `split_flags`; each word must be one of

| Word | Fact |
| --- | --- |
| `-lNAME` | NAME joins 4.4 |
| `-LDIR`, `-L DIR` | DIR joins the search list |
| `-FDIR`, `-F DIR` | the directory joins the framework list |
| `-framework NAME` | `add_tree(D/NAME.framework)`, `required = false`, for each D of the framework list |
| a word without `-` | `add_required_file` |
| `-Wl,-dead_strip`, `-Wl,-rpath,…`, `-Wl,-stack_size,…`, `-Wl,-headerpad_max_install_names`, `-pthread`, `-static` | the text only |

Any other word: no key.

Text only: `-define:`, `-custom-attribute:`, `-o:`, `-debug`, `-vet`, `-vet-…`, `-strict-style`, `-strict-style-packages:`, `-file`, `-all-packages`,
`-disable-assert`, `-no-bounds-check`, `-no-type-assert`, `-no-crt`, `-no-rpath`, `-no-thread-local`, `-no-threaded-checker`, `-no-atomic-analysis`,
`-no-escape-analysis`, `-target:`, `-microarch:`, `-target-features:`, `-strict-target-features`, `-sanitize:`, `-stack-protector:`, `-reloc-mode:`,
`-minimum-os-version:`, `-min-link-libs`, `-use-separate-modules`, `-use-single-module`, `-thread-count:`, `-default-to-nil-allocator`,
`-default-to-panic-allocator`, `-disable-init-fini`, `-disable-non-constant-globals`, `-disallow-do`, `-dynamic-map-calls`, `-lifetime-markers`,
`-integer-division-by-zero:`, `-source-code-locations:`, `-path-prefix-map:`, `-ignore-unknown-attributes`, `-ignore-unused-defineables`,
`-ignore-warnings`, `-max-error-count:`, `-did-you-mean-limit:`, `-error-pos-style:`, `-terse-errors`, `-json-errors`, `-linker:default`.

**Every other flag gives no key** and is still passed on, for example `-lto:`, `-linker:lld`, `-extra-assembler-flags:`, `-subtarget:`.

**The compiler sees only variables that are in the key.** Passed and recorded, name and value: names starting with `ODIN_`, `CLANG_`, `LLVM_`, `LD_`, `DYLD_`, and
`SDKROOT`, `DEVELOPER_DIR`, `TOOLCHAINS`, `MACOSX_DEPLOYMENT_TARGET`, `CPATH`, `C_INCLUDE_PATH`, `LIBRARY_PATH`, `COMPILER_PATH`,
`GCC_EXEC_PREFIX`, `CCC_OVERRIDE_OPTIONS`, `SOURCE_DATE_EPOCH`, `ZERO_AR_DATE`, `LANG`, `LC_ALL`, `LC_CTYPE`, `TZ`. Passed but not recorded, because they name places or colours:
`PATH`, `HOME`, `USER`, `LOGNAME`, `TMPDIR`, `TERM`, `NO_COLOR`, `COLORTERM`. Nothing else is passed, so an unknown variable cannot change a program unnoticed.
The program itself gets the whole environment of the caller, and `RAVEN_OUTPUT_DIR` like every child of Raven.
Do not use `reuse_env_name`: it contains `RAVEN_RUN_DIR`, which changes with each `raven builds run`.

### 4.6 The test runner

For `test` Raven reads `ROOT/core/testing/runner.odin`, applies six replacements and passes the result with `-overlay:`. Each old text must
occur exactly once and no replacement changes the number of lines. The tested prototype is `prototype/patch.py` in the shared notes:

1. `Options` gets `threads: int, seed: u64, has_seed: bool`;
2. before `-help`: `-threads:N` (N ≥ 1) and `-seed:N` (any u64); a bad value prints `Invalid value in 'ARG'` and exits 2;
3. the import of `core:strconv`;
4. a missing name sets a flag, and after all names were looked up the program exits 1. Every missing name is printed. No test ran;
5. `opts.threads` replaces the thread count before the minimum with the number of tests;
6. `opts.seed` replaces the cycle counter.

If a text does not occur exactly once, this Odin is unknown: the runner is not replaced, and `-tests:`, `-threads:` or `-seed:` after `--` ends with exit 2 and
`this Odin's test runner cannot take -tests: at run time safely`. Without them the program runs. A name can therefore never pass unseen.
The runner still prints its own hint `Set with -define:ODIN_TEST_THREADS=n`; README names the argument to use.

### 4.7 The compiler as witness

Each compilation also gets `-export-dependencies:json -export-dependencies-file:WORK/deps.json`. Every entry of `source_files` and `load_files` that
is not below the compiler root must be a file fact of the capture, compared after `os.get_absolute_path` on both sides.
Otherwise the scanner missed something: no record, reason `the compiler read FILE`. An unreadable list: no record.

## 5. The store

```text
OUTPUT/program-store/v1/
  KEY                    record, a file of reuse.Store
  objects/DIGEST/NAME    the program, mode 0500; NAME.dSYM beside it with -debug on Darwin
  objects/DIGEST/printed empty; its modification time is when the path was last printed
  work/PID.RANDOM/       one compilation: lock, runner.odin, overlay.json, deps.json, out/NAME
  locks/store, locks/HHH advisory locks, never removed; HHH = first three hex digits of a key
```

OUTPUT is `use_output()`. NAME is the base name of the package directory, or of the file without `.odin` with `-file`. Characters other than
`[A-Za-z0-9._-]` become `_`; an empty name, the reserved name `printed` or a name that starts with `.` or `-` becomes `program`.
DIGEST = SHA-256 over NAME, NUL and the bytes. All opens use `NOFOLLOW` and refuse anything but regular files.

A record gets one optional line between `at` and `sum`: `program DIGEST SIZE`. A record without it is a pass as before, byte for byte.

### 5.1 Reuse

1. Read the record. Open `objects/DIGEST/NAME`, take a **shared** `flock` on it, and check with `lstat` that the path still names the opened file.
2. Hash name and bytes through that descriptor and ask `rule.may_reuse_program`. False: close; it is a miss, never an error.
3. Set the access and modification time through the descriptor; they order the removal and nothing else.

The shared lock is the use. For `test` the descriptor stays open across `execve` (clear `FD_CLOEXEC` directly before), so the lock lives exactly as long as the
program or a child that inherited it, also when somebody kills the caller. For `build` it is released after the copy, or after `printed` was written.

### 5.2 Compile

1. Miss, `--fresh` or no key. With a key try `locks/HHH` exclusively. If it is busy, report that with `--verbose` (section 2) and then wait for it. The report
   follows the first look and the failed attempt, so it proves that this caller missed and can now find the program only by the second look.
   Without `--fresh` look again (5.1); a hit releases the lock.
2. Under `locks/store`, list the names in `work/`, then judge each name. A name that vanishes during the scan contributes nothing.
   A work directory is eligible for cleanup when its lock is free or missing and its print mark is absent or at least an hour old.
   Cleanup is best effort. The caller then creates and locks its own work directory.
3. Take a slot (5.4), compile into `work/…/out/NAME`, release the slot.
4. The compiler failed: remove the work directory, release, exit with its status. A waiting caller then compiles itself and shows the errors itself.
5. Capture again. A record is allowed only if `rule.may_store(.Passed, before, after)` holds and 4.7 is satisfied.
6. Publish (5.3), then release `locks/HHH`.

Locks start with `CLOEXEC`. A compiler inherits the slot lock. A test program inherits the shared program lock and, for an unshared program, the work lock.
Lock order is key before store and key before slot. Store eviction probes program locks without waiting.
Two different keys with the same HHH wait for each other. That costs time and never a wrong result.

### 5.3 Publish and remove

The caller locks and hashes its output and sets mode 0500 before attempting to share it. Under `locks/store`:

1. Reuse an intact object of the same digest, or measure the new output and the published objects. Vanished objects contribute nothing.
2. Choose eligible objects from oldest to newest, checking their last use again under their exclusive removal lock.
   A hard limit that cannot accommodate the result returns `Full` before retiring any chosen object.
3. Rename retired objects into `work/old.RANDOM` for best-effort cleanup. Rename the new `out` into `objects/DIGEST`.
4. Publish the prepared record, then prune records with the new key kept. A record naming a removed program is a cache miss.

An explicit positive `RAVEN_PROGRAM_STORE_MB` sets a hard limit. An invalid value exits 2. The default is 2 GiB, with room to retain objects used in the last four hours while the disk has at least 16 GiB free.
Once compilation, hashing and setting the executable mode succeed, a full or unavailable store lets the command use its locked output unshared. It reports the failing operation, path and errno or the full-store sizes.
A record failure after the object is published leaves the shared program usable. Printing an unshared path requires a successful one-hour retention mark.

`-out:FILE`: copy to `FILE.new.PID.RANDOM` with mode 0755, rename. With `-debug` on Darwin also `FILE.dSYM`, replaced as a directory. FILE belongs to the caller, so nothing in the store can change it, and
an older program running from FILE keeps its file. FILE must not lie below `program-store`.

### 5.4 Slots

Files `slot.0` … `slot.N-1` in `~/.cache/raven/compile-slots`, or in `RAVEN_COMPILE_SLOT_DIR` (absolute). A caller with limit N tries an exclusive non-blocking `flock` on each of the first N,
and again every 50 ms. Callers with different limits share the low numbers, so a caller with N starts only while fewer than N of those are taken. The compiler inherits the
descriptor: if the caller is killed, the slot stays taken until the compiler has ended. A directory that cannot be used is exit 1, not an unlimited compilation.

## 6. Packages and API

| Package | Holds | May import |
| --- | --- | --- |
| `reuse/rule` | `program.odin`: the decisions, extractable | nothing |
| `formal` | `program_words`: `system:` names and the timestamp word of a source | `core` |
| `reuse` | capture additions; `program*.odin`: objects, locks, publication, removal | `core`, `formal`, `reuse/rule` |
| `cli` | arguments, tools, facts, runner patch, slots, compiler, `execve` | all |

```odin
// reuse/rule/program.odin: exactly prototype/rule/program.odin of the shared notes
Product :: struct {digest: Digest, size: u64}
may_reuse_program :: proc(fresh: bool, now: Inputs, record: Record, named: Product, found: Product) -> bool
fits              :: proc(used: u64, size: u64, limit: u64) -> bool
handed_out        :: proc(now: u64, at: u64) -> bool
may_remove        :: proc(held: bool, printed: bool, now: u64, at: u64) -> bool

// formal/closure.odin. Names borrow text; the slice belongs to allocator.
program_words :: proc(text: string, allocator: mem.Allocator) -> (system: []string, timestamp: bool, err: mem.Allocator_Error)

// reuse/store.odin: the existing procedures keep their meaning
store_lookup_program :: proc(s: Store, key: rule.Digest, allocator: mem.Allocator) -> (rule.Record, rule.Product)
store_begin          :: proc(s: Store, r: rule.Record, label: string, allocator: mem.Allocator, program: rule.Product = {}) -> (Pending, Store_Error)

// reuse/capture.odin
Odin_Use       :: struct {vendor, shared: bool, runtime: string, system: [dynamic]string} // system: owned by the allocator of the capture
capture_covers :: proc(c: ^Capture, path: string) -> bool // path is resolved; is it a file fact?

// reuse/program.odin
Program_Error :: enum {None, Io, Out_Of_Memory, Full}
Program_Store :: struct {dir: string, limit: u64}      // lifetime: dir borrowed from the caller; records are Store{dir}
Program :: struct {path: string, product: rule.Product, lock: File_Lock, allocator: mem.Allocator} // owns path and lock
Work    :: struct {dir, program: string, lock: File_Lock, allocator: mem.Allocator}                // owns the directory, both paths and the lock
File_Lock   :: distinct i32                             // a descriptor plus one, so that the zero value owns nothing
Lock_Result :: enum {Failed, Busy, Locked}
Removal     :: enum {Failed, Missing, In_Use, Removed}

file_lock       :: proc(path: string, shared, wait, inherit: bool, allocator: mem.Allocator) -> (File_Lock, Lock_Result)
file_unlock     :: proc(l: ^File_Lock)                 // clears it; may be called again
program_inherit :: proc(p: Program) -> bool            // clears FD_CLOEXEC
key_lock        :: proc(s: Program_Store, key: rule.Digest, wait: bool, allocator: mem.Allocator) -> (File_Lock, Lock_Result)
program_open    :: proc(s: Program_Store, fresh: bool, now: rule.Inputs, name: string, allocator: mem.Allocator) -> (Program, bool)
program_close   :: proc(p: ^Program)
program_printed :: proc(p: Program) -> Program_Error
work_begin      :: proc(s: Program_Store, name: string, allocator: mem.Allocator) -> (Work, Program_Error)
work_discard    :: proc(w: ^Work)
// record.intact is false for a program without a record. Consumes w on every path.
program_publish :: proc(s: Program_Store, w: ^Work, record: rule.Record, name, label: string, allocator: mem.Allocator) -> (Program, Program_Error)
program_remove  :: proc(s: Program_Store, digest: rule.Digest, allocator: mem.Allocator) -> Removal

// cli/builds_odin.odin, cli/odin_runner.odin
cmd_builds_odin :: proc(args: []string) -> int
patch_runner    :: proc(source: string, allocator: mem.Allocator) -> (text: string, ok: bool, err: mem.Allocator_Error)
```

**Ownership and failure.** `Program` and `Work` own what they name until the close or discard procedure, which clears them. Each result is built in a local value and returned
once. A failed allocation inside a capture gives no key. A failed allocation in the store is an error of the caller, never a hit. If the store cannot be written
(`Io`) the command fails with exit 1 and the path; there is no silent second way to run a program. `EINTR` is handled in every loop, a failed `close` after a write is a failure. No threads.

## 7. Lean and Quint

**Lean.** `reuse/rule` is extracted as one module, so `proofs/extracted/ReuseRule.lean` is regenerated and the new theorems join `proofs/ReuseRuleProofs.lean`.
The prototype `prototype/program_proofs.lean` was proved against the extraction of the prototype rule: 31 theorems in all, only the three standard axioms.

- `program_reuse_iff`: reuse happens exactly under P1, as eight separate conditions;
- `missing_program_compiles`, `compiled_program_reused_iff`: what was recorded is reused exactly by a caller with the same key that finds the same program;
- `fits_iff`: over natural numbers `used + size ≤ limit`, so the `u64` subtraction cannot wrap;
- `held_never_removed`, `printed_kept`: P7, also when the clock went back.
- `roomy_iff`, `spared_iff`: the disk reserve and recent-use rules, stated over natural numbers.

Not proved: that the key contains every input (section 4, tested), that SHA-256 has no collision, `flock` and the file system.

**Quint.** `specs/program_store.qnt` models two callers of one key, three compile results, a hard limit of two units and a builder of another key.
That builder can drop its work directory while a caller holds the store lock between `list` and `begin`. An out-of-room caller runs its own program.
`safe` covers the capacity bound, program lifetime and necessary compilation. The five reachability witnesses are
`neverShared`, `neverOlder`, `neverFull`, `neverDangling` and `neverVanished`.

**Replay.** `tests/build_reuse/replay` applies the native transitions to a private store. Model sizes are in MiB.
It compares the record, existing objects, phase and program of both callers, shared and private program bytes, key lock ownership,
the other builder's directory and the name seen by the scan. Shared paths are marked until the explicit `remove` action.
The fixed `vanished-work.itf.json` trace puts the discard between `list` and `begin`.

## 8. Files

Add: `reuse/rule/program.odin`, `reuse/program.odin`, `reuse/program_posix.odin`, `reuse/program_windows.odin`, `reuse/program_test.odin`, `cli/builds_odin.odin`,
`cli/builds_odin_posix.odin`, `cli/builds_odin_windows.odin`, `cli/odin_runner.odin`, `cli/builds_odin_test.odin`, `specs/program_store.qnt`,
`tests/build_reuse.py`, `tests/build_reuse/replay/main.odin`.

Change: `reuse/store.odin`, `reuse/capture.odin`, `reuse/reuse_test.odin`, `formal/closure.odin`, `formal/closure_test.odin`, `cli/verify_reuse.odin` (`Reuse_Tool.Clang`),
`cli/main.odin` (dispatch and usage), `proofs/ReuseRuleProofs.lean`, `proofs/extracted/ReuseRule.lean` (regenerated), `mise.toml`, `README.md`, `ODIN-PACKAGES.md`,
`.claude/skills/odin-coding/SKILL.md` and its copy in `.codex/skills`.

No list of copied packages in other tests changes: no new top-level package.

## 9. Acceptance tests

`tests/build_reuse.py` in the style of `tests/verify_reuse.py`: private projects with spaces in their paths, at most three workers, `RAVEN_*` of the caller removed, `RAVEN_BUILD_ROOT` and
`RAVEN_COMPILE_SLOT_DIR` private. `RAVEN_TOOL_ODIN` is a Python program that appends its arguments to a log and then starts the real compiler, so the **number of compilations is counted by the
test and never read from Raven**. It can hold before the compilation until a file appears, and can fail on request. Everything is compiled with `-o:none`.

The small project: `app` (test package, imports `../lib` and `extra:colour`, `#load("table.txt")`, `#load_directory("rows")`, `#config(LIMIT, 3)`, `foreign import "libnum.a"`, one file
with `#+build linux`), `lib`, `vendor/colour`, `prog` (a `main` that prints its table and exits 7). `libnum.a` is made with `clang` and `ar` from three lines of C. The tests of `app` print the table, the rows, `LIMIT` and `num()`.

| Case | Steps | Expected |
| --- | --- | --- |
| B1 reuse | `test app` twice; then `x`, `./x`, `x/` as spelling | 1 compilation; the program ran each time (each run appends a line to a file) |
| B2 inputs | One change at a time, then the same call again: a source of `app`, of `lib`, of `vendor/colour`; the `linux` file; `table.txt`; a new file in `rows`; `libnum.a` rebuilt to return another number; `-define:LIMIT=4`; `-vet`; `-collection:` to a copy; `-extra-linker-flags:-Wl,-dead_strip`; `LIBRARY_PATH`; `ODIN_X=1`; one byte added to the compiler wrapper; an edit with the same size and restored modification time | exactly 1 compilation for the change, 0 for the repetition; where the value is visible the output shows the **new** value |
| B3 no input | `touch` everything; a new file outside the closure; `FOO=1`; other `-tests:`, `-threads:`, `-seed:` | 0 compilations |
| B4 run time | Select `app.a` first, then select `app.a,app.b` with `-threads:2 -seed:7` on the same program | Only the selected tests run. The second invocation reports 2 threads and seed 7 |
| B5 missing name | `-tests:nope`; `-tests:a,nope`; `-tests:` | exit 1, 1 and not 0; stderr names `nope`; no test left a line in the file |
| B6 pass through | a failing test; a test that kills itself with a signal; `prog` built and started; stdin, stdout, stderr against a direct start of the printed path | same status and same bytes |
| B7 uncertain | `#load(NAME)`; `extra_linker_flags`; `-linker:lld` replaced by an unknown harmless flag; `ODIN_COMPILE_TIMESTAMP`; an `.s` file; a thin archive | 1 compilation per call, the reason on stderr, no record |
| B8 two callers | Two calls. The compiler of the first is held until the second, started with `--verbose`, has reported `waiting for another compilation`; a started process is not yet a waiting one | 1 compilation, both exit 0. With a compiler that fails: 2 compilations, both show the error |
| B9 killed builder | `SIGKILL` for the caller during the compilation; then a second call | the second compiles once and passes; no record of the first; its work directory is gone after the next compilation |
| B10 failure | a syntax error, then its repair | status of the compiler, no record, no object; then 1 compilation |
| B11 changed meanwhile | a source changed, and in a second variant changed back, while the compiler is held | the call ends normally; the next call compiles |
| B12 fresh | `--fresh` while an older program of the key runs and waits for a file | the old one ends normally, its path still exists while it runs; then 0 compilations |
| B13 bound | a limit that holds two programs; three programs in turn; then two running ones and a third; a printed path | the oldest unused one goes, the sum of the sizes measured by the test stays below the limit; the third runs unshared with a `full` diagnostic and both held objects keep their bytes; the printed one stays |
| B14 damage | record cut, one byte of the program changed, program missing, program replaced by a link | 1 compilation, correct output |
| B15 slots | three different packages with `--slots 1`, then 2, with a holding compiler; a caller killed while its compiler goes on | never more than N compilers between their start and end marks; the slot is free only after the compiler ended |
| B16 refusals | every refused argument of section 2, `--` with `build`, `RAVEN_PROGRAM_STORE_MB=0` | exit 2, nothing written |
| B17 `-out:` | `-out:bin/gen`, change, again while the first copy runs; `-debug` on Darwin | the running one ends normally; the new one has the new value; the dSYM has the UUID of the program (`dwarfdump --uuid`) |
| B18 unknown runner | a private Odin root whose `runner.odin` lacks one of the texts (`ODIN_ROOT`) | `-tests:` exits 2; without it the tests run |
| B20 unwritable object directory | mode 0500 on `objects/` | one compilation, test runs unshared and exits 0, diagnostic names the path and errno 13 |

No case waits for a time where it can wait for a file. Unit tests: every form of the record line; `store_begin` without a program gives the old bytes; `program_words`; `patch_runner` with each text missing and doubled;
`program_open` and `program_publish` with an allocator that fails at each allocation in turn, which never gives a hit and never leaves a lock; two locks in one process;
`work_begin` with an abandoned output directory owned by the caller but without write permission.

### 9.1 Mutation controls

Each runs only after the unchanged copy passed the same case.

| | Edit | Must fail |
| --- | --- | --- |
| N1 | `may_reuse_program` without the comparison of the digests | `program_reuse_iff` on the re-extracted file; B14, changed byte |
| N2 | `fits` as `used + size <= limit` | `fits_iff` |
| N3 | no second look after the key lock | the replay (`share`); B8 counts 2 compilations. Without the proven wait of B8 the second caller can hit in its first look and the mutant survives |
| N4 | removal without the exclusive lock | the replay; B13 |
| N5 | `add_odin` does not report `#load_directory` files | B2, new file in `rows`; with 4.7 active no record is written, so the control removes 4.7 as well and then expects the old output |
| N6 | the runner patch without replacement 4 | B5 |
| N7 | the flags are not in the key | B2, `-define:LIMIT=4` shows 3 |
| N8 | the model: `remove` without its two `not(…)`; `begin` without `not(stored)`; `begin` without `owner == 0` | `quint run` reports a violation of `safe` for each |

## 10. The mise task

```toml
[tasks."test:build-reuse"]
depends = ["build:cli"]
description = "Shared compiled programs: decision proof, competing builders with native replay, input changes, slots and mutants"
run = "python -B tests/java_free.py python -B tests/build_reuse.py"
```

The driver runs, with at most three at a time: `odin test reuse` and `odin test formal` with `-vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`; the cli unit tests of this slice; `raven-ir check-lean --module ReuseRule`;
`raven-lean prove`; `raven quint verify specs/program_store.qnt --invariant safe`; 160 simulated traces and the replay; the four refutations; B1 to B18; then N1 to N8. Arguments select cases, `model` or `mutants`, as in `tests/verify_reuse.py`.

- Start the Veil check first, beside the unit tests: it is the longest single step and is cached afterwards.
- Append `"test:build-reuse"` to `depends` of `[tasks.test]`.
- `sources` of `build:raven` already contain `cli`, `reuse`, `reuse/rule` and `formal`. `verify:packages` already checks the boundaries.

## 11. Documentation

`README.md`: a section "Share compiled programs" after "Build output" with the three commands of section 2, the rule that only the compilation is reused, what is in the key, when Raven compiles each time, the
run-time arguments, `--fresh`, slots, the limit, that `program-store` may be deleted while nothing runs, and what is trusted: `libLLVM` of the compiler, system frameworks and libraries behind an unchanged SDK path, version and release.
One paragraph on the limits of a stored program: it does not lie beside the project, so libraries found through `@rpath` next to the executable need `build -out:FILE`.
Add `RAVEN_COMPILE_SLOTS`, `RAVEN_COMPILE_SLOT_DIR` and `RAVEN_PROGRAM_STORE_MB` to the table of variables. No machine paths.

`odin-coding` skill, both copies: run tests with `raven builds odin test PACKAGE -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -- -tests:a,b`; select names, threads and seed after `--`; the program always runs; never copy from
or write to the store; never turn a missing name into a pass; use `--slots` when several agents share a machine.
`ODIN-PACKAGES.md`: `reuse` also owns the stored programs and their locks; the CLI owns the compiler, the runner patch and the slots.

## 12. Implementation instructions

1. Read `AGENTS.md`, the skills odin-coding, raven-lean, raven-quint and the safety guide. Type check after every edit; add `needs-build.txt` lines only when the check asks for them.
2. Copy `prototype/rule/program.odin` to `reuse/rule/`, append `prototype/program_proofs.lean` before `end ReuseRuleProofs`, copy `prototype/program_store.qnt` to `specs/`. Regenerate with
   `bin/raven-ir extract-lean --module ReuseRule reuse/rule -o proofs/extracted/ReuseRule.lean`. Prove. Do not change the meaning of these files.
3. `reuse/store.odin`: optional line `program DIGEST SIZE`; decimal without sign or leading zero, at least 1. `parse_record` returns the product; `store_lookup` ignores it. Keep the old bytes for a record without one.
4. `formal.program_words` on top of `tokens`: quoted tokens with the prefix `system:`, the unquoted word `ODIN_COMPILE_TIMESTAMP`. Text in comments does not count.
5. `reuse/capture.odin`: foreign directory with `walk_tree`; field `link` and the four additions of 4.2; `Odin_Use.system`; `capture_covers`. With `link` false nothing but the directory rule may change a key.
6. `reuse/program_posix.odin`: one private binding of `flock`; `file_lock` opens `CREAT|RDWR|NOFOLLOW` with 0600 (shared locks of programs open read-only), checks for a regular file, handles `EINTR`, treats `EWOULDBLOCK` as `Busy`.
   Then sizes, rename, removal of a tree without following links.
7. `reuse/program.odin` in the order of 5.1 to 5.3. Write the replay now and run it before anything in `cli`.
8. `Reuse_Tool.Clang` in the switches of `cli/verify_reuse.odin`. Verify must not ask for it, so no key of a part changes by it. For programs make a `Verify_Reuse` that has only `allocator`, `root`, `raven`, `system` and `cache`, and call
   `reuse_tool_info` and `reuse_add_tool` with it.
9. `cli/odin_runner.odin`: the six texts as a constant table of old and new, count each, then replace. Take them from `prototype/patch.py`; keep the line count.
10. `cli/builds_odin.odin`: a parser that returns a struct (kind, operand, flags, out, program arguments, fresh, verbose, slots) and an error text; a table of flags with a class (text, collection, linker, refused); the capture as one
    procedure that is called before and after; the environment of 4.5; the flow of 5.2. The compiler's stdout goes to stderr.
11. `cli/builds_odin_posix.odin`: slots, copy for `-out:`, `execve`. `argv[0]` is the path of the program. If `execve` returns, print the error and exit 126.
12. Dispatch in the case `builds` of `cli/main.odin` before the length check, as for `run`; add the lines to `ROOT_USAGE`, `BUILDS_ACTIONS` and `BUILDS_USAGE`, and `raven builds odin --help`. Update tests that compare these texts; search `tests` for `path, prepare, migrate, unlink or run` (`tests/cli/main.odin:365`).
13. Windows files return `.Failed` or print the message of section 2, so that `odin check cli -target:windows_amd64` and `-target:linux_amd64` pass.
14. `tests/build_reuse.py` with B1 to B18 and N1 to N8. Build each mutant once. Expectations are the literals above.
15. mise, README, ODIN-PACKAGES, both skill copies (byte-identical).
16. Run `verify:packages`, `test:cli`, `test:verify-reuse`, `test:build-reuse` and the safety check. Report the time of a first and a second `test` call of a real package, the times of the four tasks, and every check that did not run.

## 13. Left open

- `raven verify` does not use the program store for its own builds; its schedule and the run directory of a part would have to change.
- Two checkouts do not share programs: the key and the program contain absolute paths.
- Programs that use `vendor:raylib` or another package with `extra_linker_flags` in **project** sources, thin archives, assembler sources, `-lto:` and other linkers are compiled each time.
- Only executables. Libraries, objects and `odin run` are not offered; `build` and a start of the printed path replace `run`.
- A printed path is safe for an hour. A caller that needs it longer uses `-out:`.
- The slot limit is per user and file system, not across machines, and binds only callers that ask for it.
- A new release of Odin can change the test runner. Then 4.6 refuses names until the texts are updated.
- A network file system without working `flock` is not supported.

**Gekko gaps:** none. This slice has no window, GPU or text code. No code shared by Emaki and Bukko was looked at.

## Implementation verification

| Check | Measured result |
| --- | --- |
| `mise run --jobs 2 test:build-reuse` | The repaired task exited 0 in 175.65 s. B1–B18 passed and N1–N8 were rejected. After B8 observed the second caller waiting, the shipped binary compiled once and N3 compiled twice. With the failing compiler, both callers saw the error and exited 23 after two compilation attempts. |
| Abandoned work cleanup | The read-only output fixture reproduced `.Io` before the fix (exit 1). After the fix `work_begin` succeeded in the same fixture, and B9 passed with ordinary abandoned work removed. |
| CLI and safety | `mise run --jobs 2 test:cli` exited 0 in 197.95 s, including 64 unit tests and 590 integration checks. The updated help exited 0 and the safety check found zero findings. |
| Lean extraction and proofs | Fresh extraction and 31 audited theorems passed. The proof covers the shipped decision procedures. |
| Quint and native replay | Veil checked 2,595 reachable states. The native driver replayed 160 traces at seed 42 and the minimized regression. All four reachability controls were violated. |
| Real `formal` test package | The first call compiled and ran `closure_program_words` in 14.61 s. The second reused the executable and ran the same test in 4.69 s. |
| Compilation checks | The prebuild check, Linux CLI check with `-vet`, and Windows CLI check passed. Windows `-vet` still reports unused imports in existing POSIX-only branches. |
| Independent gate, attempt 1 | `verify:packages` (3 s), `test:cli` (445 s) and `test:verify-reuse` (499 s) exited 0. `test:build-reuse` exited 1 after 400 s. B1–B18 passed and N1 was rejected, then N3 survived because B8 released the compiler before the second caller waited. The gate stopped before N4–N7, N2 and N8. |

The correction was tested on Darwin. A fresh independent gate run is pending.

The accepted tool and filesystem trust boundaries still apply. The program
store remains scoped to `raven builds odin`. Section 13 tracks the open work
for reuse inside `raven verify` and across checkouts.

## Program-store I/O repair verification

| Check | Measured result |
| --- | --- |
| Native store | All 22 reuse unit tests passed. The final stress run verified 4,425 publications, discarded 1,108 work directories, killed 39 workers and retained exactly 1 MiB in 22.74 s. The final scan removed the remaining abandoned work. |
| CLI fallback | B13 ran the test unshared when the hard limit was blocked and verified that both held objects kept their bytes. B20 ran the test unshared after a permission error, with one compilation and a diagnostic naming the destination and errno 13. |
| Model and replay | Veil checked 10,965 states. All five witnesses were reached. The native replay passed 160 simulated traces and both fixed traces. C1 failed at `begin` and reproduced errno 2 in the stress worker. C2 failed at `full`. |
| Retention proof | The fresh Lean extraction and 38 audited theorems passed. C3 was rejected by `spared_iff` and the native soft-limit test. |

The Bukko logs confirm eviction pressure at the limit and do not identify either original failing operation.
The full independent gate and a real disk-full run are outside this implementation verification.
