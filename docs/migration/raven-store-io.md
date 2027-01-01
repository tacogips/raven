# Program store: parallel builds fail with `Io`
Base ee1d3f7. Package `reuse`, its caller `cli/builds_odin.odin`, the model `specs/program_store.qnt`.

## 1. What fails, and the proof
`work_begin` (`reuse/program.odin:184`) takes the store lock and calls `clear_abandoned` (`:155`), which reads `work/` with `os.read_directory_by_path` (`:156`). That call does `readdir` and then `fstatat` for each name. One `ENOENT` fails the whole listing (`core/os/dir_posix.odin`, `core/os/dir.odin`). Every other builder removes its own directory in `work/` **without** the store lock: `work_discard` (`:217`), from `program_publish` by a `defer` that runs after the lock is released, and after a failed compilation. If that falls between `readdir` and `fstatat`, the build stops with `Io`, before it has compiled anything.

Measured with a scratch program: 8 processes, one private store, programs of 64 KiB, unchanged `reuse`:

| Run | Builds | Failed | Where |
| --- | --- | --- | --- |
| limit 1 MiB, unchanged | 1200 | 11 | all in `work_begin` |
| limit 1 MiB, each `Io` return marked | 1200 | 8 | all `clear_abandoned`, `read_directory`, `Not_Exist`, path `work` |
| limit 1 GB, marked, nothing evicted | 320 | 2 | the same |
| limit 1 MiB, a vanished name is skipped | 400 | 0 | 9 vanished names met |

So eviction is **not** the cause: the error also appears without it. The log of the two cases does not name the operation, so that they are this race is inferred: same message, same load, and no other `Io` in 2720 builds. Objects are only removed under the store lock, so `make_room` (`:329`) cannot meet this race between Raven processes. It can when somebody deletes files by hand, and it is repaired with it.

Further gaps:
- G2 `Program_Error.Io` has no operation, path or errno (`cli/builds_odin.odin:153`).
- G3 After a good compilation, a failure to lock, evict, rename, write or prune records, and `Full`, fail the build (`program.odin:389-443`). `retire_object` (`:305`) also fails when only the removal of the renamed directory fails.
- G4 The default limit of 2 GiB is smaller than one Bukko run (about 340 programs), so a run evicts its own programs.

## 2. User journey
A suite starts hundreds of `raven builds odin` at once: none fails because another one finished. If the store cannot take a program, the test still runs, and stderr has one line:
`raven: program not shared: cannot rename PATH: Permission denied (errno 13)`. A failure before the compilation is exit 1 with the same form: `raven: program store DIR: cannot list PATH: ...`.
Programs used in the last 4 hours stay while the disk has 16 GiB free, also above the default limit.

## 3. Invariants
- I1 A name that is gone when it is judged does not count and is no error. Every errno other than `ENOENT` is an error.
- I2 A program is only run, copied or printed after its bytes were hashed under a lock that is still held. This is as today, and holds for unshared programs.
- I3 After the compiler succeeded and its output was hashed, no store failure changes the exit status, except a failed mark on a printed path (section 5).
- I4 `work/X` is removed only if its lock is free **and** it was not printed in the last hour (`rule.may_remove`). Objects keep their rule.
- I5 An explicit `RAVEN_PROGRAM_STORE_MB` is a hard limit. Without it the limit is soft: the store exceeds it only while at least 16 GiB are free, and only objects older than 4 hours are evicted then.
- I6 Nothing outside `objects/`, `work/`, `locks/` and the record files is removed.

## 4. API (package `reuse`; no new imports between packages)
```odin
Program_Fault :: struct {operation: string, path: [1024]byte, path_len: int, errno: i32} // lifetime: operation is a literal
fault_path    :: proc(f: ^Program_Fault) -> string              // lifetime: borrows f
Program_Store :: struct {dir: string, limit: u64, origin: string, soft: bool}   // zero value: hard, as today
Program       :: struct {..., private: Work}                    // lifetime: owned; dir == "" for a shared program
Work_Scan     :: struct {root: string, names: []string, guard: File_Lock, allocator: mem.Allocator} // owns all
work_scan       :: proc(s: Program_Store, allocator: mem.Allocator, fault: ^Program_Fault = nil) -> (Work_Scan, Program_Error)
work_scan_close :: proc(scan: ^Work_Scan)
work_open       :: proc(s: Program_Store, scan: ^Work_Scan, name: string, allocator: mem.Allocator, fault: ^Program_Fault = nil) -> (Work, Program_Error) // consumes scan
work_begin      :: proc(s, name, allocator, fault: ^Program_Fault = nil) -> (Work, Program_Error) // work_scan, then work_open
key_lock        :: proc(s, key, wait, allocator, fault: ^Program_Fault = nil) -> (File_Lock, Lock_Result)
program_publish :: proc(s, w, record, name, label, allocator, usage = nil, prune_records = true, unshared := false, fault: ^Program_Fault = nil) -> (Program, Program_Error)
program_printed :: proc(p: ^Program, fault: ^Program_Fault = nil) -> Program_Error
// reuse/rule/program.odin, extracted to Lean
RECENT_USE :: u64(14400);  DISK_RESERVE :: u64(17179869184)
roomy  :: proc(soft: bool, known: bool, free: u64) -> bool   // soft && known && free >= DISK_RESERVE
spared :: proc(roomy: bool, now: u64, at: u64) -> bool       // roomy && (at >= now || now-at < RECENT_USE)
```

