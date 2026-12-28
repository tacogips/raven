# Raven

Proof-driven Odin starter for macOS with Xcode command line tools and mise.
Run from the project root. Review the configuration before trusting it.

```text
mise trust
mise install
mise run build:cli
mise run test
```

The first model check downloads Apalache and TLC through Quint. Use
`mise run verify` for the starter counter model, replay and native proof integration.
`mise run test` also checks failure handling. The native Odin CLI and its three aliases live in ignored `bin/` on the mise PATH. Prefix commands with `mise exec --` outside an activated shell.

## Build output

`mise run build:cli` and tasks that depend on it prepare two local links.
`.raven` points to `~/.builds/raven/<directory>-<hash>/` and
`_apalache-out` points to its `_apalache-out` subdirectory. The hash is
the first 16 hex digits of SHA-256 of the canonical checkout path. Same-name
clones and worktrees have distinct paths. Switching branches in place
reuses the same directory. Set `RAVEN_BUILD_ROOT` before the first run to
choose another parent. The CLI binaries stay in ignored `bin/`.

Set the user policy in `~/.config/raven/config.toml` or, if set,
`$XDG_CONFIG_HOME/raven/config.toml`. For example,

```toml
[build]
build-dir = "~/.builds/raven/{workspace-name}-{workspace-path-hash}"
```

A plain absolute parent directory also works. Raven adds the checkout
name and path hash automatically. Custom leaf patterns must include
`{workspace-path-hash}`. The environment override `RAVEN_BUILD_ROOT`
takes precedence. Run `raven home` at the checkout root for the active output
directory. It follows the existing `.raven` link or uses the existing local
directory. Before setup it reports the configured destination without writing.
A dangling link or file fails the lookup. In scripts that change HOME, run `raven builds prepare` first, then capture
the result with `output=$(raven home)`. Without an explicit policy, an existing
live link remains pinned when HOME changes. Explicit policy conflicts with an
existing local directory or mismatched link stop preparation before writing.
Inspect `raven home` and `raven builds path`; stop writers before an intended
migration, and resolve conflicting links manually.
`raven builds --help` (or `raven builds help`) lists the actions `path`,
`prepare`, `migrate` and `run`. `raven home` is the active output; `raven builds
path` is the configured destination, which can differ. Capture both before
changing HOME or the checkout, checking each lookup:

```sh
output="$(raven home)" || exit 1
target="$(raven builds path)" || exit 1
```

`raven builds run -- PROGRAM [ARG...]` waits for one managed foreground child
(`raven builds run --help` explains it). Raven removes the private
`RAVEN_RUN_DIR` on success and retains and reports it on failure for diagnosis.
Everything after `--` belongs to the child, including a literal `--help`.
Help needs no configuration or writable checkout.
Use `raven builds path` to inspect the configured migration destination,
`raven builds prepare` to create links and `raven builds migrate` to move
existing outputs while idle. The output setup, code generation, trace
shrinking, Lean audit and Odin bindings are all part of the `raven` binary:
it needs no Python. `raven home`, `raven builds path`, `raven builds prepare`
and `raven builds migrate` accept `--project DIR`.
Run `raven skill prompt` (or `raven skill`) to print the embedded
`raven-builds` agent skill. It works outside a checkout without reading
configuration. The output includes the complete SKILL.md
frontmatter. To create a project skill in an empty destination, run

```sh
set -eu
mkdir -p .agents/skills/raven-builds
(set -C; raven skill prompt > .agents/skills/raven-builds/SKILL.md)
```

The CLI embeds `cli/raven-builds.md`. The CLI tests compare its output
byte for byte with the copies in .agents, .codex and .claude.

For a vendored checkout, run
`raven builds prepare --project .` before writing
any verification artifacts.

Without an explicit policy, normal builds preserve existing directories and valid custom links. Explicit policy conflicts and mismatched paired entries are refused before publication.
Stop verification jobs before using `mise run builds:migrate` to move
existing local output. Migration refuses to combine two nonempty output
trees. The Lean-specific `RAVEN_LEAN_OUT` and `RAVEN_LEAN_OLEAN` settings
still override their respective defaults.

## Set up a project

```text
$ raven init           # in the project root, with or without git
$ raven init --check   # changes nothing; exit 1 when something is missing or stale
```

