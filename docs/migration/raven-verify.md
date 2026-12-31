# Step 3: `raven verify` runs the formal work of a project

Status: implemented (section 15 records differences and open points). Base commit `e76cd54ea06e16ae5833a13e4af3f0ca466cb51a`.
Steps 1 and 2 are described in [raven-init.md](raven-init.md) and [raven-native.md](raven-native.md).
This text replaces section 12 of raven-init.md.

Goal: in a project, `raven verify` finds the models, proofs, bindings, generated files and replays, runs all of
them, and says what it found, what it skipped and what it could not decide. An empty result is an error.

There is no Rust reference. The reference is the behaviour at the base commit.

## 1. Verified gap

| Gap | Place |
| --- | --- |
| `raven verify` runs four fixed starter steps and stops at the first failure | `cmd_verify`, `cli/main.odin` |
| It ignores its arguments: `raven verify odin/typo` runs the starter steps and can pass | `case "verify"` in `dispatch`, `cli/main.odin`; recorded as case R14 in `tests/adversarial/cli/run.py` |
| Only `raven lean build` compares checked-in bindings, one file per call, and it then compiles C and an Odin program | `cmd_lean`, `cli/lean.odin` ("Review ABI changes") |
| Library, package, proof and destination of a bindings file live only in environment variables of the caller | `RAVEN_LEAN_LIB`, `_PACKAGE`, `_BINDINGS`, `_OUT` in `cli/lean.odin` |
| `raven quint test` builds the runner in every call; the default runner uses the shared path `.raven/replay` | `run_with_runner`, `cli/quint.odin` |
| `raven lean build` writes the shared names `.raven/raven.c`, `.raven/raven.odin` | `cli/lean.odin` |
| No command knows all generated files of a project | none exists |

The motive is confirmed in one surveyed project: a commit "Renew the Lean bindings of the image and region vectors for the pinned
Raven" repaired two files after a pin moved. All five checked-in bindings files that the survey compared are current
for the binary of the base commit today.

## 2. User journey

```text
$ raven verify --list
model        odin/lease/lease.qnt (simulate 1000x60, 3 runs)
proof        odin/lease/proofs/Lease.lean
bindings     odin/lease/bindings.odin (from odin/lease/proofs/Lease.lean)
build        odin/lease/replay
replay       odin/lease/replay (odin/lease/lease.qnt)
skipped      odin/lease/old.qnt: kept as history
not searched vendor/other: another checkout; run raven verify there
raven verify: 5 parts, 1 skipped, 0 unresolved

$ raven verify --jobs 4
...the same inventory, then one line per finished part:
ok      proof odin/lease/proofs/Lease.lean (2.9 s)
FAIL    bindings odin/lease/bindings.odin (3.1 s)
...
raven verify: 4 passed, 1 failed, 0 blocked, 0 unresolved, 1 skipped
failed bindings odin/lease/bindings.odin: exit 1, log .raven/verify.k3v9x2ab/003-bindings/log.txt
  renew: raven lean bindings --all odin/lease/bindings.odin
$ raven lean bindings --all
updated odin/lease/bindings.odin
$ raven verify odin/lease
```

### 2.1 Which meaning `raven verify` has

| Call | Meaning |
| --- | --- |
| `raven verify`, no `raven.json` in the working directory | the four starter steps with the same children, order and exit code as today, then nothing else. One new line on stderr before them: `raven: no raven.json: only the starter steps run; raven verify . checks the project` |
| `raven verify`, `raven.json` present | the whole project |
| `raven verify PATH...`, `--list`, `--jobs N` | the project mode, with or without `raven.json`. `raven verify .` is everything |
| `raven verify --starter` | the starter steps, also when `raven.json` exists; no other argument is allowed and no note is printed |
| `raven verify --help` | usage on stdout, exit 0 |

This repository gets no `raven.json`, so `mise run verify` and the first step of `mise run test` do not change.

**One deliberate incompatibility.** An operand was ignored; now it selects, and one that does not exist gives exit 2 and
runs nothing. Case R14 is changed to that. A selection that is silently ignored is the fault this step removes.
None of the four surveyed projects passes an operand.

### 2.2 Exit codes and output

| Exit | Meaning |
| --- | --- |
| 0 | at least one part passed, including reused passes, and nothing failed or is unresolved |
| 1 | a part failed or was blocked, something is unresolved, or nothing was found |
| 2 | usage, a missing selected path, or an invalid `raven.json`; nothing ran |
| other | the code of `raven builds prepare`, unchanged |

stdout holds the inventory, the progress lines, the counts and the failure list; stderr holds only usage and `raven: ...`
errors. Progress is in the order of completion, everything else in plan order. `(2.9 s)` is the only part of the text that
depends on time, and the random directory name the only other varying text. Blocked parts are listed as
`blocked KIND PATH: needs KIND PATH`. Nothing found: `raven: nothing to verify under SELECTION`.
`--list` prints the inventory and pass reuse decisions without writing storage links or records.
It may query tool versions and exits 1 when something is unresolved or nothing was found. If models were only simulated, the counts are followed by
`note: N models were simulated only; "verify" in raven.json adds a model checker`.

## 3. Discovery

### 3.1 Files

The working directory is the project root. Candidates are the files git tracks plus the untracked files it does not ignore
(`git ls-files -z -s` and `git ls-files -z -o --exclude-standard`). Without a `.git` in the directory or an ancestor, the directory
tree is walked instead. A `.git` with a missing or failing git is an error, never a fallback.

Never searched: names starting with a dot, `_apalache-out`, linked directories, and nested checkouts (gitlinks, directories with
their own `.git`). Each nested checkout is named as `not searched`. Formal files in dot directories are named as one `skipped` line per top
dot directory. A tracked file that is absent from disk is ignored.

### 3.2 What becomes a part

Comments and strings are removed by a real scanner for each language before any word is recognised.

| Source | Part |
| --- | --- |
| `*.qnt` | main module: the one named like the file, else the only one, else unresolved. `init`, `step` and `safe`: simulate, plus every `run` without parameters. `init`, `step`, no `safe`: unresolved. Only `run`s: run them. Otherwise typecheck only, and the inventory says so |
| `*.lean` with the word `theorem` | `proof`: warnings are errors, then the axiom audit |
| other `*.lean` | `definitions`: compiled and audited with the rule for definitions (`raven lean olean`) |
| `*.odin` starting `// Generated by raven-lean bindings from LIB.exports.json` | `bindings`. The library is LIB, the package its `package` line, the proof the Lean file that shares most `raven_*` export names; a tie or no shared name is unresolved |
| `raven.model.json` | `codegen`: `raven quint check-codegen` |
| `*.odin` starting `// Code generated by raven-quint codegen` that no found manifest produces | unresolved |
| `*.qnt`, `*.lean` with a `raven-ir extract-*` header | `extraction` (freshness) and `vectors` (section 5.3), besides the row above. The header gives source and options; a missing source is unresolved |
| directory with a non-test `package main` Odin file that imports `quint-odin` or has a nonempty `replays.models` entry | `build` and `replay` |
| the same import in another package or only in tests | `skipped: imports quint-odin but is no program; raven verify runs no odin test` |
| `*.itf.json` | a `replay` of checked-in traces: below a replay directory, or its `#meta.source` is exactly the path of a model that exactly one replay serves; else unresolved, one line per directory |
| `quint-odin/.raven-support` | `setup`: `raven init --check` |

