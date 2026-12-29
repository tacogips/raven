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
It imports only core. The CLI owns the Veil processes, installation lock and filesystem cache.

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
```
