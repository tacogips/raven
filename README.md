# Raven

Proof-driven Odin starter for macOS with Xcode command line tools and mise.
Run from the project root. Review the configuration before trusting it.

```text
mise trust
mise install
mise run build:cli
bin/raven veil install
mise run test
```

Raven uses Quint's Rust simulator and the pinned Veil model checker. Use
`mise run verify` for the starter counter model, replay and native proof integration.
`mise run test` also checks failure handling. Use `mise run --jobs N test` to set how many test tasks run concurrently. The native Odin CLI and its three aliases live in ignored `bin/` on the mise PATH. Prefix commands with `mise exec --` outside an activated shell.

### Build Raven for a project

Build once for each pinned revision of the Raven submodule and install the binary and its aliases:

```sh
odin build vendor/raven/cli -o:size -out:vendor/raven/cli/raven-boot
vendor/raven/cli/raven-boot install bin
```

Raven runs often and is built once for each pin. In the migration measurements, `-o:size` made
`raven builds odin` more than twice as fast as `-o:none` and kept bounds checks. In a Raven
checkout, use `mise run build:tool DIR` with an absolute installation directory.

## Build output

Raven writes verification output directly to a per-checkout directory. The default
is `~/.builds/raven/<directory>-<hash>/`. The hash is the first 16 hex digits of
SHA-256 of the canonical checkout path. Same-name clones and worktrees have
distinct paths. Switching branches in place reuses the same directory.
The CLI binaries stay in ignored `bin/`.

This repository's `mise run build:cli` still prepares the legacy links.
`raven builds prepare` creates `.raven` pointing to the storage directory
and `_apalache-out` pointing to its `_apalache-out` subdirectory.

Set the user policy in `~/.config/raven/config.toml` or, if set,
`$XDG_CONFIG_HOME/raven/config.toml`. For example,

```toml
[build]
build-dir = "~/.builds/raven/{workspace-name}-{workspace-path-hash}"
```

A plain absolute parent directory also works. Raven adds the checkout
name and path hash automatically. Custom leaf patterns must include
`{workspace-path-hash}`. The environment override `RAVEN_BUILD_ROOT`
takes precedence. Run `raven home` at the checkout root to print the active
directory. It follows an existing `.raven` link, uses an existing local
`.raven` directory, or prints the configured destination before setup.
Use `raven home --create` to create the active output directory and print it.

```sh
output="$(raven home --create)" || exit 1
odin test replay -out:"$output/replay-tests"
```

| Variable | Meaning |
| --- | --- |
| `RAVEN_BUILD_ROOT` | Parent directory override for Raven output across checkouts |
| `RAVEN_OUTPUT_DIR` | Absolute path Raven gives its children for durable output in the current checkout |
| `RAVEN_RUN_DIR` | Absolute path of the private directory for a `raven builds run` child |
| `RAVEN_TRACE_DIR` | Absolute path of the trace corpus for a `quint simulate --after-simulate` or `quint test --after-replay` child |
| `RAVEN_COMPILE_SLOTS` | Optional per-user limit on concurrent compilations by participating callers |
| `RAVEN_COMPILE_SLOT_DIR` | Absolute directory of shared slot locks, default `~/.cache/raven/compile-slots` |
| `RAVEN_PROGRAM_STORE_MB` | Hard limit for published programs in MiB when set. The default is 2048 MiB and can be exceeded while at least 16 GiB is free, protecting programs used in the last four hours. |

With no explicit policy, an existing live link remains pinned when HOME
changes. A script that changes HOME can capture the output first or set
`RAVEN_BUILD_ROOT` before invoking Raven again. An explicit policy conflicts
with a real local `.raven` directory or a mismatched link. Inspect the active
directory with `raven home` and the configured destination with `raven builds path`.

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

A vendored checkout can use `raven home --create --project .` for direct
output and `raven builds prepare --project .` for tasks that write through
the legacy links.

