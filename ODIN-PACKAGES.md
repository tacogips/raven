# Raven package decisions

Keep ir/kernel independent of orchestration and file I/O. It owns fixed-width
arithmetic and commit decisions within the extractable fragment. Keep the
evaluator, lowering and emitters in ir while they depend on the same
representation. Change the kernel source and regenerate checked outputs
through the repository workflow.

Keep quint-odin usable by a standalone replay executable. It owns trace
decoding and comparison. The harness owns model-specific actions and
calls the real production package. Borrowed trace rows expire on return.
Keep the CLI process runner separate from both the runtime and the kernel.

Keep support apart from cli. It embeds the files raven needs and publishes
them; it imports only core. The unit tests and the model replay run its steps
without a process, which package main cannot offer.

Keep formal apart from cli for the same reason: it holds the scanners, the discovery
and schedule of `raven verify`, plus engine selection, Quint IR validation and verdict decoding.
It also holds the shared test inventory, the external formal-tool scanner, and
coverage comparisons. The CLI reads project files and opens stored passes and programs.
Its scheduler distinguishes requirements that must pass from Lean imports that
must settle, and computes priority from durations supplied by the CLI.
It imports only core. The CLI owns duration history, verified Lean artifacts,
Veil processes, the installation lock and the filesystem cache.

Keep `reuse/rule` free of imports so Raven IR can extract its decisions for Lean.
The `reuse` package owns dependency captures, pass records, stored programs and
the locks protecting publication and use. It imports `formal` for source scanning
and `reuse/rule` for the decision types. The CLI supplies the verification plan,
decides which parts share passes between Git worktrees, selects the compiler,
patches the test runner and manages compilation slots.
The CLI holds a verification slot for the lifetime of a part and lends it to
the child. Native replay drives the same store and slot APIs.

The compiler source list for ir includes examples/gate_controller through
ir/ir_test.odin. Reproduce the project attributes explicitly. This is a
test dependency. Check direct imports before changing the kernel.

```sh
deps=.agents/skills/odin-package-design/scripts/deps.py
mise exec -- python "$deps" ir/kernel --forbid cli --forbid quint-odin
mise exec -- python "$deps" ir --attribute raven_checked --attribute raven_wrap --require ir/kernel
mise exec -- python "$deps" replay --require counter --require quint-odin --forbid cli
mise exec -- python "$deps" quint-odin --forbid ir --forbid cli
mise exec -- python "$deps" support --forbid cli --forbid ir --forbid quint-odin
mise exec -- python "$deps" formal --forbid cli --forbid ir --forbid quint-odin --forbid support
mise exec -- python "$deps" reuse/rule --forbid cli --forbid formal
mise exec -- python "$deps" reuse --require formal --require reuse/rule --forbid cli --forbid ir --forbid quint-odin --forbid support
```