`raven init` prepares the output storage and writes one self-ignoring directory,
`quint-odin/`, with the files replays import. It records the SHA-256 of each file
in `quint-odin/.raven-support` and replaces or removes only files it wrote. The
other support files are embedded in the binary and published below
`.raven/support/` on first use. A project needs no link and no copy of Raven's
sources; a project that has the earlier links keeps using them. Old copies of
Raven's sources are reported with what to move and are never deleted.

One program must import `quint-odin` through a single path: keep
`vendor/raven/quint-odin` imports while the submodule exists, or rewrite all of a
program to `quint-odin`. Exit codes: 0 set up or current, 1 refused, failed or not
current, 2 usage; `raven builds prepare` codes pass through. An `unused` line
names a leftover of an earlier setup that raven no longer reads; it may be
removed. See [the plan](docs/migration/raven-init.md).

## Verify a project

```text
$ raven verify --list          # what would run, what is skipped, what is unresolved
$ raven verify --jobs 4        # run it; `raven verify .` is the same
$ raven verify odin/lease      # only what lies below the path, and what that needs
$ raven lean bindings --all    # renew stale generated files (also codegen and extract-*)
```

`raven verify` finds the models (`*.qnt`), proofs and definitions (`*.lean`), checked-in
Lean bindings, Quint decoders (`raven.model.json`), extractions, replay programs and
checked-in traces from the files git tracks or does not ignore. Each
formal file ends as a part, as `skipped` with a reason or as `unresolved`; an unresolved
file or an empty result is a failure. Independent parts run at most `--jobs` at a time, each
with a private directory below `.raven/verify.*`; a failure stops only what needs it, and the
summary gives a log path per failure and the command that renews a stale file. Exit 0 all
passed, 1 failed, blocked, unresolved or nothing found, 2 usage or an invalid `raven.json`.
It builds without optimization. Project mode needs POSIX.

Without `raven.json` and without arguments the four starter steps run as before
(`raven verify --starter` runs them in any project). `raven init --verify` writes a
`raven.json` with each open question as a `skip` entry whose reason you fill in:

```json
{
  "version": 1,
  "odin_flags": ["-collection:lib=odin/lib"],
  "models": {"odin/s3/upload.qnt": {"invariant": "inv_all", "steps": 40, "verify": ["--backend", "tlc"]}},
  "replays": {"odin/ui/replay": {"models": ["odin/ui/table.qnt"], "flags": ["-define:SMALL=true"]}},
  "traces": {"tests/regression": "odin/ui/replay"},
  "lean": {"tests/oracle/Oracle.lean": {"root": "odin/ui/proofs"}},
  "bindings": {"tests/vectors/bindings.odin": {"lean": "odin/ui/proofs/Verified.lean"}},
  "extractions": {"specs/extracted/grid.qnt": {"flags": ["--fragment=advanced"]}},
  "skip": {"tests/broken": "negative fixtures"}
}
```

Models are simulated 1000 times with 60 steps and seed 12345; `verify` adds a model
checker. It runs no `odin test`, mutation controls or oracle programs. See
[the design](docs/migration/raven-verify.md).

Raven discovers replay programs that import `quint-odin` automatically. If your
program decodes ITF itself, put an unskipped, non-test `package main` source
directly in the replay directory and register that directory under `replays`
with a nonempty list of discovered Quint state machines.

```json
{
  "version": 1,
  "replays": {
    "tests/web_editor/receipt_replay": {"models": ["specs/receipt.qnt"]}
  },
  "traces": {"cases": "tests/web_editor/receipt_replay"}
}
```

```sh
raven verify --list
raven verify tests/web_editor/receipt_replay
raven verify cases
```

Raven builds the program once per verification and passes ITF file paths as
arguments. It invokes the program separately for each model's generated traces
and once for the sorted checked-in traces. The `traces` entry routes checked-in
files to a registered replay. A nonzero program status fails the replay and
Raven reports the child status and log path.

## Generate Quint and Lean from Odin

The same Odin package feeds both targets. Start with Quint for model checking.
The Quint path can run without building Lean proofs.

