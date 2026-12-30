# Concurrent project initialization

Design for review against `24fc2a64d639ecdde2ea0759f9cb7ff821abbe37`.
The publication rules in [raven-init.md](raven-init.md) and the setup and
configuration consumers in [raven-verify.md](raven-verify.md) remain the contract.

## Failure and reproduction

The integrated run reported 27 other passing checks. I13 started eight copies
of the same binary in one empty project. Seven exited 0 and one exited 1 with
`raven: cannot read quint-odin`. A successful last writer cannot repair that
child's result. After `mise run build:cli`, the focused reproduction is
`mise exec -- python -B tests/init_run.py cases I13`. A single run can pass.

Plain `cmd_init` takes several independent filesystem observations before
`build_paths("prepare")` and `apply_plan`. There is no exclusion between
processes. A possible schedule on the base is

1. A plans an absent directory, prepares storage, makes `quint-odin` and
   records intent. During a write, `replace` creates a complete temporary
   file named `.raven-new.<16 hex digits>`.
2. B sees a real directory. Inside `plan_directory`,
   `os.read_directory_by_path` can enumerate the temporary name before A
   renames it and try to obtain its metadata after the name disappears.
   A listing error propagates as `.Unreadable` before the planner can
   ignore temporary names. A succeeds and B fails.
3. The diagnostic identifies the planning branch, not the exact failed
   syscall. The schedule explains a possible failure. The confirmed defect
   is the overlap of inspection and publication. Atomic rename protects one
   file and listing names before reading intent does not stabilize the scan.
   Even a successful scan can yield a plan from an earlier publication.

The regression below measures that overlap directly without depending on
which directory API reports a vanished entry. Do not turn any listing, stat,
open or read error into absence, retry planning, or accept a failed child
because a later check passed.

## Critical section and ownership

* In `cli/init.odin` parse arguments first. Only plain mutating init takes
  the exclusive project guard. Acquire before `old_copies`, `support_links`
  or any planning. Hold continuously through refusals, storage preparation,
  reporting, all steps including final manifest publication, and return.
  Put the deferred release in the enclosing command scope or a wrapper
  around the whole body. A defer inside a short acquisition block releases
  too early. Each waiter inspects the project afresh exactly once.
* Use private target-specific Odin helpers in `cli/init_*.odin`. On Darwin
  and Linux open the existing working directory `.` read-only with close
  on exec and take blocking exclusive `flock` on that descriptor. Use the
  platform binding or a private libc declaration following the existing
  Darwin and Linux imports, with C int arguments and result. Retry only an
  interrupted acquisition syscall. Directory identity unifies path aliases
  and separates independent projects even with a shared build root. Check
  actual host directory locking before relying on it.
* Keep POSIX imports out of Windows builds. Use a non-inheritable Windows
  named mutex keyed by the working directory's volume and file identity
  from an existing directory handle opened with backup semantics and
  read/write/delete sharing. Close the lookup handle on every path. Wait
  for ownership, treating abandoned ownership as acquired with ordinary
  fresh inspection. Release on the owning thread and close the mutex.
  Scope Windows coordination to peers in the same session. Cross-checking
  compilation alone gives no Windows runtime evidence.
* The command owns one guard. Close partial handles on failure. A new
  acquisition failure exits 1 with `raven: cannot lock project: REASON`
  before any mutation. Never proceed unlocked on a lock error. Close the
  POSIX descriptor exactly once to release. Process death releases kernel
  ownership even if defers cannot run. Create no lock file, directory,
  storage link or home entry for coordination. No stale-owner heuristic,
  polling timeout, or removal of someone else's temporary file.
* Keep the existing command arena and borrowed write data alive through
  application. No package or dependency change. `cli` owns command lifetime,
  `support` remains core-only and owns planning and publication, and
  `formal` remains pure. No change needed in `support/publish.odin`.
  Limit test additions to `tests/init_run.py` and, if needed for direct
  replacement checks, `support/support_test.odin`.

## Invariants and compatibility

For cooperating writers in one project, no inspection overlaps another
writer's publication. On an empty writable project with working storage
and no other interference, eight plain inits all succeed. One installs,
seven see current files. Other projects can proceed independently.
An interrupted owner can leave the existing recoverable writing state.
The next owner applies the normal refusal and recovery rules.

Keep all preflight refusals before storage creation. Preserve valid linked
layouts, dangling-link and old-copy diagnostics, unused and vendor notes,
storage errors and exit codes. Preserve names-before-manifest order, the
64 KiB limit, strict parsing, unknown Odin source refusal, nonblocking
regular-file checks, and refusal of unsafe entries. Keep intent containing
old and desired hashes before writes and removals, complete same-directory
rename, and canonical ready manifest last. Recheck each step as today.
Already desired writes and absent removals remain successful. Other
unexpected write/remove kind or hash changes return `.Changed`. Manifest
steps retain their existing kind checks. Never broaden overwrite authority.

