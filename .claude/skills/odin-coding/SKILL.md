---
name: odin-coding
description: Implement, build and test Odin packages with mise and Raven.
---

Start with `mise install` in a trusted checkout. Run `mise exec -- odin check src`
and `mise exec -- odin check replay` for fast feedback. Use `mise run build` for the
linked application. Keep transitions in a package independent of IO. Choose fixed
integer widths at the FFI boundary and document overflow and allocation ownership.
Use defer for owned allocations. Borrowed trace rows expire at the end of replay.
Run `mise run test` before delivery. Report model coverage and proof scope separately.

Build the native CLI with `mise run build:cli`. For a verification package,
run `mise exec -- raven-ir check PACKAGE` before extracting a model. Keep CLI
logic in Odin. Write orchestration in mise-provided Python using the standard
library and subprocess argument lists. Keep executable aliases under ignored
bin/ and intermediate verification products under .raven/.

Run shared tests with
`raven builds odin test PACKAGE -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -- -tests:a,b`.
Put `-tests:`, `-threads:` and `-seed:` after `--`. The program runs on every call
and fails if a requested name is missing. Use `build -out:FILE` for a caller-owned
copy and leave store files to Raven. Use `--slots N` when agents share a machine.