Private, POSIX with Windows stubs: `store_names(dir)` reads names with `readdir` only, no `stat`. `store_entry(path) -> (File_Info, Found | Gone | Failed)` uses `lstat`. `store_free(dir) -> (u64, bool)` uses `statvfs` (`f_bavail * f_frsize`). `store_errno(err: os.Error) -> i32` returns a `Platform_Error` as it is and maps the `General_Error` values back. `lock_fd` gets an optional `errno: ^i32`. The split between names and judgement is what makes the race replayable.

## 5. Ownership and failure paths
- `program_publish` still consumes `w` on every path. Lock, hash and mode of the own output come first; their failure is an error.
- After that, with `unshared = true`, each failure (lock, directory, allocation, record, `Full`, eviction, rename) returns `.None` and a private program: `p.path` takes `w.program`, `p.private` takes the rest of `w`, `p.lock` takes `own_lock`. This moves values and allocates nothing. `fault` says why; for `Full` its operation is `"make room"`.
- After the rename the program is shared. If writing its record then fails, the caller with `unshared` still gets the shared program and a fault. A failed prune of records is only a fault, for every caller.
- With `unshared = false` (`verify_products`, `lean_share`, `audit_program`) errors stay errors: those callers already go on without the store.
- `program_close` discards `private`. `program_inherit` also passes on the work lock, so a running private program is not cleared after `execve`; the next `work_open` removes it once it has ended.
- `program_printed` on a private program writes `out/printed`, then releases `private` without removing it. I4 keeps it for the hour. If the mark cannot be written it stays an error: the printed path could vanish.
- `make_room`: a `Gone` object is subtracted and never retired. A rename with `ENOENT` counts as removed; another rename error is `Io`. A failed removal of `work/old.*` is ignored, `work_open` tries again.
- With `roomy`, `spared` objects are skipped, and if the rest does not fit, the program is published above the limit. Without `roomy` everything is as today. Free space is read after the compilation, when the program is already on the disk; the rename adds nothing.

## 6. Model and proof
`specs/program_store.qnt`, before the code. `begin` becomes `list` (phase 7: has the store lock, has listed `work/`) and `begin`. New variables: `other` (a builder of another key has a directory in `work/`) and `seen` (the listing names it). New actions: `arrive` (needs the store lock) and `vanish` (does not). `publish`, `full` and `remove` need `not(scanning)`. `begin` has no condition on `other`: a vanished name never stops it. Phase 6 now means "runs its own copy": it keeps `h`, is not idle, and can `leave`. `safe` counts phase 7 among the compiling phases. New witness `neverVanished = not(scanning and seen == 1 and other == 0)`. A draft of this model was run: the simulator violates all five witnesses, `neverVanished` within 23 states. Veil: `safe` holds in all 10965 reachable states (today 2595), in 191 s on a machine with a load of 27. The draft is `program_store.draft.qnt` in the notes directory. The native replay and controls are recorded in the build-reuse migration verification. Lean, `proofs/ReuseRuleProofs.lean`: `roomy_iff` and `spared_iff`, over `toNat`: spared ↔ roomy ∧ now < at + 14400. Nothing else needs a proof.

## 7. Tests (8)
| | Test | Expectation, derived from |
| --- | --- | --- |
| T1 | unit `program_scan_vanished`: `work_scan`, then discard another `Work`, then `work_open`; remove an object between `store_names` and its size | `.None`; the object is `Gone`, the others keep their sizes (I1) |
| T2 | unit `program_fault_named`: `work/` with mode 0 | `.Io`, operation `list`, the path of `work`, errno 13 (`EACCES`) |
| T3 | unit `program_unshared`: `objects/` with mode 0500 | `.None`, private, same bytes, errno 13; without `unshared` `.Io`. Printed, it survives the next `work_begin`; with a mark 2 hours old it does not |
| T4 | unit `program_soft_limit`: `make_room` with objects used 5 h, 3 h and 1 h ago, limit of two objects | roomy, a new one of one unit: only the 5 h one goes, the store ends above the limit. Not roomy, a new one of two units: all three go |
| T5 | model, 160 traces and a new regression trace `vanished-work.itf.json` (`want`, `arrive`, `list`, `vanish`, `begin`, `compile`, `publish`) | the replay agrees at each step |
| T6 | `b13`: both programs in use, hard limit | exit 0, the test ran, `full` in stderr, the objects unchanged |
| T7 | new `b20`: `raven builds odin test` with `objects/` at 0500 | exit 0, test output, `errno 13` and the path in stderr, one compilation |
| T8 | `tests/store_race.py`, section 8 | no failure, all bytes right |

