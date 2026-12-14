# Fixes for impl-plans/fable-bridge.md

Reproduce: `mise exec -- bash tests/adversarial/bridge/run.sh`.

| Run | Result | Log |
| --- | --- | --- |
| Before (Fable) | `pass=18 defect=11 broken=0`, exit 1 | `.raven/fable_bridge_KFyY6w/run.log` |
| After | `pass=27 defect=0 broken=0`, exit 0 | `.raven/fable_bridge_Joiwro/run.log` |

Fable's tests are unchanged. `mise exec -- mise run test` (all five stages) passed with
exit 0; log `.raven/fix-bridge-test.log`.

All four findings were genuine and are fixed.

## Fixes

1. **`@[implemented_by]` (B1, B2) and the same class.** The audit now rejects
   `@[implemented_by]` on any non-opaque declaration, `@[extern]` on any declaration and any
   `@[csimp]` entry that names a declaration of the module. `partial def` is still accepted: it
   is an opaque constant with a generated `implemented_by`, and nothing can be proved about its
   body (checked with a file containing a `partial def` and a theorem: audit ok).
2. **Audit bypasses (A1-A5).** `lean-odin/audit_axioms.mjs` was redesigned instead of patched:
   - The audited file is compiled alone to an `.olean`; nothing is appended, so it cannot shadow
     `collectAxioms`/`getExportNameFor?` in an open namespace (A4, C1) or print a summary (A1).
   - A separate audit program (`lean --run`) reads the module data and imports the module
     without running initializers. It writes its result to a JSON file that it creates after the
     user's code has finished; stdout is not parsed.
   - It no longer skips `Name.isInternal`/private names (A2, A3). Every declaration is audited.
     The count is now higher than before (e.g. RateLimiter 62 declarations, was 52).
   - It replays every declaration through the kernel (`Lean.Kernel.Environment.replay`), so a
     declaration added with `debug.skipKernelTC` is rejected (A5).
3. **Two modules in one process (D1, D2).** The runtime symbols are now
   `raven_initialize_<lib>` and `raven_is_initialized_<lib>` (`-DRAVEN_LIB` in `bin/raven-lean`).
   Generated Odin keeps the names `raven_initialize`/`raven_is_initialized` through
   `@(link_name = ...)`, so no Odin caller changed. Each library has its own once-flag and
   status. Export names that start with `raven_initialize` or `raven_is_initialized` are
   reserved. On non-Darwin `-Wl,-Bsymbolic` is passed so unprefixed `l_*` symbols of different
   libraries cannot interpose. Checked-in bindings `lean-odin/lean.odin` and
   `examples/rate_limiter/lean_bindings.gen.odin` were regenerated with `raven-lean bindings`.
4. **Forged export table (C1).** Export types are read by the isolated audit program from the
   real environment, so the file cannot supply or suppress them (fixed with finding 2).

## Format semantics checked against the tools

- Audit counts and failure messages come from Lean 4.36.0 itself. Controls A0b/A0c still reject
  for the same causes (`is a custom axiom`, `depends on ...native_decide...`).
- `Kernel.Environment.replay` in 4.36 is the non-deprecated API; `Environment.replay` is
  deprecated.
- The skipKernelTC fixture is rejected with `(kernel) declaration type mismatch`.

## Remaining gaps

- The ELF `-Bsymbolic` path was not run here (macOS arm64 only).
- A `theorem t : True` still satisfies the gate for any export (roadmap §6.5, unchanged).
- Compiling the audited file still executes its `#eval`/`run_cmd` at compile time, as any Lean
  build does. The audit result cannot be forged by it, but it can run arbitrary code.
- Imports of other local modules are not supported by the audit (the module is compiled alone;
  only `LEAN_PATH` entries resolve).
- Ghost-field comparison and Lean calls from a second thread remain out of scope, as in the
  report.