```text
mise run build:cli
raven-ir check examples/gate_controller
raven-ir obligations examples/gate_controller
raven-ir extract-quint examples/gate_controller -o specs/extracted/gate_controller.qnt
raven-quint check specs/extracted/gate_controller.qnt
raven-ir check-quint examples/gate_controller specs/extracted/gate_controller.qnt
quint verify specs/gate_controller_spec.qnt --main gate_controller_spec --invariant safe --max-steps 6
```

The independent driver supplies the input domain and safety properties.
This Apalache check covers six steps. The lamp timer uses TLC with a smaller
integer domain. Run `mise run test:extract` for both models, replay and mutants.

```text
raven-ir extract-lean examples/gate_controller -o proofs/extracted/GateController.lean
raven-ir check-lean examples/gate_controller proofs/extracted/GateController.lean
raven-lean prove proofs/GateControllerProofs.lean
```

Keep statements and proofs separate from generated definitions. Use the two
`check-*` commands in CI before regeneration to detect hand edits and stale
outputs. Run `mise run test:extract-lean` to compare execution, audit axioms and
check that source mutations invalidate specific proofs. The Lean kernel checks
the extracted definitions and theorems. Equivalence to native Odin depends on
the translation, compiler and runtime.

## Quint to Odin

```text
raven-quint check specs/counter.qnt
raven-quint verify specs/counter.qnt --backend tlc --invariant safe
raven-quint simulate specs/counter.qnt safe 10 30 42
raven-quint test specs/counter.qnt safe 10 30 42
```

The standalone Quint CLI ships with its runtime. Simulation and test use the
Rust evaluator. The last three arguments select trace count, step bound and
seed. Each run prints a fresh directory. Successful `test` runs remove their
trace files and their empty directory after replay when cleanup checks pass. Set
`RAVEN_QUINT_KEEP_ALL=1` to retain them. The printed directory locates retained
failed or incomplete test evidence. Simulation traces are retained. Cleanup
can also skip a successful run when its inventory or ownership is uncertain.
Old agent working copies and evidence can contain uncommitted work or failure
reproductions and must not be cleared wholesale. Use `raven-quint replay PATH.itf.json`
to repeat a trace or `raven-quint shrink PATH.itf.json NEW.itf.json` to save
the shortest failing prefix of a deterministic step mismatch.

The counter saturates at ten and resets to zero. In replay/main.odin, register
callbacks in a quint-odin Model parameterized by your state type. The selector
names a string field of each ITF state. The first operation must be init.
Callbacks consume inputs from the current row. The comparator checks the
independently computed state on every row. Use q.integer for signed 64-bit
integers including ITF #bigint. Other values are raw Odin JSON unions.
Set RAVEN_RUNNER to select another runner package. TLC checks the model.
Replay checks only the sampled executions of the implementation.

## Typed ITF drivers (Quint Connect style)

`quint-odin` decodes ITF strictly (`json_strict.odin`, `itf.odin`): duplicate
object keys, non-integer numbers, malformed `#bigint`, duplicate `#set`
elements or `#map` keys, unknown `#` sentinels and trailing data are errors.
Integers keep their exact text and convert with checked `to_i8` ... `to_u64`.
A `Trace` owns its values in an arena; call `destroy_trace`.

```text
raven-quint codegen examples/kv_lease/raven.model.json
raven-quint check-codegen examples/kv_lease/raven.model.json
odin build examples/kv_lease -out:.raven/kv_lease
```

The generator reads `quint typecheck --out` and writes typed `Expected` and
`Action` structs/unions plus decoders. Bind them in a `q.Driver` (see
examples/kv_lease and examples/counter_declarative) and call `q.run_cli`.
Failures name the step, action, kind (DECODE, ACTION_REJECTED, STATE_MISMATCH)
and each differing field. Boundary: offline replay of sequential traces; no
polymorphic types, operators in state, or temporal monitors; generated code
and decoders are trusted translators checked by mutation tests, not proofs.
Mutants: `-define:RAVEN_COUNTER_CAP=11` and `-define:RAVEN_KV_KEEP_EXPIRED=true`.

## Lean to Odin

```text
raven-lean prove proofs/Verified.lean    # warnings are errors, then the axiom audit
raven-lean bindings                      # regenerate lean-odin/lean.odin
raven-lean build                         # bindings must be current
raven-lean run                           # edge values for every export
```