The lock coordinates participating processes only. It cannot prevent an
external edit between a final check and rename, coordinate an older binary
that ignores it, or guarantee locking on filesystems without that primitive.
A directory open can require read permission on the root. Exercise this
boundary and report any newly excluded supported layout in review.
`--check` remains a read-only observation that may report unfinished work
during publication. `--help`, usage errors and `--verify` bypass the guard.
Keep exclusive creation of `raven.json` independent of setup. Do not change
tool-tree publication, storage policy, CLI text for existing outcomes,
the independent model, replay, proofs, gates or workflows. The publication
model covers step safety and recovery. It does not prove process exclusion.

## Acceptance and negative controls

Use mise Python 3.13, standard library and argument arrays in the existing
Lab fixtures with private HOME and build root under `.raven`. Use deadlines,
drain both streams, and terminate and reap every remaining child on errors.
Never use a sleep as proof of contention.

1. **I22, deterministic exclusion.** Register an additional case alongside
   unchanged I13. Use the existing scratch CLI copy and exactly-once edits
   to pause a plain init immediately before `support.plan_directory` and
   again just after successful `.Record_Intent` in `apply_plan`. In the copy
   only, write a distinct marker to stderr at each point and block reading
   one byte from a driver pipe. No production hook. On Darwin/Linux open
   the same project independently in Python at each marker and attempt
   `fcntl.flock(fd, LOCK_EX | LOCK_NB)`. Require contention at both markers,
   failing on any other error. Confirm the same probe succeeds before
   launch and after exit. At the second marker require a writing manifest,
   start another real init in the project, and complete a fresh init in a
   different project while A is paused. Release A and require A's fresh
   output, the waiter's up-to-date output, both exits 0 and a checked ready
   tree. Run the same marker probe against the base or a scratch copy with
   acquisition bypassed. Require successful competing acquisition at the
   marker to reject that control. A compile failure or timeout cannot count.
2. **Death and external replacement.** Kill and reap a paused owner after
   intent. A fresh plain init must finish within the deadline and pass
   `--check` with exact ready bytes. In another fresh fixture insert
   `driver.odin` containing `user\n` after intent before releasing A.
   Require exit 1 and
   `raven: quint-odin/driver.odin was changed while raven init was running; nothing was overwritten`.
   Preserve the bytes and writing manifest. The next init must refuse
   the edited file with no further mutation. Repeat with a symlink to
   a sentinel, a FIFO and a directory. Require prompt failure and unchanged
   entry and sentinel. Keep U4's update and removal checks and U5 intact.
3. **Read-only and failure paths.** While holding an independent exclusive
   project lock on an empty fixture, run `init --help` (0, usage on stdout),
   `init --check` (1, missing setup), and `init --check --verify` (2, usage
   on stderr). Each must finish before unlock with unchanged identity
   snapshot. On a separate fixture `init --verify` creates only
   `raven.json` then keeps it byte-identical. Inject a lock failure in a
   scratch CLI copy and require exit 1, the lock diagnostic and an empty
   project. Keep I5–I10 including exact refusal, recovery, retained
   temporary and write-failure assertions. Exercise an unreadable real
   import directory as an unprivileged user, expecting exit 1,
   `raven: cannot read quint-odin`, no storage and no changed content
   after restoring permissions.
4. **Real stress.** Add a separate case I23 with 50 independent fresh
   projects. In each start eight unmodified `bin/raven init` children
   before waiting. Require all 400 exits 0 with empty stderr, one
   `FRESH_OUTPUT` and seven `raven init: up to date\n` per round.
   Require exactly `IMPORT_NAMES` and `.raven-support` in the import
   directory, each source equal to `import_source`, manifest bytes equal
   to `manifest_of(shipped_entries()).encode()`, no coordination debris,
   and `init --check` exit 0 with up-to-date stdout, empty stderr and
   unchanged identity snapshot in every round. Record each round and
   child result. A single failure fails the case without reruns.

## Verification handoff

Run `mise exec -- odin check cli`, `mise exec -- odin check cli -target:linux_amd64`
and `mise exec -- odin check cli -target:windows_amd64`. Build only binaries
to execute, without optimization. After `mise run build:cli` run
`mise exec -- python -B tests/init_run.py cases I13 I22 I23`. Preserve all
existing cases, reachability checks and M1–M7. The verification owner runs
`mise run verify:init` on the sealed SHA. Full `mise run test` is central
after merge. Run foreground commands to terminal exit and retain SHA,
command, final status and complete log path under `.raven` for each check,
including the negative control. An incomplete log is inconclusive.

This is a design and test plan. The failure counts come from the slice.
No new probe, platform check or gate result is claimed.
