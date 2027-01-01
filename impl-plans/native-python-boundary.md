# Native supervisor and bootstrap data

At a93bc4b, the supplied `.riela/incoming/rvsc205.log` records static-only exit 1.
`tests/native_helpers/run.py::static_checks` caught the interpreter lookup in
`cli/builds_odin_test.odin` and the Python file load in `support/build_script.odin`.
Keep both predicates, their full file sets, the table comparison and all live
checks unchanged. Raven must never need or start Python for its own commands.
Publishing a script for a project to run explicitly is a separate operation.

## Exercise the real supervisor

In the existing CLI test file, use the running Odin test executable as the
fixture on Darwin and Linux. Under `when ODIN_TEST` and the platform guard,
dispatch an exact private argv marker in an `@(init)` proc before test argument
parsing. Otherwise return immediately. Resolve the executable by absolute path.
Validate mode, arity and the final `-complete:FD` appended by real `supervise`
(open writable descriptor ≥ 3). Exit with a distinct setup error on failure.
No production dispatch, PATH lookup, extra compiler or installed helper.

Replace the four shell invocations too, preserving the no-shell T01 contract.
Exercise actual exit 0 without a mark → 1, one byte 0x01 then exit 0 → 0,
exit 3 → 3 and self SIGKILL → 137. Keep the fifth case a real fork. The
direct child exits 0 without writing. Its descendant retains the inherited
writer while polling the private release path every 10 ms for up to five
monotonic seconds. Prepare paths before fork and use fork-safe POSIX calls
and `_exit` afterward. Require successful close before publishing the exact
released or timed-out result. Keep test-owned temporary paths and cleanup.
The test must observe status 1 before creating release, then require
`released` within the existing ten seconds. Waiting for EOF would produce
the timeout result. A missing writer or failed fork must also fail the test.
Leave production signal, lock, pipe and wait behavior alone.

## Produce the embedded body outside Raven

Keep `support/build_raven.py` byte-for-byte as the sole reviewed input.
Use a small explicit maintainer generator under `scripts/` (mise Python 3.13,
standard library) that reads bytes without importing or running the script.
Emit a tracked `support/build_script_body.gen.odin` with provenance,
regeneration instruction, package declaration and one readable raw string
constant containing the entire body. Put delimiters immediately around the
bytes, including the final newline. Reject unsupported input such as a backtick
or CR instead of silently rewriting it. Regenerate only on intentional edits.
The generated source gets the same scan as every other support file.

Remove the direct load. In `build_script_text` borrow the constant as bytes
for hashing and use the string directly for concatenation. Keep the caller-owned
result, SHA-256 header, filename, limits, errors and all of `plan_build_script`
including C7 unchanged. No interpreter, decoding, runtime file lookup or new
import. Avoid renamed scripts, encoded blobs, token splitting and moving a
load outside the scan. Keep the existing whole-support identity inventory in
`cli/reuse_identity.odin` intact. Never use it to retrieve the template.

Tracking the generated source costs one reviewable copy. It keeps direct
`odin build vendor/raven/cli`, build:raven, build:tool, bootstrap source
copies, install and aliases working without a generation step or sidecar.
Both inputs stay under support for shared build fingerprints and dependency
audits. A stale generated copy can compile, so check it against the original
independently before shipping.

## Evidence to require in existing suites

* Run the real CLI unit test on Darwin and Linux, including filtered invocation.
  Confirm fixture dispatch precedes runner parsing and cannot recurse. In a
  scratch control, drop the mark and require the success assertion to fail.
* Extend shared_binary T10 with an in-memory regeneration comparison, never
  auto-repair. Retain its independent installed body and header comparison,
  explicit external help invocation, opt-in, stale update, edit refusal and
  C7 control. A one-byte source-only or generated-only change must fail.
* Extend init_run I11 using just the copied executable in its read-only
  directory and a fresh project. Exercise --build-script, --check and plain
  refresh of an older managed file under I20's failing Python shims. Require
  exact installed bytes and an empty invocation log. Retain I20's full command
  matrix, positive trap control and M6. Keep native helper differential,
  fault and mutant runs, reuse identity audit and shared installation tests.
* Coordinator to verify the unchanged static scan rejects each original
  offending line independently in scratch copies and accepts the fix. Use
  existing ordinary and release checks and their control policy. Record full
  logs and final statuses. No new gate or recorder dependency.

Design only. No implementation, compilation or verification run here.