`proofs/Verified.lean` exports six functions, each with a theorem over the
full input range: `raven_clamp` (UInt32), `raven_saturating_add_i32` (Int32,
result equals the mathematical sum clamped to the Int32 range),
`raven_checked_sub_u64` (UInt64, stops at 0), `raven_in_closed_range_i16`
(Int16, Bool result), `raven_abs_diff_u8` (UInt8, symmetric) and
`raven_align_up_usize` (USize, returns 0 for non powers of two or overflow).

ABI: Lean 4.36 erases Bool, UIntN and IntN to unsigned C types, so the
generator takes two sources and requires them to agree: the Lean-elaborated
type of every `@[export]` (read through the Lean elaborator by
`raven lean audit-file exports`) and the `LEAN_EXPORT` prototypes in the
generated C. Supported: UInt8/16/32/64, Int8/16/32/64, Bool, USize. Rejected
before anything is generated: Nat, Int, String, Array, Option, structures,
IO, closures, polymorphic arguments, Float, Unit, constants, duplicate export
names, modules without exports. Generated Odin wrappers bit-cast signed
values, send Bool as 0/1, panic on a Bool byte above 1, and panic when called
before a successful `raven_initialize()`.

The supplied runtime supports one independently initialized Lean library per
process. To combine several modules, initialize all of them through one
coordinator before ending Lean initialization.

`raven_initialize()` is guarded by `pthread_once` (repeated and concurrent
calls return the cached result) and `raven_is_initialized()` reports the
state. Calling exports from threads Lean did not attach is unsupported.

The axiom audit enumerates every declaration of the file in the Lean
environment and fails on `sorryAx`, custom `axiom`s, `Lean.ofReduceBool`
(`native_decide`), `Lean.trustCompiler` or any other axiom beyond `propext`,
`Classical.choice` and `Quot.sound`. A file without theorems fails too.

Other modules: set `RAVEN_LEAN_BINDINGS` (checked-in file), `RAVEN_LEAN_PACKAGE`
(Odin package), `RAVEN_LEAN_LIB` (library name), `RAVEN_LEAN_OUT` and
`RAVEN_LEAN_BIN`; the positional arguments are `[file] [odin-package]`. A
module must be standalone (no imports of other compiled user modules) and use
a relative alphanumeric path. The proofs cover the Lean definitions only; the
host, C compiler, `runtime.c`, FFI and memory management remain trusted.

## Quint x Lean x Odin transition contract

`specs/rate_limiter.qnt`, `proofs/RateLimiter.lean` and
`examples/rate_limiter/rate_limiter.odin` implement one token-bucket contract
(state `tokens, capacity, consumed, rejected`; actions Init, Refill, Consume,
Reset; saturating u32 counters). The Lean semantics are proved over all UInt32
inputs (invariant `tokens <= capacity` for every operation code, exact
accept/reject accounting, `consumed` grows only when a request fit, `rejected`
only when it did not). The Odin implementation never calls Lean.

```text
mise run test:contract
```

`quint-odin/contract.odin` replays real Quint traces: each step is decoded
once and run on the Odin state and on the compiled-Lean state, then
`ODIN != QUINT`, `LEAN != QUINT` and `ODIN != LEAN` are checked. A failure
names the diverging pairs and tags every field difference with its pair.
Three mutants (Odin-only, Lean-only compiled as a separate module, Quint-only
perturbed trace) each fail with their expected pair set, shrink to a minimal
failing prefix and pass again on the clean runner.
Boundary: TLC cannot represent 2^32-1, so TLC checks the same model scaled to
`MAX = 15` (exhaustive, 1156 states) and Apalache checks the real u32 width
only to a bounded depth; full-width claims rest on the Lean theorems.

## Odin to verification IR (`raven-ir`)

Odin is the source of truth. `raven-ir` parses real Odin with `core:odin/parser`
and lowers a strict fragment to one source-located, typed IR shared by the
Quint and Lean extractors.

```text
raven-ir check examples/gate_controller    # real `odin check`, then the fragment check
raven-ir dump examples/gate_controller     # canonical JSON IR (spans, types, guards)
raven-ir obligations examples/gate_controller
mise run test:ir
```

