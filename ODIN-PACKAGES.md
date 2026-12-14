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

The compiler source list for ir includes examples/gate_controller through
ir/ir_test.odin. Reproduce the project attributes explicitly. This is a
test dependency. Check direct imports before changing the kernel.

```sh
deps=.agents/skills/odin-package-design/scripts/deps.py
mise exec -- python "$deps" ir/kernel --forbid cli --forbid quint-odin
mise exec -- python "$deps" ir --attribute raven_checked --attribute raven_wrap --require ir/kernel
mise exec -- python "$deps" replay --require counter --require quint-odin --forbid cli
mise exec -- python "$deps" quint-odin --forbid ir --forbid cli
```