Stop verification jobs before migrating an existing local output tree with
`raven builds migrate`. Migration refuses to combine two nonempty trees.
Once a project's tasks use the direct output directory, `raven builds unlink`
removes the two managed links and preserves their output. See the migration
steps for existing projects. [Direct output migration](docs/migration/raven-direct-output.md#11-what-a-project-changes-in-step-3)

The Lean-specific `RAVEN_LEAN_OUT` and `RAVEN_LEAN_OLEAN` settings
still override their respective defaults.

## Share compiled programs

```sh
raven builds odin test tests/layout -o:none -define:SMALL=true -- -tests:layout.wraps -threads:2 -seed:7
raven builds odin build tools/gen -o:none
raven builds odin build tools/gen -o:none -out:bin/gen
```

`test` runs the executable on every call and passes through its streams, signals
and exit status. Only the compilation is reused. Put test names, the requested
thread count and the seed after `--`. The runner caps the thread count to the
number of selected tests. If any requested test is missing, the command fails
before running a test. An Odin version with an unrecognized runner needs an
updated patch before accepting these options.

Raven checks source and import bytes, build tags, loaded files and directories,
collections, foreign and linker inputs, compiler identity, flags and the
compiler environment. It also uses the embedded Raven source identity described under
[verification reuse](#verify-a-project). It compiles each time when it cannot determine the inputs
or the inputs change during compilation. Raven trusts the compiler's bundled
LLVM and system libraries and frameworks identified by the platform release
and SDK. A failed compile publishes nothing. Use `--fresh` to compile again.
Use `--verbose` to see when Raven waits for another compilation and whether it
compiled or reused the program. The compiler receives the compiler and loader
settings that Raven keys, plus a small set of shell settings. Raven fixes
`LANG` and `LC_ALL` to `C.UTF-8` and `TZ` to `UTC` for compilation. The test
program receives the caller’s environment.

`--slots N` overrides `RAVEN_COMPILE_SLOTS`. Participating callers using the
same slot directory coordinate across projects. A caller using a limit of N
uses the first N slots. The store evicts the oldest eligible programs when
making room, with a default limit of 2 GiB. It protects running tests and
paths printed within the last hour. A build fails when protected objects
leave too little space. You can remove `program-store` from the Raven output
directory when all users of it are idle.

`build` prints the stored executable's absolute path. An executable that needs
libraries relative to its location, such as one using `@rpath`, can be copied
with `-out:FILE` to the caller's directory. Use an existing destination
directory. Raven replaces the copy by rename and prints FILE as given.

## Set up a project

```text
$ raven init           # in the project root, with or without git
$ raven init --check   # changes nothing; exit 1 when something is missing or stale
```

`raven init` prepares the output storage and writes one self-ignoring directory,
`quint-odin/`, with the files replays import. It records the SHA-256 of each file
in `quint-odin/.raven-support` and replaces or removes only files it wrote. The
other support files are embedded in the binary and published below
`support/` in the output directory on first use. A fresh project starts
without links. An existing layout keeps its links, and a root `.gitignore`
that names `.raven` opts in to link creation during init. Old copies of
Raven's sources are reported with what to move and are never deleted.

Projects with Raven pinned at `vendor/raven` can share the compiled CLI across
checkouts. Run `raven init --build-script` once and track the resulting
`scripts/build_raven.py`. Subsequent runs of `raven init` update the tracked
script when needed, and `raven init --check` reports a stale copy.

```toml
[tasks."build:raven"]
run = "python3 -B scripts/build_raven.py"
```

The bootstrap uses Python and Odin to look up or build Raven. It keeps compiled
programs in `shared/raven/v1` under the configured build root and installs a
private copy with its aliases in each checkout's `bin/`.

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
with a private directory named `verify.*` in the output directory. A failure stops only what needs it, and the
summary gives a log path per failure and the command that renews a stale file. Exit 0 all
passed, 1 failed, blocked, unresolved, over an enforced time limit or nothing found, 2 usage or an invalid `raven.json`.
It builds without optimization. Project mode needs POSIX.

Raven reuses passes when a part’s source, transitive inputs, options, relevant
environment and tool identities match a stored pass. The summary reports how
many parts ran and how many were reused. Use `--list` to see which parts would
run and which inputs differ from the latest stored pass. Use `--fresh` or
`RAVEN_VERIFY_FRESH=1` to run every part. Release checks and hosted CI use
fresh runs. You can safely delete `verify-store/v1` from the checkout’s
Raven output directory.

Linked worktrees of one Git repository share passes for Model, Codegen, Proof,
Definitions, Bindings, and Refute. A part stays with its checkout when its
inputs use a relative path outside the project, traverse a symbolic link, run
Lean code that can inspect its location, or need a checkout-local part.
Build, Replay, Extraction, Vectors, and Veil Check passes stay with their
checkout. Separate clones have their own stores. When `--list` finds a pass
from another worktree it adds `(passed in PATH)`. It also explains when an
otherwise shareable part stays with its checkout.

The shared store is private to the current user and lives at
`BASE/shared/PROJECT/v1` beside the per-checkout output directories. `BASE`
is `RAVEN_BUILD_ROOT` or the configured build root. When no verification
run is active, you can delete `BASE/shared/PROJECT`. Above 4096 records Raven
prunes older records toward 3072, keeping records used or stored in the last
seven days and the current run's keys. Stored products have a separate
512 MiB bound. A replay that needs missing traces reruns its model.

Lean proofs and definitions audit the artifact produced by their compilation.
Verify waits for an import's part to settle before starting its importer, then
shares a matching compiled module from the run or the pass store. Both the
source and artifact digests are checked, and the entry audit still checks all
imports. If a shared artifact is unavailable, the importing part compiles and
audits that source itself. Split Lean modules are published with their sidecars
and compiled locally by importers.

Among ready parts, verify starts the part with the longest estimated remaining
chain, using timings from earlier passes. You can delete `verify-store/v1/times`
to restore inventory priority among ready parts. Timings do not affect reuse.

Compiler settings such as `SDKROOT`, `CPATH`, and `ODIN_ROOT` affect keys
for parts that compile or link. `LEAN_*` and `ELAN_*` affect Lean parts.
`QUINT_*` affects Quint parts, with the evaluator identified by its files.
Loader settings such as `DYLD_*` and `LD_*` affect all reusable parts.
On macOS, `raven builds odin` and verify's Odin builds share a per-user SDK
and Apple toolchain memo. Raven checks the developer directory and SDK identity
before reuse and applies the resolved tools only to compiler children. Explicit
compiler and SDK choices keep their meaning.

Verify sets `LANG` and `LC_ALL` to `C.UTF-8` and `TZ` to `UTC`.
It removes `NODE_*`, `DENO_*`, and unrelated `ODIN_*` settings from
reusable tools and replays.

Raven stores traces and runners for replays that run every time, and saves a
missing product when a reusable dependency has to run again for a replay.
It compresses stored traces and checks the size and digest of the bytes it
restores. If a product cannot be restored, its model or build runs again.
`--list` checks product metadata without reading the contents.
The store allows 512 MiB per checkout, 64 MiB per stored product and
128 MiB per unpacked trace bundle. Raven names products that exceed their limit.

Both stores key on the sources and behavior settings embedded when Raven was
built. Rebuilding or moving Raven, or selecting a different optimization level
for Raven itself, preserves reuse when those inputs stay the same. The first
run after upgrading from executable-based keys repopulates both stores as needed.

An ordinary replay includes `*_test.odin` files and all their imports and
loads in its key. Test-only code can use additional compiler packages unless
it can run at startup, exports a symbol, or declares a name used by a live
file. Foreign declarations, vendor and shared imports, and syntax Raven cannot
classify also prevent automatic reuse. Mark test helpers `@(private="file")`
when they belong to one file. Programs built with `odin test` retain their
runtime input checks.

Lean proofs, definitions and bindings can contain interpolated terms and refer to
`IO` when their import closure cannot run code during compilation.
Raven checks the terms inside each interpolated string for external access.
Lean vectors run compiled code and still require sources without runtime input references.

Setup, Java model checks and parts with uncertain inputs run every time. For a
replay that reads files, set `replays.PATH.inputs` to the files or directories
it reads, relative to the project. Use `[]` if it only reads its traces. When
a replay needs this declaration, Raven prints JSON with its existing model and flag settings.
A declared replay receives the fixed locale, process basics (`PATH`, `HOME`,
`USER`, `LOGNAME`, and `TMPDIR`), loader settings, and the Raven settings
included in its key. Its log lists the names withheld from the child.
Raven trusts Lean, Veil and system library identities. Use a fresh run after editing
installed libraries in place without changing their identities.

At the end of a project run, Raven reports parts that exceed the default
300-second limit. Both elapsed time after slot acquisition and processor time
must exceed the limit for a part to count as slow. Parts that exceed only the
elapsed limit are reported as waiting. Reused results and tool setup are
excluded. A project opts into failing on slow parts by adding `"time": {}`.
Set `time.limit` to a whole number of seconds from 1 through 300 to tighten the
default. For an exception, use the part's printed label as the key under
`time.parts` and give it a higher limit and a non-blank reason. A label without
its parenthesized detail applies to parts with the same kind and path. Raven
reports a reason as stale below half the project limit. Use `--fresh` to
measure a previously stored pass. An enforced overrun removes that pass.

Before a random simulation, Raven reads Quint's typecheck output. The default
limit is 1,000 retried combinations. Raven checks how many combinations a
bounded probe exhausts when the step ends. It also checks how many retried
choices appear above a guard that does not read them, even when another
action can run. If the product is unknown, the simulation can still run
under the time limit.

Set `time.combinations` to a positive integer for the project. To override it
for one model, set `combinations` and a non-blank `reason` under
`time.parts["model PATH"]`. Raven checks the effective combination limit
when deciding whether to reuse a simulation pass.

Give every model that can end an idle action. Keep state values unchanged and
record an `"idle"` operation that replay accepts. Choose the action first and
choose values inside that action, after its guard. Set the step bound from the
longest useful run and include a step to exercise terminal idle. See the
[bounded model template](docs/templates/bounded_model.qnt).

Raven warns below 20 traces per second after at least 10 measured seconds.
It uses the smaller of the simulation's elapsed time and the process tree's
processor time, which reduces warnings due to CPU contention. The safety net
stops a model's process group at three times its effective time limit in
processor time, with an elapsed backstop four times that size. In
`time.parts`, use a model label with `stop` (seconds) or `rate` (0 disables the
rate warning) and a non-blank `reason`. These settings preserve completed
passes for reuse. Use `--fresh` when you want a new measurement. Keep Quint's
retry setting: a value of 0 ends a run at its first bad choice and explores less.

Without `raven.json` and without arguments the four starter steps run as before
(`raven verify --starter` runs them in any project). `raven init --verify` writes a
`raven.json` with time limits enabled and each open question as a `skip` entry whose reason you fill in.

```json
{
  "version": 1,
  "time": {"parts": {"model odin/s3/upload.qnt": {"limit": 480, "reason": "All retry states are required."}}},
  "odin_flags": ["-collection:lib=odin/lib"],
  "models": {"odin/s3/upload.qnt": {"invariant": "inv_all", "steps": 40, "verify": ["inv_all", "inv_order"], "refute": ["neverRetried"]}},
  "replays": {"odin/ui/replay": {"models": ["odin/ui/table.qnt"], "flags": ["-define:SMALL=true"], "inputs": ["odin/ui/fixtures"]}},
  "traces": {"tests/regression": "odin/ui/replay"},
  "lean": {"tests/oracle/Oracle.lean": {"root": "odin/ui/proofs"}},
  "bindings": {"tests/vectors/bindings.odin": {"lean": "odin/ui/proofs/Verified.lean"}},
  "extractions": {"specs/extracted/grid.qnt": {"flags": ["--fragment=advanced"]}},
  "skip": {"tests/broken": "negative fixtures"}
}
```

Models are normally simulated 1000 times with 60 steps and seed 12345.
`verify` lists the invariants to check together. `refute` lists the invariants
that must have a counterexample. A model's explicit `seed` applies to both
simulation and refutation. Without it, refutation uses seed 42.
Selecting a replay also selects freshness checks for its discovered local
decoder and Lean bindings. Quint models and decoder manifests require fresh
directly imported extractions, including imports through directory aliases or
with alternate casing on case-insensitive filesystems. Lean proofs and
definitions likewise require fresh directly imported Lean extractions.
`raven verify --list` shows the engine for
each check and counts the checks that require Java. Imports can supply the
configured init, step or invariant. An engine override belongs to the check
and requires a reason, for example
`"engine": {"name":"apalache","max_steps":8,"reason":"The grid is unbounded"}`.
Project verification covers the parts discovered from the formal sources.
[Project verification design](docs/migration/raven-verify.md)

## Check a Quint model

| Request | Engine |
| --- | --- |
| `raven quint verify MODEL --invariant safe` | Veil checks every reachable state and checks that partial operators have a value |
| `raven quint verify MODEL --invariants safe ordered` | One Veil checker for several invariants |
| `raven quint verify MODEL --max-steps 8 --invariant safe` | Apalache checks to depth 8 and requires Java |
| `raven quint verify MODEL --backend tlc --invariant safe` | TLC checks every reachable state and requires Java |
| `raven quint verify MODEL --backend veil …` | Quint's Veil options, with Raven's pinned installation and without Raven's definedness check |
| `raven quint refute MODEL neverFull` | Rust searches 20,000 samples of 60 steps with seed 42. Veil checks exhaustively if the simulator finds no violation |

For refutation, `--seed N`, `--sim-samples N` and `--sim-steps N` set the
simulator search. `--max-steps` belongs to verification.

The automatic verification path accepts `--main`, `--init`, `--step`, `--invariant` and
`--invariants`. `--max-steps` selects Apalache. Other options such as
`--temporal`, `--inductive-invariant`, `--tlc-config` and `--out` require
an explicit `--backend veil|tlc|apalache`. Use named invariants and actions.
Raven prints the engine and reason on stderr. Explicit engine calls pass
through Quint's output and exit status.

For an automatic check, the last stdout line is either
`holds safe: veil, 42 states` or `violated safe: veil, 7 states`.
A single-check violation includes its states before the result. `refute` also reports
the seed for a counterexample found by the simulator.

| Exit | `verify` | `refute` |
| --- | --- | --- |
| 0 | Invariants hold | Named invariant is violated |
| 1 | Named invariant is violated | The invariant holds |
| 2 | Usage or configuration error | Usage or configuration error |
| 3 | No verdict, with details on stderr | No verdict, with details on stderr |

Give `raven quint refute SPEC NAME [NAME ...]` several names to share a short
simulator search. Raven checks each unreached property with its full single
search and falls back to Veil when the simulator finds no violation. Project
verification keeps a separate stored pass per property.

`raven veil install` prepares Quint 0.35.1, Veil's Lean 4.35.0 environment,
and the Rust evaluator. Allow about 5 GB and several minutes to most of an
hour for setup. The install requires git, curl, Node.js and npm. Raven's own
Lean toolchain stays at 4.36.0. The shared cache defaults to
`~/.cache/raven/veil`, with a default limit of 5 GB for compiled checkers.
Set `RAVEN_VEIL_HOME` or `[veil] home` in `~/.config/raven/config.toml`
to choose another volume. Use a path without spaces or a plain-name link.
`RAVEN_VEIL_CACHE_GB` takes precedence over `[veil] cache-gb`.
`raven veil install --check` tests the pinned tools and reports readiness and
size without downloading. If it reports outdated Lean build settings, run
`raven veil install` once to update the workspace and rebuild cached checkers
on demand. The installer uses a private home for git and npm.
`raven veil clean` removes compiled checkers. `raven veil clean --all`
also removes the installation.

A small model's first Veil check took 7–38 seconds in testing, compared
with 3–12 seconds for TLC. Warm checks of small models took under a second.
TLC can suit hosted CI without a retained cache and projects that check a
few small models once. The repository retains Java for its Apalache layout
induction check and its explicit TLC CLI integration test.

### Move an existing project to Rust and Veil

1. Run `raven veil install`. Pin a Raven revision with the new commands.
2. For a finite model, replace a direct `quint verify` launcher with
   `raven quint verify MODEL --invariant NAME` and drop the step bound.
   Use `raven quint refute MODEL NAME` for witnesses and source mutants.
   In `raven.json`, replace argument arrays with invariant names.
3. If Raven reports an undefined use, fix the model or property. For instance,
   guard a lookup with key membership or use `put` when inserting a key.
   Give each key a single value before calling `setToMap`.
   Assign every state variable in the selected `init` and `step`, and keep
   reads of state variables out of `init`.
4. If Veil cannot translate the model, review its error. A local `val` binding
   before the `all` block can resolve assignments that read one another
   through a definition. Rename a record field called `mk`. If Lean reaches
   its recursion limit, split deep expressions or large actions. Quint
   0.35.0 translated 50 of 68 neighbouring models in the earlier measurement.
5. If the model keeps growing, give it its real limit or import it into a
   harness that counts steps. Veil can fully explore finite state graphs
   with enumerable choices. Exhaustive Veil searches have no time or state
   limit in Raven. Keep `--max-steps N` for a bounded Apalache
   check over unbounded or impractically large domains.
6. Use `--backend tlc` for a finite model when necessary. TLC can miss
   missing keys in `set` and `setBy`, out-of-range `replaceAt`, reversed
   `slice` bounds and failed `assert` calls. With negative numbers, TLC uses
   floor division and its corresponding remainder. Its remainder operator
   rejects negative divisors. Veil and the simulator truncate toward zero. TLC can also
   evaluate later disjuncts of an action guard after an earlier one succeeds.

Veil compiles and checks the same private copy of a model and its imports.
The engine line identifies a set `fold` when it occurs. An order-dependent
set fold can give different verdicts in Veil and the Rust simulator.

For example, this harness visits the reachable states of an imported queue
up to eight steps. The imported module supplies `init`, `step` and `safe`.

```quint
module queue_bounded {
  import queue.* from "./queue"
  var steps: int
  action init8 = all { init, steps' = 0 }
  action step8 = all { steps < 8, step, steps' = steps + 1 }
}
```

```text
raven quint verify queue_bounded.qnt --init init8 --step step8 --invariant safe
```

[Migration examples and engine rules](docs/migration/raven-veil.md)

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

`raven verify` shares a limit on active parts across checkouts. The default
uses five eighths of the logical cores and budgets 3 GiB per slot, with a
minimum of two and a maximum of 64. Each run defaults to the shared slot
count, capped at 64. Use `--jobs N` to set the per-run limit explicitly.
Set `RAVEN_VERIFY_SLOTS` to an integer from 1 through 1024 to override the
shared limit. The slot directory defaults to `~/.cache/raven/verify-slots`.
Set `RAVEN_VERIFY_SLOT_DIR` to an absolute path to use a different pool.
Waiting is reported on stderr and excluded from part durations.

### Update a project with a coding agent

Install Veil once per machine first. To keep one installation in a folder of
your choice, name it in `~/.config/raven/config.toml` instead of setting
`RAVEN_VEIL_HOME` in each project:

```toml
[veil]
home = "~/.builds/veil"
```

`raven veil install` also works outside a project if mise already holds
Quint 0.35.1. Then give the agent this instruction. It assumes the submodule
is at `vendor/raven`.

```text
Update this project to the current Raven (Rust simulator plus Veil instead of
Java) and reduce the number of Lean and Quint runs. Work in a separate git
worktree outside .raven. Do not stop running agents or change their files.

0. Is it ready?
   In vendor/raven:
     git fetch origin main
     git cat-file -e origin/main:cli/veil.odin
     git merge-base --is-ancestor HEAD origin/main
   If the second command fails, this Raven has no Veil support. If the third
   fails, the project uses a Raven branch of its own. In both cases stop and
   report.

1. Baseline
   With the old Raven, list every Quint model and Lean proof: check, engine,
   bounds, verdict, duration. Reuse existing logs that are newer than the files
   they cover. Run only what is missing.

2. Update
   - Move the submodule to origin/main and rebuild Raven with `-o:size`.
   - Veil is installed once per machine. Do not set RAVEN_VEIL_HOME in the
     project, and do not install, clean or move Veil. `raven veil install
     --check` must report "ready"; otherwise stop and report.
   - Raven commands write straight to the output directory. An existing .raven
     link keeps working. Scripts must take the path from `raven home` or
     RAVEN_OUTPUT_DIR and must not assume that .raven exists.
   - Checks that put Lean's whole bin folder on PATH make native builds use
     Lean's linker, which may not read the current macOS SDK. Expose only lean
     and lake.
   - If `.raven` or the output directory is cached between CI jobs, set
     `RAVEN_VERIFY_FRESH=1` there.

3. Check the models
   - Rule must hold: `raven quint verify SPEC --invariant NAME` (Veil).
   - Rule must be violated: `raven quint refute SPEC NAME`.
   - Read the exit code: 0 as expected, 1 not as expected, 2 usage, 3 no
     verdict.
   - Limit each search to three minutes, two heavy ones at a time.
   - No verdict or time limit: keep the old check, do not repeat the search,
     and list it. Never report it as passed.
   - A different verdict is a finding. Report it, do not adjust the model.

4. Java
   Remove it where Raven's engines give a verdict. Keep it only for a model that
   has none otherwise: started for that one check, ended right after it, with
   the reason written down.

5. Fewer runs
   Add these rules to AGENTS.md and adapt the workflow prompts to them:
   - While coding: odin check and the tests of the changed package.
   - Part finished: only the models and proofs of that part.
   - Review: read the logs; repeat only what is missing, failed or outdated.
   - Run `raven verify`. It reuses each pass whose inputs did not change and
     reports how many parts ran and how many were reused. Never edit or copy its store.
   - A line “cannot be reused” names the reason. If a replay reads files, list them
     under `replays.PATH.inputs` in `raven.json`. Write `[]` only after reading its code.
   - Release checks and hosted CI use `raven verify --fresh` or `RAVEN_VERIFY_FRESH=1`.
   - Complete test suite: once, before the merge.

6. Finish
   Never delete or weaken a check, invariant or bound. Have the change reviewed,
   run the complete test suite once, and commit locally. Do not push. Report:
   old and new verdict per model, remaining Java, checks without a verdict, and
   how many Lean and Quint runs are saved.
```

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
raven quint verify specs/gate_controller_spec.qnt --main gate_controller_spec --invariant safe
```

The independent driver supplies the input domain and safety properties.
Veil checks all reachable states. Run `mise run test:extract` for the gate controller and lamp timer, their replays and mutants.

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

Extraction records ordinary in-project sources with their on-disk spelling
relative to the checkout and preserves symlinks used to select a source.
Native vector generation rejects overlapping output names before publishing
artifacts. Equal repeated Quint bounds collapse into one entry. Conflicting
bounds fail before extraction.
See [extraction metadata and output files](docs/migration/ir-extraction.md).

## Quint to Odin

```text
raven-quint check specs/counter.qnt
raven-quint verify specs/counter.qnt --invariant safe
raven-quint simulate specs/counter.qnt safe 10 30 42
raven-quint test specs/counter.qnt safe 10 30 42
```

The standalone Quint CLI ships with its runtime. Simulation and test use the
Rust evaluator. The last three arguments select trace count, step bound and
seed. `check` accepts at most one specification. Each trace run prints a fresh
directory. Successful `test` runs remove their trace files and empty directory
after replay when cleanup checks pass. Set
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
Set RAVEN_RUNNER to select another runner package. Veil checks the model.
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
`Action` structs/unions plus decoders. It honors `RAVEN_TOOL_QUINT` and preserves
existing regular decoder files when their contents match. Bind them in a
`q.Driver` (see examples/kv_lease and examples/counter_declarative) and call
`q.run_cli`.
Failures name the step, action, kind (DECODE, ACTION_REJECTED, STATE_MISMATCH)
and each differing field. Boundary: offline replay of sequential traces; no
polymorphic types, operators in state, or temporal monitors; generated code
and decoders are trusted translators checked by mutation tests, not proofs.
Mutants: `-define:RAVEN_COUNTER_CAP=11` and `-define:RAVEN_KV_KEEP_EXPIRED=true`.

Direct replay borrows caller-owned traces and uses private temporary storage for
callbacks. Returned failures own their diagnostic fields. See [replay allocation
ownership](docs/migration/replay-ownership.md).

## Lean to Odin

```text
raven-lean prove proofs/Verified.lean    # warnings are errors, then the axiom audit
raven-lean bindings                      # regenerate lean-odin/lean.odin
raven-lean bindings --check              # compare with checked-in bindings
raven-lean build                         # bindings must be current
raven-lean run                           # edge values for every export
```

Bindings, build, and run audit a single captured Lean source and generate C
from those same bytes. A native build checks that the checked-in bindings match
both the audited export types and the C prototypes. For an explicit Odin
package, pass it to `build FILE ODIN_PACKAGE` or `run FILE ODIN_PACKAGE`.
See [Lean drivers](docs/migration/lean-drivers.md#lean-bindings-and-native-builds).

The audit checks kernel replay and rejects custom axioms, `sorry`,
`native_decide`, `@[implemented_by]`, `@[extern]` and `@[csimp]`.
Raven reuses the compiled audit after checking its bytes. It interprets the
same Lean program if the native compiler or executable fails.
`RAVEN_LEAN_AUDIT_DIR` overrides the default `~/.cache/raven/lean-audit`.
Both shared directories can be deleted while no Raven command is using them.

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
Veil checks all 1,156 reachable states of the rate limiter with the real u32 width.
The Lean theorems quantify over every UInt32 input.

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

Use `raven quint` and `raven lean` as aliases, or `raven verify` to run both. Standalone Quint verification with Apalache or TLC automatically selects a local endpoint; pass `--server-endpoint` (or `--serverEndpoint`), split or with `=`, to use your own. `--backend` accepts split or `=` forms; `tlc` and `apalache` use managed endpoints, and `veil` uses the pinned installation. Empty arguments, `help` alone, and exact `--help` or `--version` switches pass through. Controls are recognized before the first `--`; other arguments are forwarded unchanged.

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
against deliberately weakened proofs and changed implementations. The
individual tasks are `test:adversarial-cli`, `test:adversarial-itf`,
`test:adversarial-bridge`, `test:adversarial-frontend`, `test:adversarial-quint`,
`test:adversarial-lean`, `test:adversarial-advanced`, `test:adversarial-backends`,
`test:adversarial-scratch` and `test:adversarial-self`.

To generate a driver for a supported advanced module, pass both
`--native PREFIX` and `--native-import COLLECTION:PACKAGE` to
`raven-ir quint-vectors` or `raven-ir lean-vectors`. Choose a vector output
path distinct from `PREFIX.odin` and `PREFIX.expected`. A compiled driver accepts `all`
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
Veil against an independent invariant harness, replay of real Quint traces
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

Veil checks all reachable tab focus and bounded layout states, including
the separate gap-boundary machine. The Quint layout test enumerates 3,200
paths and checks safety at every prefix.
Run `mise run verify:layout-induction` to check that every attempt to show
the inspector preserves the same safe layout at a 700 × 600 viewport with
a gap of 300. The induction check uses the production extraction for the
initial state and for preservation by `repeatToggle`.
The example suite checks that `forget_request_epoch`, `close_loses_focus`
and `drop_gaps` each violate a named Quint invariant, produce a field
diff in native replay and fail a named Lean theorem. The minimized traces
are in `tests/regression`.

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
compiler, Quint (with its Deno runtime and Rust evaluator), Veil, and any explicitly selected checker,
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
mise run build:cli
bin/raven veil install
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

After a successful simulation, `raven quint simulate --after-simulate PROGRAM [ARG...]` runs the program with the same environment once Raven has verified trace ownership and inventory. The consumer runs synchronously. Its failure status passes through and Raven retains the traces. See [simulation consumers](docs/migration/custom-replay.md).

Inside `raven builds run`, Quint simulation traces remain available until the outer command exits and are removed on success. Set `RAVEN_KEEP_TEST_SCRATCH=1` to retain the run, or `RAVEN_QUINT_KEEP_ALL=1` to retain simulation traces separately. Standalone simulations retain their traces.

Standalone `raven quint verify` and `raven-quint verify` prepare the configured build output links before verification and reject conflicting slots. The no-argument, `help`, `--help`, and `--version` forms do not prepare output.

### Shared test programs and formal ownership

Add a `tests` object to `raven.json` to prepare a shared Odin test program for
each set of compiler flags. Its `roots` list selects the search directories.
Its `programs` object maps names to `flags` and an optional `main` package. Put
duplicate package names and incompatible packages in `apart` with a reason.

```sh
raven builds tests --list
raven builds tests
raven builds tests --run
raven builds odin test tests/layout -vet -o:none -- -tests:layout.wraps
```

A matching request runs its package's tests in a fresh process. A focused
request builds the small package if its shared program is missing or stale.
Use `RAVEN_SHARED_TESTS=off` to force small programs or `require` to diagnose a
missing shared program for a matching request. In an opted-in project,
macOS and Linux runners also check that the selected tests finished.

`raven builds tests --run [NAME...]` prepares each program and runs all its
packages in one process. It is faster than one request per package when the
tests themselves are short. Packages it leaves out are named on stderr. Tests
of different packages run at the same time in that process, so list a package
that changes process-wide state in `apart`.

Use `raven formal places --json` to populate `outside` in `raven.json`.
Give each counted key a `reason` of `tamper`, `coverage`, `control` or
`release` and a short `why`. Add helper names or paths to `starters` when
their calls launch a formal tool. Run `raven formal places` to check the
declared counts.

```sh
raven verify specs/counter.qnt proofs/Verified.lean
raven formal require model specs/counter.qnt --samples 1000 --steps 60 and proof proofs/Verified.lean
```

`formal require` checks the plan and the stored passes for the current
inputs. Run `raven verify` first, in the same output environment.
`--planned` checks the plan alone for cases such as replays that cannot
declare their runtime inputs. See `raven formal --help` for the seed, run,
witness, proof and replay selectors.