The default core fragment supports `bool`, `i8..i64`, `u8..u64`, enums with an explicit fixed-width
backing type, value structs (nested), untyped and typed constants, aliases of
those types, pure procedures, procedures with one leading `^State` parameter
(a state transformer `(State, args) -> (State, result?)`), `if`/`else if`/`else`,
exhaustive `switch` over enums and integers, local values, compound assignment,
calls between procedures of the package, `min`/`max`/`clamp` and integer
conversions. Integer arithmetic wraps unless the procedure carries
`@(raven_checked)` (or `raven-ir --checked`), which turns `+ - *` and unary `-`
into operations with an explicit `no_overflow` obligation. Integer conversions
still wrap to the destination width, so converting 256 to `u8` produces 0
even in checked mode. The operators `/ % << >>` always
carry their guards (`divisor != 0`, `MIN / -1`, `0 <= shift < width`).
Everything else is rejected with `file:line:col: error[CODE]` and never skipped:
imports, foreign code, globals, `context`, `defer`, `using`, loops, recursion,
heap allocation, `int`/`uint`, floats, strings, slices, arrays, maps, unions,
`any`, pointers other than the single `^State`, `&x`, aliasing of the state
pointer, non-exhaustive switches and unknown calls. Compile such code with
`-custom-attribute:raven_checked,raven_wrap`. The IR evaluator
(`ir/eval.odin`) defines the semantics and is tested against the native Odin
compiler for every operator and width. The front end is an unverified
translator; see `impl-plans/frontend.md` for the measured evidence and gaps.

Use `raven quint` and `raven lean` as aliases, or `raven verify` to run both. Standalone Quint verification with Apalache or TLC automatically selects a local endpoint; pass `--server-endpoint` (or `--serverEndpoint`), split or with `=`, to use your own. `--backend` accepts split or `=` forms; `tlc` and `apalache` use managed endpoints, while other explicit values pass through. Empty arguments, `help` alone, and exact `--help` or `--version` switches pass through. Controls are recognized before the first `--`; other arguments are forwarded unchanged.

### Advanced extraction

Use the same fragment selection for checking, generation, freshness checks
and vector generation. Start with the fixed-array update example.

```text
raven-ir check --fragment=advanced tests/parity_native/packages/01_fixed_arrays
raven-ir extract-quint --fragment=advanced tests/parity_native/packages/01_fixed_arrays -o .raven/grid.qnt
raven-quint check .raven/grid.qnt
raven-ir extract-lean --fragment=advanced tests/parity_native/packages/01_fixed_arrays -o .raven/Grid.lean
raven-lean olean .raven/Grid.lean
```

The advanced fragment adds fixed arrays, slice views, concrete generic
instances, restricted borrows and write-back, loops and recursion. Inspect
the accepted examples in `tests/parity_native/packages` and rejection cases
in `tests/adv_corpus`. Mutable arguments must be demonstrably disjoint.
A failed call must preserve the caller's state. For checking loop invariants
pass `--check-invariants` consistently to extraction and vector generation.

Quint needs a finite bound. Inspect `raven-ir bounds --fragment=advanced PACKAGE`
and provide `--quint-bound PROC=K` where needed. Reaching the bound while
more iterations are required yields `Bound_Exceeded`. A bounded run cannot
establish the result for larger inputs. Lean can also use a decreasing
measure for supported recursion. Advanced vector sampling retries costly
inputs with smaller values and records the retry in the generated file.
The sampling limit does not change the semantics of the program.

| Command | Evidence |
|---|---|
| `mise run test:advanced` | Frontend acceptance, diagnostics and evaluator checks |
| `mise run test:native` | Compiled Odin against an independent Python model |
| `mise run test:backends` | Core output stability and acceptance of advanced modules |
| `mise run test:advanced-quint` | Real Quint execution, native comparison and mutants |
| `mise run test:advanced-lean` | Lean examples, proof contracts, native comparison and mutants |

### Comparing native, Quint and Lean results

`mise run test:parity` uses generated native drivers on the same sampled
inputs as the two backends. The drivers and expectation files for shared
cases must match byte for byte. Each driver calls the actual Odin package
and records its result, final state and mutable argument values. Native
traps are run separately. A model-only fault, such as checked overflow
where Odin would wrap, is reported separately. The unbounded recursion
example requires a bound in Quint and exercises Lean's decreasing measure.