The model of a replay, by the first rule that applies. A *machine* is a model that is simulated or has runs.

1. An entry of `replays` in `raven.json`.
2. A `raven.model.json` in the replay directory: its `spec`, relative to the root as in `raven quint codegen`. The decoder of the runner is
   generated from that model, so nothing in the text of the runner may override it. A `spec` that is no machine found is unresolved, never a reason to guess on.
3. The paths ending in `.qnt` that its non-test sources name, comments included here, resolved from the root, the replay directory and its
   parent, each file counted once. One existing file: that one. Several: the only machine among them.
4. No existing file is named: the only machine in the replay directory, or if there is none, in its parent.

Anything else is unresolved, also several named files with no machine or more than one. The runners of `examples/tab_focus`, `gate_controller` and `bounded_layout`
name both the state machine and the extracted module in comments; rule 2 decides them, and rule 3 would give the same answer.

The Lean root: the nearest ancestor directory of a file from which all its non-standard imports (first component not `Init`, `Std`,
`Lean`, `Lake`) resolve. No such imports: its own directory. No directory resolves them all: unresolved.

**Unresolved is a failure.** Every formal file ends in exactly one of: part, skipped, unresolved. Nothing disappears.

### 3.3 `raven.json`

The current configuration and tool rules are in [the Veil migration](raven-veil.md#8-raven-verify-raven-init-and-ravenjson).

Optional, at the project root. It holds only what the sources do not say.

```json
{
  "version": 1,
  "time": {"limit": 240, "parts": {"model odin/s3/upload.qnt": {"limit": 480, "reason": "All retry states are required."}}},
  "odin_flags": ["-collection:lib=odin/lib"],
  "models": {
    "odin/s3/upload.qnt": {"invariant": "inv_all", "steps": 40, "verify": ["inv_all"], "refute": ["neverRetried"]},
    "odin/ui/table.qnt": [{}, {"init": "initTable", "step": "stepTable"}, {"main": "gate"}]
  },
  "replays": {"odin/ui/replay": {"models": ["odin/ui/table.qnt"], "flags": ["-define:SMALL=true"]}},
  "traces": {"tests/regression": "odin/ui/replay"},
  "lean": {"tests/oracle/Oracle.lean": {"root": "odin/ui/proofs"}},
  "bindings": {"tests/vectors/bindings.odin": {"lean": "odin/ui/proofs/Verified.lean"}},
  "extractions": {"specs/extracted/grid.qnt": {"flags": ["--fragment=advanced"]}},
  "skip": {"tests/broken": "negative fixtures of tests/check.py"}
}
```

- `main`, `init`, `step` and `invariant` select the simulation module, actions and property. `runs` replaces the inferred
  run names with a regular expression. `samples`, `traces`, `steps` and `seed` are positive integers and default to 1000,
  100, 60 and 12345 respectively for simulation. An explicit `seed` also applies to named runs and `refute`. When omitted,
  named runs use 12345 and refutation uses 42. When the file has several model entries, replays use the first for trace generation.
- `verify` names the invariants that must hold together. `refute` names invariants that each need a counterexample. When either
  list is present, Quint resolves the names, including imports. Without an explicit simulation invariant, Raven uses a local
  `safe` unless it is listed in `refute`, then the first invariant in `verify` if available.
- A check uses Veil and checks definedness by default. An explicit `engine` object names `veil`, `tlc` or `apalache` and
  records a nonempty `reason`. Apalache also requires `max_steps`. The override applies to `verify` and takes Quint's exit
  status directly. Refutation starts with the Rust simulator and falls back to automatic Veil when sampling finds no violation.
- `time` enables failure when a part exceeds its limit in both wall time after slot acquisition and child processor time.
  The ordinary limit defaults to 300 seconds and accepts an integer from 1 through 300. Part entries need a higher
  limit and a non-blank reason. The printed full label wins over a kind-and-path label without the detail.
  Unknown labels are rejected for whole-project runs. Existing files without `time` report overruns while retaining
  their previous exit status. Reused parts, blocked parts and tool setup are excluded from timing verdicts.
- `odin_flags` and `flags` are for collections and defines of the project. Raven's own attributes need no entry (section 5.3).
- `skip` names a file or directory and needs a non-empty reason, which is printed. `traces` accepts a file or directory; the longest match wins.
- Errors with exit 2, all of them reported: not strict JSON, a repeated key, an unknown key at any level, another `version`, a wrong type, an
  empty reason, a path that is absolute, contains `..`, or names nothing of the right sort. An entry that matches nothing cannot go unnoticed.
- `raven init --verify` writes the file when it is absent and touches nothing else: `{"version": 1, "time": {}}` plus a `skip` entry with an **empty** reason
  for each unresolved path. Because an empty reason is refused, the generated file never turns an open question into a pass.
  It prints `created raven.json` and one line per open question, or `kept raven.json`; exit 0. It cannot be combined with `--check`.
  Plain `raven init` and `--check` keep their output.

### 3.4 Selection

Operands are files or directories below the root. A part is selected when its own path or one of its inputs (model, proof, source, trace, replay
directory) lies below an operand; the parts it needs come with it. `skipped`, `unresolved` and `not searched` lines are limited to the
selection as well. `raven.json` is always checked as a whole. Absolute paths and `..` are usage errors.

A replay build requires the discovered decoder manifest and Lean bindings in its Odin package directory, including when only
a checked-in trace is selected. Quint model execution, checks, refutation and decoder generation require freshness checks for
the model itself and any generated Quint files it directly imports. Raven joins and normalizes import paths as Quint does before
matching files by filesystem identity. Raven also normalizes a decoder manifest's spec path before matching, and codegen uses
the operand from the manifest. Directory symlinks and alternate casing on a case-insensitive filesystem can therefore identify the
same discovered file. Lean proofs and definitions require freshness checks for extracted modules they import directly.
An unresolved freshness prerequisite is included in the consumer's inventory and makes verification exit 1. These prerequisites
leave unrelated generated files and vector tests outside the selection unless they match an operand themselves.

## 4. Invariants

Invariant 5 now uses a private directory under the active output directory.
See [Direct output migration](raven-direct-output.md).

1. **Nothing vanishes.** The inventory is a partition of the formal files found. Zero parts is exit 1.
2. **No failure is lost.** Exit 0 means every planned part has the state passed.
3. **Bound.** At most `jobs` parts run. A part starts only after all it needs have passed; if one of those fails it is blocked, never run.
4. **Goes on.** A failure stops only what depends on it.
5. **Private output.** Each part writes only below its own directory in `.raven/verify.<random>/`. Exceptions: the IR worker, built once before
   its users; `_apalache-out`, where Quint makes its own directory for each run; and the uniquely named scratch directories that the existing
   commands make and remove below `.raven`.
6. **One build per binary.** A replay package is compiled once per call, `-o:none`, whatever number of models and traces it serves.
7. **Sources are never written** by `verify`; only the `--all` renewal commands and `init --verify` write into the project.
8. **Evidence.** Every failed part keeps its directory with a complete log. Directories of passed parts are removed once nothing needs them, all of
   them unless something failed; `RAVEN_KEEP_TEST_SCRATCH=1` keeps everything.
9. **Exact repair.** A stale generated file names the command that renews it, and that command makes the same part pass.

## 5. Execution

### 5.1 Processes

`verify` uses no threads. Each step is one child process, started with an argument array, `/dev/null` as stdin and stdout and stderr appended to the
`log.txt` of the part, after a line `$ PROGRAM ARG...`. Most children are this same binary (`os.get_executable_path`), so the behaviour of every
existing command is reused and each child has its own memory and environment.

Before the pool, in the parent: `build_paths("prepare")`, `use_mise_lean()` when a Lean part exists, `make_directory_temp(".raven", "verify.")`.
Removed from the environment of children: `RAVEN_LEAN_SRC`, `_OLEAN`, `_BINDINGS`, `_PACKAGE`, `_LIB`, `_OUT`, `_BIN`, `RAVEN_RUNNER`, `RAVEN_RUNNER_BIN`,
`RAVEN_RUN_DIR`, `RAVEN_TRACE_DIR`, `RAVEN_IR_NO_ODIN_CHECK`. Tool overrides, `RAVEN_BUILD_ROOT`, `RAVEN_SPEC_ROOT` and `RAVEN_ODIN_FLAGS` stay.

`--jobs N` accepts 1 to 64; default the smaller of 4 and the number of cores.
Project mode needs POSIX, as `raven builds run` does; on Windows it fails with that message before doing anything. `--starter` works there.

### 5.2 Tool parts

The current configuration and tool rules are in [the Veil migration](raven-veil.md#8-raven-verify-raven-init-and-ravenjson).

`tool quint` runs a five-line model to warm the Rust evaluator. Veil checks depend on `tool veil`, which checks the pinned
installation. Explicit TLC and Apalache checks depend on `tool tlc` and `tool apalache`, respectively. Each tool warms its own backend.
`tool worker` builds the IR worker before extraction.

### 5.3 Steps of each part

`R` is this binary, `D` the directory of the part, `M` a model, `[..]` optional. All paths are relative to the root.

| Part | Needs | Steps |
| --- | --- | --- |
| setup | | `R init --check` |
| tool worker | | `R ir build-worker` |
| tool quint | | write `D/warm.qnt`; `quint run D/warm.qnt --backend rust --invariant safe --max-samples 1 --max-steps 1 --seed 1 --verbosity 1` |
| tool tlc, tool apalache | | write `D/warm.qnt`; `R quint verify D/warm.qnt --backend tlc\|apalache --invariant safe --max-steps 1` |
| tool veil | tool quint | `R veil install --check` |
| extraction | tool worker | `R ir check-quint\|check-lean FLAGS --module NAME SOURCE FILE` |
| bindings | | for each local import: `R lean olean ROOT/I.lean`; then `R lean bindings --check PROOF`. Environment: `RAVEN_LEAN_SRC=ROOT`, `_OLEAN=D/olean`, `_OUT=D/out`, `_LIB`, `_PACKAGE`, `_BINDINGS=FILE` |
| codegen | Quint freshness checks | `R quint check-codegen MANIFEST` |
| proof | Direct Lean extraction freshness checks | `R lean prove FILE` with `RAVEN_LEAN_SRC=ROOT`, `RAVEN_LEAN_OLEAN=D/olean` |
| definitions | Direct Lean extraction freshness checks | `R lean olean FILE` with the same two |
| model | tool quint, Quint freshness checks | `R quint check M`; simulated: `quint run M --main X --init I --step S --invariant V --max-samples N --max-steps K --seed Z --backend rust --verbosity 1`, and when a replay in the plan uses it `--n-traces T --out-itf D/random/{seq}.itf.json`, then exactly `T` files; with runs: `quint test M --main X --match '^(a\|b)$' --backend rust --seed Z --out-itf D/runs/{test}.itf.json`, then exactly one file per run (with a `runs` expression: at least one) |
| check | its backend tool, Quint freshness checks | `R quint verify M --main X --init I --step S --invariants A B ...` with optional engine override |
| refute | tool quint, Quint freshness checks | `R quint refute M NAME --main X --init I --step S [--seed Z]` |
| build | local decoder and bindings freshness checks | `odin build PACKAGE -out:D/runner -o:none IR_ATTRIBUTE ODIN_FLAGS FLAGS` |
| vectors, Quint | extraction | copy FILE to `D/NAME.qnt`; `R ir quint-vectors FLAGS --module NAME SOURCE -o D/NAME_vectors.qnt`; `quint test D/NAME_vectors.qnt --main NAME_vectors --match 'vec_.*' --backend rust` |
| vectors, Lean | extraction | `R lean olean FILE` (root: its directory, `RAVEN_LEAN_OLEAN=D/olean`); `R ir lean-vectors FLAGS --module NAME --import STEM SOURCE -o D/Vectors.lean`; `lean -DwarningAsError=true D/Vectors.lean` with `LEAN_PATH` the absolute `D/olean` |
| replay of a model | build, model | `RUNNER TRACE...`: the sorted traces of `D/random` and those of `D/runs` that hold state, `D` being the directory of the model part |
| replay of checked-in traces | build | `RUNNER TRACE...`: all of one runner, sorted |

Quint vectors also need `tool quint`. `NAME` is the module or namespace in the file. `FLAGS` come from the header: `// cli-bounds: P=K ...` gives `--quint-bound P=K` for each;
`// faults:` or `-- fragment: advanced` gives `--fragment=advanced`; `invariants: checked` or `check-invariants: true` gives `--check-invariants`;
`overflow-default: checked` gives `--checked`. `flags` of `raven.json` are added. A header with an unknown option line fails as stale, never as current.

`IR_ATTRIBUTE` is the constant of `cli/ir.odin`, `-custom-attribute:raven_checked,raven_wrap`. The replay of an Odin-first package imports sources with these attributes, and the compiler refuses them
without the flag. It changes nothing for other packages, and a project that already passes the same or another `-custom-attribute` in its flags still compiles (both tried).

**Runs without state.** For a run that is only an assertion (`run layoutExhaustiveTest = assert(...)` in `specs/bounded_layout_spec.qnt`) Quint writes a trace with `"vars":[]` and one state without fields. There is nothing
to apply to native code, and a strict runner rightly refuses it. So a trace in `D/runs` whose `vars` is an empty array is not given to the runner:

- Only that exact form is left out. A trace that is not JSON, or has no `vars` array, fails the replay part.
- The run itself still counts: `quint test` must pass and write its file, and the count is taken before anything is left out.
- The log of the replay names each one: `not replayed: NAME.itf.json has no state variables`.
- If no trace remains, the replay fails with `no trace with state variables`; a runner is never started without a trace.
- `D/random` and checked-in traces are never filtered.

Checked by hand at the base commit: the three Odin-first replays built with the flag accept their 100 random traces of the row above (seed 12345), and `bounded_layout` fails with `Missing_Field` on the trace
of `layoutExhaustiveTest`; both vector rows on `examples/tab_focus` (exit 0), `check-lean` with `--module IrKernel`, `quint test` with an anchored `--match` and one
ITF file per run (8 of 8), and that `quint test` without a match exits 1. The simulation row took 9.4 s and the runs 3.9 s for one real model of a surveyed project.

Ready parts start in plan order. Setup and tools come first, followed by bindings, extraction, codegen, proof, definitions, build,
model, check, refute, vectors and replay. Parts of the same kind are ordered by path, with tools ordered by prerequisite.

### 5.4 Renewal

| Command | Writes |
| --- | --- |
| `raven lean bindings --all [PATH...]` | every checked-in bindings file |
| `raven quint codegen --all [PATH...]` | the files of every manifest |
| `raven ir extract-quint --all [PATH...]`, `extract-lean --all [PATH...]` | every checked-in extraction |

They use the same discovery, `raven.json` and selection, run one item after another in a private directory, go on after a failure, print `updated P` or `current P` by comparing
bytes before and after, and exit 1 when one failed, one of that kind is unresolved, or none exists. `--all` must be the first operand; today it is refused, so no caller changes.

`raven lean bindings --check [FILE]` is the present `bindings` with the present environment, but it compares instead of writing: same text exit 0; otherwise the `diff -u` output of
`lean build` and `stale: FILE; renew it with raven lean bindings --all FILE`, exit 1. A missing file is stale.

## 6. Packages and public API

New package `formal` (directory `formal/`). It imports only `core:` and does no input or output. It is apart from `cli` because the replay and unit tests must run
discovery and scheduling without a process, and `package main` cannot be imported. `support` publishes files and has no use for it.

### `formal/scan.odin`

```odin
package formal

// lifetime: every string below borrows the scanned text; arrays live in the given allocator.
Quint_Module :: struct {name: string, actions, values, runs: []string} // runs: without parameters
scan_quint :: proc(text: string, allocator: mem.Allocator) -> (modules: []Quint_Module, err: mem.Allocator_Error)

Lean_File :: struct {theorem: bool, exports: []string, namespace: string} // exports: names raven_*
scan_lean :: proc(text: string, allocator: mem.Allocator) -> (file: Lean_File, err: mem.Allocator_Error)

Odin_File :: struct {
	package_name: string,
	imports_quint: bool,
	bindings_library: string,  // "" when it is no generated bindings file
	link_names: []string,
	codegen: bool,
	models: []string,          // words ending in .qnt, comments included
}
scan_odin :: proc(text: string, allocator: mem.Allocator) -> (file: Odin_File, err: mem.Allocator_Error)

Extraction :: struct {found: bool, source: string, flags: []string}
scan_extraction :: proc(text: string, allocator: mem.Allocator) -> (e: Extraction, err: mem.Allocator_Error)
```

### `formal/discover.odin`

```odin
Source_Kind :: enum {Quint, Lean, Odin, Manifest, Trace, Support}
Source :: struct {
	path: string,              // relative, slash separated
	kind: Source_Kind,
	text: string,              // Quint, Lean, Odin
	imports: []string,         // Lean: module names, from parse_import in cli/lean.odin
	quint_inputs: []string,    // filesystem matches for a manifest spec and direct Quint imports
	model, prefix: string,     // Manifest: spec and prefix; Trace: #meta.source
}

Model_Config :: struct {main, init, step, invariant, runs: string, samples, traces, steps, seed: int, verify: []string}
Replay_Config :: struct {path: string, models, flags: []string}
Path_Pair :: struct {path, value: string}
Flag_Config :: struct {path: string, flags: []string}
Model_Entry :: struct {path: string, configs: []Model_Config}
Config :: struct {
	odin_flags: []string,
	models: []Model_Entry,
	replays: []Replay_Config,
	traces, lean_roots, bindings, skip: []Path_Pair,
	extractions: []Flag_Config,
}

Part_Kind :: enum {Setup, Tool, Bindings, Extraction, Codegen, Proof, Definitions, Build, Model, Check, Refute, Vectors, Replay}
Tool :: enum {None, Worker, Quint, Veil, Tlc, Apalache}
Part :: struct {
	kind: Part_Kind,
	path: string,              // what the inventory names
	detail: string,            // text in parentheses, "" for none
	inputs: []string,          // for the selection
	after: []int,              // indexes of parts, always smaller than its own
	tool: Tool,
	config: Model_Config,      // Model, Check: complete, defaults filled in
	runs: []string,
	simulate, traces: bool,
	lean: bool,                // Extraction, Vectors: Lean, else Quint
	module, source, root, library, package_name: string,
	imports, flags, files: []string, // files: checked-in traces
	renew: string,             // "" or the exact command
}
Finding :: struct {path, reason: string}
Plan :: struct {parts: []Part, skipped, unresolved: []Finding}

// Pure. problems are errors of config against sources; when there are any, plan is empty.
discover :: proc(sources: []Source, config: Config, selection: []string, allocator: mem.Allocator) -> (plan: Plan, problems: []Finding, err: mem.Allocator_Error)
```

### `formal/schedule.odin`

```odin
State :: enum {Waiting, Running, Passed, Failed, Blocked}
Schedule :: struct {
	states:  []State,          // owned
	after:   [][]int,          // lifetime: borrowed from the caller until schedule_destroy
	jobs:    int,
	running: int,
}
// ok is false for jobs < 1, an index in after that is not smaller than its part, or no memory.
schedule_make :: proc(after: [][]int, jobs: int, allocator: mem.Allocator) -> (s: Schedule, ok: bool)
schedule_destroy :: proc(s: ^Schedule, allocator: mem.Allocator)
// The first waiting part whose needs all passed, now Running; ok is false when none may start.
schedule_next :: proc(s: ^Schedule) -> (part: int, ok: bool)
// ok is false, and nothing changes, unless part is Running. A failure blocks all that waits for it, also indirectly.
schedule_finish :: proc(s: ^Schedule, part: int, passed: bool) -> (ok: bool)
schedule_settled :: proc(s: Schedule) -> bool
```

### `cli`

| File | Holds |
| --- | --- |
| `cli/verify.odin` | `cmd_verify(args: []string) -> int`, `verify_starter() -> int` (the present body), arguments, inventory and summary text |
| `cli/verify_sources.odin` | `project_sources() -> (sources: []formal.Source, outside: []formal.Finding, code: int)`: git or walk, reading, ITF and manifest fields |
| `cli/verify_config.odin` | `read_verify_config() -> (config: formal.Config, found: bool, code: int)`; parses with `json_parse` of `quint-odin`, which already refuses repeated keys, non-integers and trailing data |
| `cli/verify_steps.odin` | `part_steps(part: formal.Part, plan: formal.Plan, dirs: []string, raven: string) -> []Step`, pure |
| `cli/verify_run_posix.odin`, `cli/verify_run_windows.odin` | `run_plan(plan: formal.Plan, dir: string, jobs: int) -> []Part_Result` |
| `cli/renew.odin` | `cmd_renew(kind: formal.Part_Kind, lean: bool, args: []string) -> int` |

```odin
Step :: struct {
	argv, env: []string,       // argv empty: no process
	write_path, write_text: string,
	copy_from, copy_to: string,
	count_dir: string,         // after the process: the number of *.itf.json there
	count: int,                // -1: at least one
	runner_traces: []string,   // directories whose sorted *.itf.json are appended to argv at start
	run_traces: string,        // the same for D/runs, without traces whose vars is empty; "" for none
}
Part_Result :: struct {state: formal.State, code: int, seconds: f64, log: string}
```

`cli` may import `formal`, `support`, `quint-odin` and `ir/args`; `formal` imports none of them.

## 7. Ownership and failure paths

Everything in `cli` lives in the command arena, whose allocator ends the process on failure. `formal` returns allocation errors, and tests give it their own arena. The parent holds for each
running part the process and nothing else that must be freed: it opens the log, starts the child and closes its own descriptor at once, on every path.

The loop: start parts while `schedule_next` returns one; then wait for any child with a blocking `waitpid(-1)`, repeated after `EINTR`; map the process to its part; start the next step or call
`schedule_finish`; repeat until `schedule_settled`. The parent has no other children at that time. A pid that belongs to no part is an internal error that ends the run with exit 1.

| Situation | Result |
| --- | --- |
| Program missing or not startable | the part fails with 127 or 126, the reason is in its log |
| Child killed by a signal | 128 + signal, as everywhere |
| Log or directory cannot be made | the part fails; the summary names the path |
| `waitpid` fails | the run ends with exit 1 and names all parts still running |
| Interrupt from the terminal | reaches the whole foreground group; parent and children end; `.raven/verify.*` stays |
| Two `raven verify` at once | separate directories; the IR worker is published by rename as before |
| Removal of passed output fails | reported on stderr, exit 1: the state of the disk is not what the summary says |
| `raven.json` changes during a run | not seen; it is read once |
| Path with spaces | works; argument arrays only |
| No trace with state is left for a replay, or a trace of a run is unreadable | the replay part fails; the reason is in its log |
| Trace set incomplete | the model part fails with `Incomplete trace set: found N, expected T` in its log |

There is no time limit for a part. The present commands have none, and a wrong limit would turn slow proofs into failures.

## 8. What the model establishes

The scheduler is a state machine whose faults (a lost failure, a missed dependency, a stuck queue) are silent, so it gets a Quint model, `specs/verify_schedule.qnt` (appendix A): six parts, two
jobs, with a direct and an indirect dependency and one part with two needs. Veil checks all 212 distinct states for `safe`. The three controls `neverSettled`, `neverBlocked`
and `neverFull` are violated as required. 200 random traces of at most 30 steps (seed 42) all end settled: 197 with a failure, 190 with a blocked part, 125 with a full pool, 3 without a failure. A replay drives the real `formal.Schedule` through the traces.

The model covers one graph. A unit test covers all graphs of four parts (section 9, F6). Discovery is text analysis without state or arithmetic that would justify Lean; tests carry it. Neither model nor
replay covers processes, `waitpid` or the file system; the cases P6 to P9 do.

## 9. Acceptance tests

Expected values are literals written from the rules above or computed by Python, never output of `raven verify`.

`formal/formal_test.odin` (`odin test formal`):

- F1 Quint scanner: words in comments and strings, two modules, runs with parameters, a `safe` in the other module.
- F2 Lean scanner: nested comments, `theorem` in a string and in a comment, `@[export n]`, `@[inline, export n]`, `attribute [export n]`, and the command `export Foo (bar)`.
- F3 headers: every flag row of 5.3; bindings and codegen headers; a header not at the start is none.
- F4 discovery: one table per row of 3.2, including each unresolved case, and the whole selection rule. The model of a replay has a case for each rule and
  for its refusals: manifest beside two named machines; manifest whose `spec` is missing or no machine; a machine and a library named; the same file named by two paths; two machines named; nothing named.
- F5 partition: for the table of F4, every formal source is in exactly one of parts, skipped and unresolved.
- F6 scheduler, exhaustive: all 64 graphs of four parts, all 16 outcomes, jobs 1 to 4, and every order of completion. An oracle in the test computes the final states from graph and outcomes alone:
  a part fails or passes by its outcome if all needs passed, else it is blocked. The bound and the needs are checked at every start.
- F7 `schedule_finish` on a part that is not running, bad graphs and jobs 0 are refused.
- F8 `discover` and `schedule_make` with an allocator that fails at allocation 1, 2, ...: an error with an empty result every time.

`tests/project_verify.py` runs independent cases in at most two workers, each in a scratch project below `.raven` with a space in its path.

- P1 a real project: copies of `examples/kv_lease`, `examples/gate_controller`, `examples/tab_focus`, `counter`, `replay`, their specs, extractions and proofs, `proofs/Verified.lean`, `lean-odin/lean.odin`; `raven init`;
  `raven.json` that names the model of `replay` and gives `specs/counter.qnt` a Veil check. The test compares `--list` with a literal inventory, requires exit 0, then checks the run directory was removed and the git status is unchanged.
- P2 changes one generated line each in `lean-odin/lean.odin`, an extraction and a decoder. Each stale file fails and reports its renewal command.
  Selecting a consuming model and a saved replay trace pulls in their freshness checks. The stale inputs block their dependents while an independent model passes.
  Running the printed commands restores the original bytes and both selections pass. Consumer-only selections fail with an unresolved finding when
  an extraction source, a replay binding's Lean export or a replay decoder's manifest is missing. An independent replay still passes.
- P3 empty: an empty directory, a directory without formal files, and a selection without them exit 1; a missing path exits 2.
- P4 every unresolved case and an unlisted new bindings file make the run fail although all parts pass.
- P5 `raven.json`: one case for each error of 3.3, all errors of one file reported together, nothing started, exit 2. `init --verify`: created once, kept twice, and its result is refused until the reasons are filled in.
- P6 bound: with fake tools that record start and end, 12 proofs and `--jobs` 1, 3 and 5 overlap at most and at least once exactly that often. The fakes wait for each other through files, not for a time.
- P7 goes on: fakes fail one proof, one model and one build; all independent parts still run, the replay is blocked and never started, three logs exist and hold the text of the fake.
  TLC and Apalache each run their own warm-up. A failure in either warm-up blocks only that backend's check.
- P8 one build: a replay package with two models and checked-in traces starts `odin build` once, with `-o:none`, `IR_ATTRIBUTE` and without `-o:speed` or `-o:minimal`.
- P9 private output: no two parts share an output path; `RAVEN_LEAN_OUT` and the others in the caller's environment do not reach the children; a child killed by a signal gives 128 + signal.
- P10 selection: a model path selects its replay and build; a replay directory selects its model; an unrelated failing proof is not run.
- P11 the starter meaning: with fakes, the children of `raven verify` without `raven.json` and of `--starter` with one equal the list recorded in `tests/adversarial/cli/expected.json` for R13; the note is on stderr only.
- P12 without git, with git and an ignored formal file, with a nested checkout, and with a `.git` whose git fails.
- P13 `python` first on `PATH` records and fails: no command of this step starts it.
- P14 trace coverage of the replay (`--after-replay`): at least one full pool, one blocked part, one settled run with a failure and one without.
- P15 runs without state: a copy of `examples/bounded_layout` with its specs, without `raven.json`. `raven verify examples/bounded_layout` exits 0; with `RAVEN_KEEP_TEST_SCRATCH=1` the log of the replay names
  `layoutExhaustiveTest.itf.json` as not replayed and its command line holds the 100 random traces only. With fakes: a run trace with variables does reach the runner; a model whose only runs are assertions fails its replay
  without starting the runner; a run trace without `vars` fails.
- P16 and P17 exercise explicit replay registration, real ITF decoding,
  source boundaries and selection. [Custom replays](custom-replay.md)
- P18 checks a second invariant violation, refutation failures and missing
  Veil readiness with a recording Quint. A recording refute child verifies that the project forwards seed 777 and omits the flag when no seed is configured.
- P19 configures an imported harness for a custom Odin replay. The Rust
  simulator produces the trace and finds the refutation witness. The
  automatic Veil check distinguishes a hold, a violation and undefinedness.
- P20 selects only a model whose direct import reaches an extraction through
  a directory alias, alternate casing where the filesystem permits it, a
  leading slash or parent traversal normalized by Quint.
  Stale and unresolved extractions fail verification. After renewal, the Rust
  simulator rejects the changed Odin behavior.
- P21 selects an aliased decoder manifest and a checked-in trace that depends
  on it. Both selections report stale and unresolved extractions.
- P22 selects a Lean proof and a definition that directly import an extraction.
  A stale extraction blocks both while an unrelated proof passes. A missing
  extraction source is reported, and the original theorem fails after renewal.

Mutation controls. Each copies the needed packages to a scratch tree, changes one place with the exactly-once rule of `tests/replace_once.py`, and must fail in the named way; the unchanged copy passes first.

- M1 `schedule_finish` no longer blocks indirect dependents: F6 fails and the replay reports a step mismatch.
- M2 `schedule_next` ignores `jobs`: F6 and the replay fail.
- M3 `discover` drops unresolved findings: F5 and P4 fail.
- M4 `bindings --check` always reports the same text: P2 fails.
- M5 the exit code counts only the last failure or ignores blocked parts: P7 fails.
- M6 `raven quint refute` must find a counterexample for each of the three reachability controls.
- M7 the filter for runs without state is removed: P15 fails.
- M8 rule 2 of the replay model is removed: the F4 case with two machines named beside a manifest fails.

### Task

```toml
[tasks."test:project-verify"]
depends = ["build:cli"]
description = "raven verify for projects: discovery, schedule model, native replay, stale files, selection and mutants"
run = [
  "odin test formal -vet -o:none -out:.raven/formal-unit -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
  "python -B tests/java_free.py bin/raven quint verify specs/verify_schedule.qnt --invariant safe",
  "python -B tests/java_free.py python -B tests/project_verify.py replay",
  "python -B tests/java_free.py python -B tests/project_verify.py",
]
```

`project_verify.py replay` runs, with `RAVEN_RUNNER=tests/verify_schedule/replay`, `bin/raven quint test specs/verify_schedule.qnt safe 200 30 42 --after-replay PYTHON -B tests/project_verify.py coverage`.
Add `"test:project-verify"` to `depends` of `[tasks.test]`.

## 10. Files

| File | Change |
| --- | --- |
| `formal/scan.odin`, `formal/discover.odin`, `formal/schedule.odin`, `formal/formal_test.odin` | new |
| `cli/verify*.odin`, `cli/renew.odin` | new, section 6 |
| `cli/main.odin` | `cmd_verify` moves to `cli/verify.odin`; the dispatch passes its arguments; one usage line |
| `cli/lean.odin` | `bindings --check` and `--all`, usage |
| `cli/quint.odin`, `cli/ir.odin` | `--all` as first operand, usage |
| `cli/init.odin` | `--verify` |
| `specs/verify_schedule.qnt`, `tests/verify_schedule/replay/main.odin`, `tests/project_verify.py` | new |
| `tests/adversarial/cli/run.py`, `tests/adversarial/cli/expected.json` | case R14; `formal` in the bootstrap copy |
| `tests/cli/main.odin`, `tests/native_helpers/mutants.py`, `tests/init_run.py` | `formal` where `support` is copied as an input of the binary; no assertion changes |
| `mise.toml` | the task, the dependency, `formal/*.odin` in `sources` of `build:raven`, one line in `verify:packages` |
| `README.md`, `ODIN-PACKAGES.md`, `docs/migration/raven-init.md` | a short section each; section 12 of raven-init.md points here |

Do not touch the skills: they are mirrored and other work may be pushed.

## 11. The four surveyed layouts

Read only, by the discovery rules above written as a separate script. "Lines" are the command lines of `mise.toml`; "formal" are those that call `raven lean|quint|ir`, `quint` or `raven verify`.

| | soko | emaki | bukko | gekko |
| --- | --- | --- | --- | --- |
| Models: found / simulated without configuration | 10 / 6 | 117 / 113 | 137 / 129 | 44 / 43 |
| Lean files: proofs / definitions | 7 / 0 | 130 / 27 | 130 / 22 | 56 / 16 |
| Bindings files | 1 | 1 | 3 | 0 |
| Replay programs matched / not | 4 / 2 | 92 / 11 | 87 / 15 | 27 / 4 |
| Lean files without a root | 0 | 5 | 2 | 0 |
| Checked-in traces: usable `#meta.source` / all | 8 / 14 | 31 / 53 | 11 / 32 | 1 / 1 |
| Formal lines / all lines | 42 / 98 | 327 / 1622 | 474 / 2500 | 25 / 193 |
| Tasks that are only formal / all | 8 / 31 | 11 / 223 | 8 / 229 | 2 / 66 |

A project therefore needs `raven.json` entries for a few dozen items at most, although it has up to 400 formal files. The counts are of files, not of passing checks: no project was run.
The rules for a manifest and for several named files came after the count. They change none of it: one replay of the four projects (in gekko) names several existing files, two of them machines, so it stays
unresolved, and every manifest names the model its runner names. No model with `init` in the four projects has a run that is only an assertion.

What the command replaces and what it does not:

- **soko.** All formal lines except the proof, model and traces of the vendored HTTP client, which is another checkout: `raven verify` runs there. Entries needed: `inv_all` for `sigv4.qnt`, the model of `replay`, the six regression traces.
  Not covered: `odin test` packages that read traces through `-define:XML_ITF_COUNT`, TLS and loopback tests, dependency rules.
- **emaki.** The proof, typecheck, simulation, run and replay lines, about a fifth of the file; the tasks stay because they also run native tests. Entries needed: eleven replays (most in `workspace_host`, `pdf_bridge`
  and `video_pass`), five Lean oracles that take modules from several roots, and deliberately altered traces. One replay imports `raven:quint-odin` and needs `odin_flags`. Not covered: mutation controls, the oracle programs compared with native code,
  generated bindings of `editable_lasso` that are not checked in, and the formal calls inside Python drivers, which repeat the same checks and can be thinned out in step 4.
- **bukko.** The same kinds of lines, again about a fifth; its two bindings files outside `lean-odin` are found without configuration, which is the case that went unnoticed. Entries needed: four models without `safe`, fifteen replays,
  second configurations such as `initTable`, traces without `#meta`. Not covered: loops over seeds (one seed is run), window and database tests, SQLite bindings, publication.
- **gekko.** `mise.toml` calls few formal commands itself; most proofs and models are run by `check.py` files. The command covers those files, which no single task does today, but removes only about an eighth of the lines. Entries needed: three replays
  beside several models and one that reads three. Not covered: GPU, window and image tests, source mutants, exported oracles.

In all four, `verify`, `prove`, `replay`, `model` and `verify:lean` can go; `build` and `run` of the starter are builds and stay the choice of the project. The large remainder of each file is native testing, which is not formal work.

## 12. Implementation instructions

1. Read the odin-safety guide and the skills odin-coding, odin-package-design and raven-quint. Run the prebuild type check after every edit and build only what you run.
2. Write `formal/schedule.odin` and its tests F6 and F7. `schedule_finish` marks blocked parts in one pass from lower to higher index; that is complete because needs have smaller indexes.
3. Copy appendix A to `specs/verify_schedule.qnt` and run the Veil check and refutation controls. Use `q.Model` for the replay, following `tests/init/replay/main.odin`. `init` makes the schedule of the graph with jobs 2. `start` calls `schedule_next` and requires
   `arg`, `pass` and `fail` call `schedule_finish`. Compare all six states, `running` and the number of failed parts after each step.
4. Write `formal/scan.odin`. One scanner per language yields words and single bytes and skips comments and strings; Lean comments nest; an unterminated comment ends at the end of the text. In Quint take declarations only at depth one of a
   module and ignore a word after a dot. Keep word bytes above 127 inside Lean names. Then F1 to F3.
5. Discover extractions before their consumers, and bindings and manifests before replay builds. Build with local indexes and convert `after` once, when the order is final. Then F4, F5 and F8.
6. Write `cli/verify_sources.odin`. Read `.odin` files once; keep those with a generated header or a `quint-odin"` import and all non-test files of the directories of the latter. `parse_import` and `read_manifest` are reused, not copied. An ITF file that is not JSON has no
   source. Then `cli/verify_config.odin`; collect all problems before returning 2.
7. Write `cli/verify_steps.odin` from the table in 5.3 (use the constant `IR_ATTRIBUTE`, do not repeat its text), and `cli/verify_run_posix.odin`. Use `env_with` after removing the listed variables. Open logs for appending. Reuse the status decoding of `wait_exit_code`: move it to a small procedure that both call.
   The Windows file only fails.
8. Write `cli/verify.odin`; move the present `cmd_verify` body unchanged to `verify_starter`. Dispatch: `--starter` alone; no arguments and no regular file `raven.json`: note, then starter; otherwise project mode. A `raven.json` that is a directory or a dangling link is an error with exit 2.
9. In `cmd_lean` handle `bindings --all` and `bindings --check` before the test for the Lean file. `--check` follows the `bindings` path up to `bindings_text` and then compares, sharing the block that `build` uses; the texts of `build` stay byte-equal.
   In `cmd_ir` and in the codegen case intercept `--all` before any parsing. Write `cli/renew.odin`; it calls `use_mise_lean` and `build_paths("prepare")` once.
10. `cli/init.odin`: `--verify` as in 3.3, written with `publish_exclusive`; it prepares no storage and writes no `quint-odin`.
11. Fixtures: search the tests for lists that copy `support` with `cli` and add `formal`. R14 becomes exit 2 with no recorded calls; leave every other expected result alone. If R13 or R15 to R22 change, the code is wrong, not the test.
12. `mise.toml` as in sections 9 and 10; the `verify:packages` line is `python "$deps" formal --forbid cli --forbid ir --forbid quint-odin --forbid support`.
13. Write `tests/project_verify.py` with the standard library and the conventions of `tests/init_run.py`: remove `RAVEN_*`, set `RAVEN_BUILD_ROOT` and `HOME`, resolve real tools first, a time limit for each child, one line per case. Compile each mutant once.
14. README: a section "Verify a project" with the journey, the exit codes, the format of `raven.json` and the renewal commands. `ODIN-PACKAGES.md`: why `formal` is separate.
15. Run in the foreground: type check, `verify:packages`, `test:project-verify`, `test:cli`, `test:helpers`, `test:lean`, `test:quint`, `test:examples`, `verify:init`, `test:native-helpers`, `python tests/adversarial/cli/run.py`, and the safety check against the base commit.
    Tasks that share no output may run at the same time, at most three. Report each result with its log and name everything that did not run.
16. Finally run `raven verify --list examples specs proofs` and `raven verify examples/tab_focus proofs/Verified.lean` in this repository and record what they print and how long they take.

## 13. Gekko gaps and duplication

None: no window, GPU, text or input code. Seen duplicated between Emaki and Bukko, for step 4: `scripts/raven-setup.py`, `scripts/raven_workflow.py`, `scripts/check_odin_parity.py`, `scripts/check_modes.py`, `scripts/odin-build.py`, the starter files (`examples`, `specs/counter.qnt`,
`tests/regression`), and in many packages a `check.py` that runs the same sequence of typecheck, runs, simulation, proof and replay that `raven verify` now runs.

## 14. Deliberately open

- `odin test` packages, mutation controls and oracles that compare Lean output with native code. They are project programs without a common form.
- Several seeds per model, and unbounded model checking by default: most models of the projects are too large, so `verify` in `raven.json` asks for it and the summary says what was only simulated.
- A time limit for a part, a result cache, and machine-readable output.
- Linked Raven sources of another version than the running binary are not detected.
- A process that ends the parent alone, by SIGTERM or SIGKILL, leaves the running children to finish by themselves, as with every raven command today.
- Windows; and Linux needs a run.
- `raven.json` in this repository and in the projects: step 4.

## 15. Implementation notes

[Pass reuse](raven-verify-reuse.md) extends project verification with content keys, a per-checkout
pass store, and the `--fresh` mode used by release checks and hosted CI.

Differences from the text above:

- `formal/replay.odin` holds the replay and trace rules, which kept `formal/discover.odin` under 1000 lines.
- `Finding` carries `of`, the kind of renewal an unresolved file concerns, so that each `--all` command fails only for its own.
- `Step` has `make_dir`; `run_plan` also returns whether every child could be awaited.
- A passed part that a failed part was built on keeps its directory, so that the traces of a failed replay remain.
- The model replay also asks a full pool for one more part on a copy of the schedule: without that, mutant M2 passed the replay.

Open, besides section 14:

- A program that imports `quint-odin` only to parse JSON counts as a replay program. In this repository `cli` does;
  `raven verify .` here would need a `raven.json` (step 4).
- `raven lean olean` and `bindings` accept module paths of letters, digits and `_` only, so such a file in a directory
  with another character fails as it does with the commands themselves.
- `tests/template_checkout.py` compares the sources of a generated starter and was not extended to `formal` (step 4).
- The four surveyed projects were not run.

## Appendix A: `specs/verify_schedule.qnt`

```quint
// Scheduling of `raven verify` (formal/schedule.odin) over one fixed graph:
// 0 worker, 1 model, 2 build, 3 extraction after 0, 4 replay after 1 and 2, 5 vectors after 3.
module verify_schedule {
  var op: str
  var arg: int
  // 0 waiting, 1 running, 2 passed, 3 failed, 4 blocked.
  var s0: int
  var s1: int
  var s2: int
  var s3: int
  var s4: int
  var s5: int
  // Parts whose child reported a failure. Only the children write it.
  var failures: int

  pure val JOBS = 2
  def state_of(p: int): int = if (p == 0) s0 else if (p == 1) s1 else if (p == 2) s2 else if (p == 3) s3 else if (p == 4) s4 else s5
  pure def after(p: int): Set[int] = if (p == 3) Set(0) else if (p == 4) Set(1, 2) else if (p == 5) Set(3) else Set()
  pure val PARTS = 0.to(5)
  def running = PARTS.filter(p => state_of(p) == 1).size()
  def ready(p: int): bool = state_of(p) == 0 and after(p).forall(d => state_of(d) == 2)
  def startable(p: int): bool = ready(p) and PARTS.forall(q => q < p implies not(ready(q)))

  action set_all(f: int -> int): bool = all {
    s0' = f.get(0), s1' = f.get(1), s2' = f.get(2), s3' = f.get(3), s4' = f.get(4), s5' = f.get(5) }

  action init = all {
    op' = "init", arg' = 0, s0' = 0, s1' = 0, s2' = 0, s3' = 0, s4' = 0, s5' = 0, failures' = 0 }

  action part_starts(p: int): bool = {
    val f = PARTS.mapBy(q => if (q == p) 1 else state_of(q))
    all {
      running < JOBS, startable(p),
      op' = "start", arg' = p, failures' = failures,
      set_all(f) }
  }

  action part_passes(p: int): bool = {
    val f = PARTS.mapBy(q => if (q == p) 2 else state_of(q))
    all {
      state_of(p) == 1, op' = "pass", arg' = p, failures' = failures,
      set_all(f) }
  }

  // A failure blocks everything that waits for it, also through another part.
  action part_fails(p: int): bool = {
    val f = PARTS.mapBy(q => if (q == p) 3
      else if (state_of(q) == 0 and (after(q).contains(p) or after(q).exists(d => after(d).contains(p)))) 4
      else state_of(q))
    all {
      state_of(p) == 1, op' = "fail", arg' = p, failures' = failures + 1,
      set_all(f) }
  }

  // Choose among the parts that can act, so that a random trace runs until everything is settled.
  action step = any {
    nondet p = PARTS.filter(x => running < JOBS and startable(x)).oneOf()
    part_starts(p),
    nondet p = PARTS.filter(x => state_of(x) == 1).oneOf()
    part_passes(p),
    nondet p = PARTS.filter(x => state_of(x) == 1).oneOf()
    part_fails(p) }

  def settled = PARTS.forall(p => state_of(p) >= 2)
  val safe = and {
    running <= JOBS,
    PARTS.forall(p => (state_of(p) >= 1 and state_of(p) <= 3) implies after(p).forall(d => state_of(d) == 2)),
    PARTS.forall(p => state_of(p) == 4 implies after(p).exists(d => state_of(d) >= 3)),
    // Nothing running and nothing startable means that every part has a result.
    (running == 0 and PARTS.forall(p => not(ready(p)))) implies settled,
    // No failure is lost.
    PARTS.filter(p => state_of(p) == 3).size() == failures }
  // Reachability controls: each must be violated.
  val neverSettled = not(settled)
  val neverBlocked = PARTS.forall(p => state_of(p) != 4)
  val neverFull = running < JOBS
}
```

[Lean audit and shared slots](raven-lean-audit.md) adds a machine-wide queue in
front of the existing per-run schedule and a private per-run Lean audit result store.
