# Keep Lean's compiler tools out of Raven's native test path

Design for `raven-lean-path` at `2d5278b971d9545c1e4438f0f0d148f55b69f032`.

## Failure and evidence

The slice reports two combined runs where stage 7 passed and stage 8 failed
on the same `odin test ir`. Reproduce from the checkout root with
`mise exec -- env STAGE8_PHASES=unit python tests/stage8_extract_lean.py`.
Linking is essential here. Typechecking alone cannot reproduce the failure.

| Foreground probe on the base | Exit | Complete log |
| --- | --- | --- |
| Stage 8 unit command above with Python bytecode writes disabled | 1 | `.raven/lean-path-design-unit.log` |
| Compare `shutil.which` using `base_env()["PATH"]` before and after `ensure_lean_on_path()` under mise | 0 | `.raven/lean-path-design-resolution.log` |

Before setup, mise's filtered directory supplies Lean 4.36.0 and Lake,
`clang` is `/usr/bin/clang` and `ld64.lld` is absent. Stage 8 calls the
helper before phase selection. It prepends the entire Lean distribution
`bin`, so even the unit phase inherits Lean's `clang` and gains its
`ld64.lld`. The linker rejects `arm64e.x1-macos` as an unknown target in
the macOS 27.3 SDK's Foundation stub. The driver reports
`stage 8: FAILED: odin test ir failed`. Checking only `ld` would miss this
failure because it stayed at `/usr/bin/ld`.

## Invariant and ownership

For the same working directory, every executable name except `lean` and
`lake` must resolve exactly as before setup, including absence. Preserve
the caller's search order and overrides. When mise supplies a pinned tool,
that tool must win even over an unrelated installation. Apply both rules
to direct lookups and children launched with the harness environment.

Only `tests/_port_extract_common.py` owns this setup. Keep the zero-argument
helper and its existing `mise where github:leanprover/lean4` argument array,
60-second timeout and stripped output. Follow the two-name allowlist in
`mise.toml`. For each executable regular file among the pin's `bin/lean`
and `bin/lake`, compare the current lookup with the pinned file by file
identity, so mise's filtered links work without relying on a private
directory name. If all available tools already match, leave PATH untouched.

Otherwise create one private, uniquely named temporary subdirectory under
the checkout's ignored `bin/` and link only the available pinned names to
their absolute targets. Prepend the absolute directory once with
`os.pathsep`, preserving the inherited search path (including the default
search path if PATH was unset). Publish only after setup succeeds. Keep the
directory alive through all synchronous children and clean it at driver
exit using a retained standard-library temporary directory owner. On setup
error clean up partial links, leave PATH untouched and propagate the error.
Never overwrite shared aliases or remove another run's files. A second
call with the same pin should take the identity fast path.

## Compatibility and scope

- Preserve the silent no-op for missing mise, OS errors launching it,
  timeout, unsuccessful lookup, blank output or missing distribution
  `bin`. Missing or non-executable Lean tools retain their prior lookup
  independently. Leave downstream missing-tool diagnostics intact.
- Stage 8 and stage 9 use the shared helper, and `backend_gate.py` invokes
  bare `lean`. Keep all three call sites, the harness's repository `bin`
  prefix, native CLI resolution including `RAVEN_TOOL_LEAN`, and
  `LEAN_PATH` unchanged. Do not hardcode system paths or append the full
  distribution, which could introduce previously absent programs.
- The only other implementation edit is regression coverage in
  `tests/test_harness_timeout.py`. Use mise Python 3.13 and the standard
  library. No new command, Odin package or dependency change, Windows
  work, global configuration, workflow, phase, proof, generated file,
  diagnostic or gate change. No slice-specific review findings were
  present. Existing emitter and audit findings are outside this fix.

## Acceptance tests

Add unskipped `HarnessTest` cases. Use private fixtures under
`.raven` with a space in the path, distinct executable files for each
lookup, a scoped environment and a mock of the mise subprocess result.
Call the real helper and use real `shutil.which` lookups both directly and
with `base_env()["PATH"]`. Restore the environment after each case.

1. **Pinned precedence and native isolation.** Put an older `lean`,
   `lake`, `clang`, `cc` and `ld` on the inherited path. Give the
   mock distribution all five plus `ld64.lld` and an unrelated sentinel
   absent from PATH. Assert both Lean names resolve to the pin by file
   identity, the three native paths equal their original strings and
   both absent names still return `None`. Assert the original path entries
   remain in order and a second call leaves PATH byte-identical. The base
   must fail the compiler and absent-name assertions. A no-op or simple
   append must fail pinned precedence.
2. **Filtered and partial installations.** With links to both pinned
   files already first, require byte-identical PATH. With neither name
   inherited, require both pinned lookups. With only pinned `lean`
   executable and a missing or non-executable pinned `lake`, require
   pinned Lean and the inherited Lake. In every case retain native lookups.
3. **Discovery failures.** In separate subtests return nonzero with a
   valid root, whitespace only, a root without `bin`, or raise
   `OSError` or `subprocess.TimeoutExpired`. Require normal return,
   unchanged PATH and unchanged tool lookups in each case.

Run `mise exec -- python tests/test_harness_timeout.py` and repeat the
unit reproduction after implementation. Require exit 0 from both, the
existing timeout and status checks, the Odin test count and the existing
leak check. The sealed-SHA gate runs
`mise exec -- python tests/stage8_extract_lean.py` with all default phases
including negative and mutant checks. Require exit 0 and complete logs
under `.raven` with final statuses. The central run owns `mise run test`
after both reviewed changes merge. These are pending acceptance checks.