An expected division fault passes the differential test only when the
native process traps. For a silent trap, the signal must match the result
of a separate division probe built with the same compiler. This is evidence
of matching behavior, not a unique diagnosis of the signal. To prove the
absence of a fault, establish the generated `_no_fault` predicate on the
desired input domain. See `fault_mid_borrow_safe_iff` in
[BorrowedWritebackProofs.lean](tests/advanced_lean/proofs/BorrowedWritebackProofs.lean).

`mise run test:adversarial` also compares native calls directly with Quint
and Lean, checks rejection diagnostics and runs the self-verification suite
against deliberately weakened proofs and changed implementations.

To generate a driver for a supported advanced module, pass both
`--native PREFIX` and `--native-import COLLECTION:PACKAGE` to
`raven-ir quint-vectors` or `raven-ir lean-vectors`. The additional outputs
are `PREFIX.odin` and `PREFIX.expected`. A compiled driver accepts `all`
for in-domain calls or an individual vector number.

### Checking Raven itself

`mise run verify:self` checks that the Lean extraction of the production
Odin kernel in `ir/kernel` is current and proves the contracts in
`proofs/self/IrKernelProofs.lean`. Run `mise run test:self` for the full
kernel suite, including axiom checks, evaluation vectors and re-extraction
of changed Odin sources that must break the proofs.

The independent model in `proofs/self/IrSemantics.lean` proves properties
of short-circuit evaluation, fault propagation, state rollback and removal
of redundant guards and unreachable statements. `KernelLink.lean` connects
its arithmetic and commit rules to the extracted production kernel.
`NameFreshness.lean` proves that the modeled identifier allocator avoids
collisions. It also proves that distinct decimal suffixes produce distinct
names. This assumes the base Lean spelling and non-overflowing counters.
See [the semantic model and source review procedure](impl-plans/self-semantics.md).

The parser, lowering implementation, backends, compiler and native runtime remain trusted.
Differential tests and mutation tests help detect translation errors.

## Realistic stateful examples

Two examples run the whole pipeline from one Odin source: extraction to Quint,
Apalache against an independent invariant harness, replay of real Quint traces
on the compiled package, extraction to Lean, universal proofs, and re-extracted
mutants that each must be caught by every layer.

| Example | Odin source | Quint (generated, harness) | Lean (generated, proofs) |
|---|---|---|---|
| Tab focus with late completion | `examples/tab_focus` | `specs/extracted/tab_focus.qnt`, `specs/tab_focus_spec.qnt` | `proofs/extracted/TabFocus.lean`, `proofs/TabFocusProofs.lean` |
| Bounded three-pane layout | `examples/bounded_layout` | `specs/extracted/bounded_layout.qnt`, `specs/bounded_layout_spec.qnt` | `proofs/extracted/BoundedLayout.lean`, `proofs/BoundedLayoutProofs.lean` |

`tab_focus` has three tab slots with an epoch per load request. A completion
is applied only if it answers the tab's pending request, so a late completion
after a reload, a close or a reopen is dropped. The harness states `focus_valid`,
`closed_tab_never_focused`, `focus_total`, `stale_completion_ignored`,
`epoch_monotone`, `epochs_fresh`, `closed_is_blank` and `no_overflow`. The proofs
cover every slot, epoch and document version: `stale_completion_is_noop`,
`current_completion_applies`, `close_updates_focus_safely`,
`open_preserves_valid_focus`, `start_preserves_inv`, `epoch_monotone_*` and
`open_tab_fault_iff` (the only overflow is the epoch counter at the u32 maximum).

`bounded_layout` squeezes and then hides side panes until the panes and the
gaps between visible panes fit the viewport (all `u32`, with `u64` helpers and
one checked subtraction). The harness states `fits_viewport`, `collapsed_is_zero`,
`focused_pane_visible`, `main_keeps_minimum`, `bounds_respected` and `no_underflow`.
`relayout_spec` proves them for every viewport width, height, gap and drag
width, and `resize_total`, `init_total`, `toggle_total` and `drag_*_total` prove
that no transition faults.

```text
mise run test:examples        # both examples, every phase
mise exec -- python tests/stage9_examples.py check diff prove     # a subset
```