Extend the loop over failing allocations in `program_locks_and_allocations` to `unshared = true`. T2, T3 and T7 change modes: restore them in a `defer` or `finally`, and skip as root. Controls (with `ODIN_CHECK_CONTROLS=1`; anchors in every run):
- C1 `store_entry` maps `ENOENT` to `Failed`: the replay must reject the action `begin` of the new trace, and T8 must fail.
- C2 `program_publish` ignores `unshared` for `Full`: the replay must reject the action `full`.
- C3 `spared` returns false: Lean must reject `spared_iff`, and T4 must fail.

## 8. Task `test:store-race`
```toml
[tasks."test:store-race"]
depends = ["test:reuse-unit"]
description = "Parallel builders on one small program store: no false failure, whole programs, killed builders"
run = "python -B tests/store_race.py"
```

Add it to `[tasks.test] depends`. The script builds `tests/store_race/worker` once with `-o:none` and makes a private store below `.raven`. Eight workers run for 20 s with a limit of 1 MiB and programs of 64 KiB: `work_begin`, write, `program_publish` with `unshared = false`, read the program back and compare, close. Every fifth build is discarded instead, like a failed compilation. A ninth worker is killed with SIGKILL and restarted every 0.5 s. It passes if no worker reports an error or wrong bytes, at least 200 programs were published, `objects/` is within the limit, and after one more `work_begin` `work/` holds only that directory. Limit for the whole script: 60 s. With the unchanged code about 1 build in 120 failed, so 200 builds miss the race in about one run of five: T8 watches the real system, and T5 is the deterministic proof. C1 runs the workers until the first error, at most 40 s.

## 9. Instructions
1. Change the model as in section 6. Run `raven quint verify --invariant safe` and refute the five witnesses. In `tests/build_reuse.py:754` enter the measured number of states and add `neverVanished`. Regenerate `fresh-publish.itf.json` (new variables, `list` before `begin`) and record `vanished-work.itf.json`.
2. `reuse/rule/program.odin`: `roomy`, `spared`. Regenerate `proofs/extracted/ReuseRule.lean` with `raven-ir extract-lean --module ReuseRule`, then add the theorems.
3. `reuse/program_posix.odin` and `program_windows.odin`: the private helpers of section 4.
4. `reuse/program.odin`: `Program_Fault`; `work_scan` and `work_open`, with the `printed` check of I4; `program_tree_size` and `inspect_object` with `Gone`; `make_room` with a parameter `roomy: bool`; `program_publish`, `program_close`, `program_inherit`, `program_printed`. Set the fault where the call fails, before any cleanup.
5. `cli/builds_odin.odin`: `soft` is true only when `RAVEN_PROGRAM_STORE_MB` is not set. Pass `unshared = true` and a fault; print the line of section 2, and for `Full` the present text with the sizes and `this program is not shared`. Pass `&program` to `program_printed`.
6. `tests/build_reuse/replay/main.odin`: `list` is `key_lock`, `program_after_key`, `work_scan`; `begin` is `work_open`; `arrive` and `vanish` are `work_begin` and `work_discard` of a third `Work`; `full` expects `.None` with a private program. Compare `other` with the directory and `seen` with the names in the scan, and the bytes also in phase 6. `leave` closes a scan.
7. T1 to T4 in `reuse/program_test.odin`; T6, T7, C1 to C3 in `tests/build_reuse.py`; T8 and the task. `n4` must still be rejected. The source anchors of older controls quote calls that now pass a fault: update `n4` there and `M6` in `tests/verify_reuse.py` to the new text, with the same mutation, and show that both are still rejected.
8. README: the row of `RAVEN_PROGRAM_STORE_MB` (explicit: hard; default 2048, soft as in I5). In `docs/migration/raven-build-reuse.md` correct the sentence that `Full` is exit 1.
9. Type check after each edit; then the unit tests, `test:build-reuse`, `test:store-race`, the safety check, and the other tasks of the gate.

## 10. Left open
- `make_room` reads every object at each publication, under the store lock. A larger store makes this slower; not measured here.
- An older Raven on the same store does not know I4 for `work/` and may remove a printed unshared program.
- The stores of `raven verify` and of the Lean audit keep their hard limits.
- Gekko gaps: none. This slice has no native user interface.