Apalache checks all tab focus actions to depth four. For the layout, Quint
enumerates all 3,200 two-step paths from eight initial states with twenty
choices at each step and checks safety at each prefix. Apalache separately
checks the gap regression with `gapInit` and `gapStep` to depth two.
For the same fixed 700 × 600 viewport with a gap of 300, run
`mise run verify:layout-induction` to prove that each attempt to show the
inspector restores the same safe layout, for any number of attempts.
This separate CI step checks the initial state and preservation by
`repeatToggle` using the production extraction and the same `edgeSafe`.
The Lean theorems cover the input domains stated above.
The mutants are `forget_request_epoch` and `close_loses_focus`
(tab focus) and `drop_gaps` (layout, an unsigned underflow when the viewport
is narrower than the gaps). Each one is rejected by Apalache with a named
invariant, by the native replay with a field diff (shrunk traces are kept in
`tests/regression`), and by a named theorem of the unchanged proof file.

## Boundaries and trusted base

Raven is not a port of either reference tool. Compared with Quint Connect it
replays sequential, offline ITF traces against typed drivers generated from
`quint typecheck`; it has no online step runner, no concurrent interleavings,
no polymorphic type parameters, higher-order operators or temporal monitors.
Compared with Aeneas it extracts a strict fragment of real Odin (fixed-width
integers, `bool`, value structs, enums, pure procedures and one `^State`
pointer, `if`/`switch`; the advanced fragment adds fixed arrays, bounded loops,
recursion with a measure and restricted borrows). Odin has no borrow checker, so
aliasing, effects, globals and unsupported types are rejected, never assumed
away.

Trusted: the host, the C compiler, the Odin compiler, Lean's kernel and
compiler, Quint (with its Deno runtime and Rust evaluator), Apalache and TLC,
`runtime.c` and the FFI, and the translators `ir/frontend`, `ir/lower`,
`ir/emit_quint`, `ir/emit_lean`, `cli/codegen*.odin` and `cli/bindings.odin`. The translators are
corroborated by differential vectors, by replay of real traces on native code
and by mutants, not proved. Model checking covers the bounded state space of
the harness. Theorems are about the extracted Lean text and the independent
statements written by a person: a weak statement passes, which is what the
mutants are there to expose. Every generated file carries a source hash and a
`check-*` command that `mise run test` enforces. Measured evidence and open gaps
are in `impl-plans/evidence.md`.

## Scaffold a project

Run ign inside an empty destination to keep the project metadata there.
Use the absolute path to your local odin-v1 template and your own release
repository and tap.

```text
ign checkout /absolute/path/to/ign-template/odin-v1 . --var PROJECT_NAME=my-odin-project --var GITHUB_REPOSITORY=user/repo --var HOMEBREW_TAP=user/tap
mise trust
mise install
mise run test
```

In Raven, run `mise run test:template` after reviewing the sibling
`../ign-template/odin-v1` checkout. Set `RAVEN_TEMPLATE` to use another
reviewed local template. This test temporarily trusts the generated
project's mise configuration, runs its test suite and checks both Lean
modules, both Quint models and the trace directory outside the project.

Disposable verification artifacts can be placed in a private run directory:

```sh
raven builds run -- your-test-command
```

The command exposes its directory as `RAVEN_RUN_DIR`, removes it on success,
and retains it on failure or when `RAVEN_KEEP_TEST_SCRATCH=1`.

Successful test suites remove their private scratch directory after closing their logs. Failed or interrupted runs retain their scratch for inspection; set `RAVEN_KEEP_TEST_SCRATCH=1` to retain successful runs too. Older scratch directories are not removed.

After a successful full replay, `raven quint test --after-replay PROGRAM [ARG...]` runs the program synchronously with `RAVEN_TRACE_DIR` set to the absolute trace directory. A failed consumer retains the traces and returns its exit status; successful cleanup still respects `RAVEN_QUINT_KEEP_ALL=1` and evidence checks.

Inside `raven builds run`, Quint simulation traces remain available until the outer command exits and are removed on success. Set `RAVEN_KEEP_TEST_SCRATCH=1` to retain the run, or `RAVEN_QUINT_KEEP_ALL=1` to retain simulation traces separately. Standalone simulations retain their traces.

Standalone `raven quint verify` and `raven-quint verify` prepare the configured build output links before verification and reject conflicting slots. The no-argument, `help`, `--help`, and `--version` forms do not prepare output.
