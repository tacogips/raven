# More reusable replays and Lean parts, and a shorter complete test

Design for base commit `5421cda`. There is no Rust reference: the reference is the behaviour at the base commit.
It extends [Reusing passed parts](raven-verify-reuse.md), whose words (part, key, record, need) are used here.

Two parts. **A**: `raven verify` reuses more passes without a declaration in raven.json. **B**: `mise run test` starts its
commands as tasks, so that mise runs them side by side, and no longer does some work twice.

The follow-up [verification time slice](raven-time.md) extends this design. The ordinary
Odin replay scanner recognizes a bounded set of local scopes and resolves
selected names through their import paths. Test files remain inputs to replay
builds. Lean bindings use the compilation-only input rules. Vectors retain
runtime input checks. Replays with undeclared runtime inputs receive a JSON
example that preserves their existing replay options.

## 1. Verified gap

"Run" means observed for this design, "read" means taken from the source.

### 1.1 Part A

| Gap | Where | Evidence |
| --- | --- | --- |
| The import of `core:testing` in any `*_test.odin` file of the closure makes a replay uncertain | `runtime_import` `formal/closure.odin:24`, `odin_source` `reuse/capture.odin:418` | read |
| A Lean string with `!` before it and a `{` in it makes a proof uncertain | `lean_reads_outside` `formal/closure.odin:147` | read |
| Emaki, `raven verify --list`: 150 of 497 parts are never reused: 122 replays, 27 Lean parts, 1 setup | base binary | run |
| Gekko: 60 of 198: 32 replays, 26 Lean parts, 2 Java checks | base binary | run |
| Of those replays 110 (Emaki) and 24 (Gekko) name `core:testing` as the first reason | | run |

**The brief is outdated in two points.** First, `core:testing` is only the reason found first. Of the replays, 50 in Emaki and 16 in Gekko also have a *live* file
that uses Metal, Foundation or a similar package, and these reasons stay by the brief. So 72 and 16 replays are the most that any rule about test files can free, not about 100.

Second, all 24 Lean files refused for "string interpolation" (19 in Emaki, 5 in Gekko) also name `IO` in
ordinary code. The interpolation is only the first reason that is found. Reading the interpolated terms alone makes **no** part of
either project reusable; the reason becomes `Lean uses IO`. Rule A3 is the small sound rule for `IO` that the brief leaves open. It is what makes A2 useful.

### 1.2 What the tools really do

Odin dev-2026-12 and Lean 4.36, small programs, all run:

| Question | Result |
| --- | --- |
| Type error in a `*_test.odin` of an imported package | `odin build` fails. The compiler treats the file as any other |
| `@(test)` procedure | does not run |
| `@(init)`, `@init`, `@(init)` inside a file-scope `when`, `@(fini)` in a test file | run |
| Global `x := f()` in a test file | runs when `@(init)` code reads it or with `@(require)`; an unused one was left out. Do not rely on that |
| `m := max(1)` in a dormant file, where `max` is a `"contextless"` procedure declared in another file of the package, there inside a file-scope `when` or a `foreign` block, or in the same file with `@(private="file")` | the procedure runs at start |
| The same with both files in a package that only a test file imports | runs |
| `m := f()` where `f` needs a context | refused by the compiler |
| `main` declared in a test file of the program's package | is the program |
| `@(export, link_name="getpid")` in a test file | replaces the function of libc in the whole program |
| `dep.helper()` where `helper` is declared in a test file of `dep` | compiles and runs, also from another package |
| `q :: dep` in one file, `q.helper()` in a file that does not import `dep` | compiles and runs |
| Start code of a package that only a test file imports | runs |
| File-scope `using`, nested `@(init)`, a file name with `_` in front | refused by the compiler: no rule needed |
| `using dep` as a statement | needs `#+feature using-stmt` |
| `import "dd"` where the directory declares `package ee` | the name is `dd`; `ee.N` is an error |
| `def main : IO Unit := IO.FS.writeFile ...`, compiled with `lean -o` | does **not** run |
| The same with `#eval main`, or a macro that expands to `#eval` | runs while compiling |
| `s!"a {f "q"} \{ b"` | valid: quotes may stand inside a term, `\{` is a brace |
| `let _ ←IO.getStdin` | valid. The scanner reads `←IO` as one word and misses `IO` |
| `r"\"` | valid. The scanner takes `\"` as an escape and hides the code after it |

The brief limits the name rule to files "of the same package". The last rows about `helper` show that this is not enough: another
package can name it too. A1 covers every live file.

The last two rows are holes of today's scanner. They matter more once more files are permitted, so they are closed here (A2).

A test file does **not** need an entry of its own in the key: its content is an input today and stays one.

### 1.3 Part B

Times of the complete run at commit `843450b` (`Finished in 3867.55s`, 64 minutes; the `run` list alone 2603.60 s = 43 minutes), and of
the commands without a task of their own, run for this design in three lanes at a load of 24 to 30 on 10 cores. The second column is
therefore an upper bound.

| Task | Complete run | Three lanes |
| --- | --- | --- |
| `test:adversarial` | 766.96 s | parts below |
| of it `backends` | | 795.7 s |
| of it `quint` 198 s, `lean` 130 s | from its own log | |
| of it `bridge` 159.7 s, `frontend` 33.9 s, `advanced` 12.2 s, `itf` 8.1 s, `scratch_lifecycle` 1.0 s | | run |
| `test:native-helpers` | 554.00 s | |
| `test:project-verify` | 448.24 s | |
| `test:parity` | 339.54 s | |
| `stage9_examples.py` | not timed | 607.0 s |
| `stage4_lean_abi.py` | not timed | 393.2 s |
| `test:advanced-quint` 163 s, `test:self` 149 s, `test:cli` 118 s, `ir_extraction_io.py` 68 s, `verify:self` 48 s | complete run (`ir_extraction_io.py`: lanes) | |

Not timed for this design: `stage6_ir.py`, `test_phase_selection.py`, `adversarial/cli`, `stage7_extract_quint.py`, `stage8_extract_lean.py`,
`adversarial/self`. All commands that were run in the lanes exited 0.

What the slowest spend their time on (read, with the logs):

- `test:adversarial`: eleven independent commands one after another. `backends` alone runs 16 cases in sequence and starts the Quint
  REPL and Lean again for each case and each source mutant.
- `test:native-helpers`: 18 source mutants, each a full `odin build cli`, besides the golden cases and the allocation faults. Its first
  four commands are repeated in other tasks (below).
- `test:project-verify`: real and fake projects in at most two workers.

**Repeated work**

| Work | Twice in | Decision |
| --- | --- | --- |
| `raven-ir check-lean` of `ir/kernel`, `raven-lean prove proofs/self/IrKernelProofs.lean` | `verify:self`; steps 2a and 5f of `tests/self/run.py:291` and `:340` | `verify:self` leaves the depends of `test`; `test:self` covers both with the same arguments. The task stays |
| `odin check cli` for three targets | `test:native-helpers`, `test:direct-output` | one task `check:cli` that both depend on |
| `odin test cli` with all tests and the same define; `test:native-helpers` adds `-o:none`, `test:cli` uses the default level | `test:native-helpers`, `test:cli` | one task `test:cli-unit` with `-o:none` that both depend on. The same tests run; the second build at the default level goes away |
| CLI output unit tests | `test:cli-unit`, `test:direct-output` | Both suites use `test:cli-unit`. The build-reuse suite still exercises its selected CLI tests with memory tracking enabled. |
| Formal and reuse package unit tests | `test:project-verify`, `test:verify-reuse`, `test:build-reuse`, `test:lean-audit` | Shared dependencies `test:formal-unit` and `test:reuse-unit` run once each. |
| ReuseRule extraction freshness and `ReuseRuleProofs.lean` | `test:verify-reuse`, `test:build-reuse` | Shared dependency `test:reuse-proof` runs once. |
| `raven-lean prove` of the two unchanged example proofs | phases `prove` and `mutants` of `tests/stage9_examples.py` | `mutants` skips it when `prove` ran in the same process |

**Shared places** (read, with a search for fixed paths and directory listings in all drivers)

| Place | Writers | Decision |
| --- | --- | --- |
| `.raven/raven-ir` and its stamp | every command that finds it stale; binary and stamp are two renames (`cli/ir.odin:196`, `:208`). `tests/ir_arguments.py:162` compares both files before and after | built once in `test:prepare`, before all of them |
| Quint's evaluator in `~/.quint` | the first `quint run` of a fresh machine downloads it. `raven verify` has a warm step for that reason | `test:prepare` |
| `.raven/self/adversarial/shadow` | `adversarial/self/test_placement.py` and `adversarial/self/run.py` | one task runs both in order |
| `.raven/self` | `tests/self/run.py` writes `logs`, `olean`, `mut`, `fixtures`, `tamper`, `stale`, `agree`, `names`, `semmut` and files; `adversarial/self` only below `adversarial` | disjoint, no edge |
| `.raven/app`, `libraven.dylib`, `raven.c`, `raven.odin`, `raven.exports.json`, `replay` | the starter run of `raven verify` only; stage 4 sets `RAVEN_LEAN_OUT` | no edge |
| `.raven/cli_unit`, `.raven/cli_tests`, `.raven/review-*`, `.raven/ir-allocation`, `.raven/native-helpers-unit` | one task each | no edge |
| `bin/lean-path.*` | random names. The test that counts them uses a fixture directory | no edge |
| everything else | `mkdtemp`, `Scratch` or `Harness` with a random name | no edge |

`test:cli` is only reached once: the nested `mise run test:cli` goes away and it is named in the depends.

## 2. User journey

```text
$ raven verify --list
would reuse  replay odin/list_nav/replay (odin/list_nav/list_nav.qnt)
would reuse  definitions odin/markup/proofs/Oracle.lean
would run    replay ui/clock: cannot be reused: ui/clock_test.odin uses @(init); list what the replay reads under replays.ui/clock.inputs in raven.json
would run    proof a/P.lean: cannot be reused: a/P.lean: Lean uses IO and a/Q.lean runs #eval
```

Nothing to configure. The lines, the exit codes, raven.json and the record format stay as they are; only reasons are new. Raven’s embedded source identity is part of every key. The first run after upgrading from an executable-based key runs the parts again.

`mise run test` keeps its name, its exit code and `test:release`. Each check has a task that can be started alone.

## 3. Invariants

- I1 A test file, everything it imports and everything it loads stay inputs of the Build, whatever A1 permits.
- I2 A replay without declared inputs gets a key only when no **live** file uses something outside today's list, no **dormant** file can run
  code at start, and no live file names a declaration of a test file.
- I3 What the scanner cannot read refuses. The reason names the file and the word.
- I4 `odin test` programs, extractions and vectors keep today's rule. Only a Build part of `raven verify` asks for A1.
- I5 A Lean part whose file names `IO` gets a key only when it is compiled and not run, and when nothing in its closure can run code during compilation.
- I6 A real `IO`, `include_str`, `initialize` or `extern` inside an interpolated term is found like anywhere else.
- I7 `[tasks.test]` runs every check of the base commit, or section 1.3 names the check that covers it.

## 4. Part A: rules

### 4.1 A1, test files in an ordinary program

- A **test file** is a file whose name ends with `_test.odin`.
- A file is **live** when it is not a test file and its package is the program or is imported by a live file.
- Every other file of the closure is **dormant**: test files, and all files of packages that only dormant files import.

Live files keep today's rule. For a dormant file the program is unreusable when the file has, in code (first match in this order of the text):

| Construct | Reason, after the file name |
| --- | --- |
| an attribute other than `test`, `private`, `require_results`, `rodata`, `static`, `thread_local`, `optimization_mode`, `cold`, at any depth, with or without parentheses | `uses @(NAME)` |
| the word `foreign` at any depth | `uses foreign` |
| an import from `vendor:` or `shared:` | `uses PATH` |
| `when` at file scope: its braces hide declarations | `uses when at file scope` |
| a file-scope variable whose declaration contains a call (below) | `uses a global initialiser for NAME` |
| `main` declared at file scope of a test file | `uses main` |
| a file-scope `:` that does not follow a word | `uses a declaration Raven cannot read` |

The attribute list says what is permitted, so `init`, `fini`, `export`, `link_name`, `linkage`, `require`, `objc_*` and future ones refuse.

**Calls in an initialiser.** Without `(` nothing is called; reading another global changes nothing a live file sees. A `(` counts as a call unless

- it follows one of the words `max`, `min`, `abs`, `clamp`, `len`, `cap`, `size_of`, `align_of`, `offset_of`, `transmute`, `cast`, `Maybe` or the name of a basic number,
  boolean or rune type, that word does not follow a `.`, and the word is not redeclared (below); or
- it follows an operator, `,`, `=`, `(`, `[` or `{`, where it only groups. After `)`, `]`, `}`, `>`, `^` or a string it is a call.

A word is **redeclared** for a dormant file when this file declares it at file scope, `@(private="file")` or not, or when another file of the same directory,
live or dormant, declares it so that other files see it. This holds in every package of the closure, also in one that only dormant files import.
A file that has at file scope the word `when`, or `foreign` without `import` after it, can declare names inside braces. For such a file every word before a `:` at any depth counts as a
name that other files see. That can only refuse more. In the two projects it changes no count of 4.4.

Test tables such as `[4]u64{5, 0, max(u64)}` need this exception: without it 7 more replay parts of Emaki stay unreusable.

**Names.** For each test file of a live package take the names declared at file scope, without `_` and without those under
`@(private="file")`, which the compiler hides from other files. The program is unreusable when a live file

- in the same directory has the name as a word that does not follow a `.`, or
- in any other directory has `P.NAME`, where `P` is the name of one of its own imports (the alias, else the last element of the path) and does not follow a `.`.

Reason: `TEST_FILE declares NAME, which LIVE_FILE names`. A local variable with the same name refuses too: that costs a run, never a verdict. The author can free the
replay with `@(private="file")` on the test helper; the README says so.

The second case relies on a package having no other name. A live file refuses when it gives an import another name in a constant declaration
(`gives package P a second name`) or enables `using-stmt` (`uses using-stmt`). Odin also accepts parenthesized import names and multi-name constants
such as `N, X :: 1, ((P))`. The scan checks those forms and detects `using-stmt` in a feature list. An unreadable declaration includes a UTF-8 name
whose ASCII suffix would otherwise be read as a separate name.

Files of a package that only dormant files import need no name check: no live file can reach them.

`core:` and `base:` imports of a dormant file are permitted. Their start code in the pinned compiler was listed: page size, standard handles, terminal
colours, CPU features, tables, registration of image formats. None reads a project file. The compiler and these trees are in the key.

### 4.2 A2, interpolated Lean strings

A string directly after `s!`, `m!` or `f!` is interpolated: the scanner yields its literal pieces as strings and `{`, the tokens of
the term, `}` as ordinary tokens, nested up to 16 deep. `\{` is no term. All callers of the Lean scanner get this.

Still refused, reason `string interpolation`:

- an interpolated string that does not end, or nests deeper;
- a string with `{` whose previous token is another `!` (`println! "{x}"`, `panic! "{"`);
- a file that has one of the words `throwError`, `throwErrorAt`, `logInfo`, `logInfoAt`, `logWarning`, `logWarningAt`, `logError`, `logErrorAt`,
  `dbg_trace`, `interpolatedStr`, or `trace` before `[`, and also an ordinary string with `{`: these take interpolated strings without `!`.

Two repairs: a word is compared per run of ASCII characters, so `←IO` is `IO`; a raw string (`r"` or `r#`) refuses with `raw string`.
`quoted identifier` stays. No file of the two projects has any of the newly refused forms.

### 4.3 A3, `IO` in a file that is only compiled

Proof and Definitions parts run `raven lean prove` or `olean` (`cli/verify_steps.odin:101`). Both compile and audit; neither runs a definition. `main : IO Unit` of an oracle
is data there. For these two kinds the words `IO`, `EIO`, `BaseIO`, `System` and `FS` are permitted **when no file of the closure can run code
during compilation**. Such a construct is:

- `#` directly followed by a word other than `print` and `check`;
- `run_cmd`, `run_elab`, `run_meta`, `run_tac`, `by_elab`, `elab`, `elab_rules`, `macro`, `macro_rules`, `syntax`, `declare_syntax_cat`, `simproc`, `dsimproc`,
  `native_decide`, `implemented_by`, `unsafe`, `unsafeIO`, `unsafeEIO`, `unsafeBaseIO`;
- `native` after `+` or before `:`;
- `init` or `builtin_init` after `[`, `,`, `local` or `scoped` (the attribute; a variable named `init` is common);
- an import whose first name is `Lean` or `Lake`: with it a file can register its own elaborators.

`include_str`, `initialize`, `builtin_initialize`, `load_dynlib` and `extern` refuse always, as today. A closure without `IO` words keeps its key
even with `#eval` or `import Lean`, as today. Bindings and Vectors keep the strict rule.

### 4.4 Expected numbers

Prototype of the rules in Python over the real closures, read-only:

| | Emaki before | after | Gekko before | after |
| --- | --- | --- | --- | --- |
| replays not reusable | 122 | 71 | 32 | 18 |
| Lean parts not reusable | 27 | 2 | 26 | 3 |
| other | 1 | 1 | 2 | 2 |
| **reusable parts** | **347 of 497** | **423** | **138 of 198** | **175** |

The implementation measurements in section 13 use the same command on both binaries. Gekko now selects Veil
for the two checks that selected TLC in the prototype, so the measured baseline and final counts each include
two more reusable parts.

What stays, replays: 50 and 16 with a live reason (Metal, Foundation, CoreText, `core:os`, `foreign`). Of the other 21 in Emaki, 12 fail only because a live file has a local name that a test file
of its package also declares, the rest for a mix of that, `math.nan_f64()` in an initialiser and `foreign` in a test file. The other 2 in Gekko have `when` at file scope of a test file.
What stays, Lean: `«»` names (2 and 2 parts) and one `macro` in `layout/Layout.lean`.

## 5. Packages and API

Boundaries do not change: `formal` is pure and imports `core`, `reuse` imports `formal`, `cli` chooses the rule per part.

```odin
// formal/program.odin, new
Builtin_Call :: struct {
	callee:   string, // the builtin word, "max"
	variable: string, // the file-scope variable whose initialiser calls it, for the reason
}
// What a file can do in an ordinary program (docs/migration/raven-reuse-inputs.md 4.1).
Program_File :: struct {
	start:    string,          // "" or the kind of code that runs at start, for the reason; static text
	word:     string,          // the attribute, path or name that belongs to start; borrows text
	names:    []string,        // names other files of the package can see (4.1); owned by allocator, borrow text
	calls:    []Builtin_Call,  // permitted calls that another file can still redeclare; the same
	plain:    map[string]bool, // words that do not follow a dot; owned by allocator, keys borrow text
	selected: map[string]bool, // words after an import name of this file and a dot; the same
	second:   string,          // "" or why names of packages are not certain, for the reason
	second_word: string,       // the import name that belongs to second; borrows text
}
is_test_file :: proc(path: string) -> bool
scan_program :: proc(path, text: string, allocator: mem.Allocator) -> (Program_File, mem.Allocator_Error)
program_file_destroy :: proc(f: ^Program_File, allocator: mem.Allocator)
// The first name of test that live names, "" for none.
names_test_file :: proc(live, test: Program_File, same_directory: bool) -> string
// The variable of the first call of file whose callee other, a file of the same directory, declares; "" for none.
redeclared_call :: proc(file, other: Program_File) -> string

// formal/lean_use.odin, new; the Lean procedures of closure.odin that it replaces move here
Lean_Use :: struct {
	outside: string, // "" or what always makes the inputs uncertain
	effect:  string, // "" or the first word of IO
	runs:    string, // "" or the first construct that runs code during compilation
}
lean_use :: proc(text: string, allocator: mem.Allocator) -> (Lean_Use, mem.Allocator_Error) // borrows text
lean_reads_outside :: proc(...) // same signature: outside, else effect

// reuse/capture.odin
add_odin :: proc(c: ^Capture, operand: string, collections: []formal.Path_Pair, ordinary_program := false) -> Odin_Use
add_lean :: proc(c: ^Capture, root, file: string, depth := 0, compiled_only := false)
```

The new parameters have defaults: other callers compile and behave as before. `scan_program` tokenises once.
It judges redeclaration in its own file itself, against all file-scope names including `@(private="file")`, and sets `start` and `word`. Such a call is not in `calls`.
`names` leaves the file-private names out, so a file-private `max` in one file does not refuse another file.

**One scan per file.** Today each capture scans each file again; 122 replays share most of their files. `Entry` in the cache gets
`refs: formal.Odin_References`, `program: formal.Program_File`, `has_refs, has_program: bool`, filled on first use with the allocator of the cache, like `text`.
`odin_source` then no longer deletes `refs.list`. This removes work, so `--list` must not become slower (section 9).

**The walk.** `odin_source` gets a private `Odin_Walk` instead of its growing parameter list:

```odin
@(private)
Odin_Walk :: struct {
	collections: []formal.Path_Pair,
	use:      ^Odin_Use,        // lifetime: add_odin owns it for the whole walk
	program, dormant: bool,
	tests:    [dynamic]string,  // test files of live packages, paths owned by the capture
	live:     [dynamic]string,  // live files, the same
	rest:     [dynamic]string,  // all files of dormant packages, the same
}
```

With `program`, the first pass starts at the operand and puts each test file on `tests` instead of reading it. When it ends, every live package has been visited.
The second pass sets `dormant` and reads `tests` in order; a package that is visited now for the first time is dormant with all its files, and its files, test files too, are read at once and go on `rest`. `seen` keeps every
file to one visit. The facts are the same set as today and are sorted at the end, so the order does not matter. Two checks follow, each only when no reason exists yet.

1. Redeclared builtins: for each file of `tests` and `rest` that has `calls`, `redeclared_call` with every other file of `tests`, `live` and `rest` whose `formal.path_dir` is the same.
   Reason: `FILE uses a global initialiser for VARIABLE`, where FILE is the file with the call. Both passes are complete by then, so all files of each visited directory are on a list.
2. The name check of 4.1: `names_test_file` for each file of `tests` with each file of `live`.

## 6. Ownership and failure

- Strings of a scan borrow the source text of the cache; lists and maps belong to the allocator of the cache. An `Entry` is changed through a pointer taken
  after the last insertion and dropped before the next one: a map insertion moves entries.
- `scan_program` and `lean_use` build locals and publish once. On an allocation failure they free what they made and return an empty result; the capture gives up with
  `out of memory`. A failed map insertion is a failure, not a missing name.
- `tests`, `live` and `rest` are deleted by `add_odin` on every path. Paths come from `join` and live as long as the capture, as today.
- An unreadable test file gives no key, as today: it is an input.
- The nesting of interpolations uses a fixed array of 16 counters; no recursion, no allocation.
- No threads, no foreign code.

## 7. Lean and Quint

None is warranted. The rules are a classification of text without state or arithmetic, and the decision that uses them (`reuse/rule`) does not change. Its extraction, proofs, model
and replay stay and run in `test:verify-reuse`. Not proved, only tested: that the word lists are complete.

## 8. Files

Add: `formal/program.odin`, `formal/program_test.odin`, `formal/lean_use.odin`, `reuse/odin_walk.odin`, `tests/reuse_inputs.py`, `tests/reuse_inputs/probe/main.odin`.

Change: `formal/closure.odin`, `formal/closure_test.odin`, `formal/scan.odin`, `reuse/capture.odin`, `cli/verify_reuse.odin`, `tests/verify_reuse.py` (U5, anchor of M5), `tests/build_reuse.py` (anchor of N5), `proofs/self/semantics.lock.json` (section 10.1),
`tests/stage9_examples.py` (one condition), `mise.toml`, `.github/workflows/verify.yml`, `README.md`, `docs/migration/raven-verify-reuse.md` (a pointer in 4.3).

## 9. Acceptance tests

`tests/reuse_inputs.py` uses `Lab`, `expect`, `command`, `replace` and `mutation_tree` of `tests/verify_reuse.py`, at most three workers, a private directory each.
Expected sets and reasons are the literals below, written from section 4 and not from output. `probe` is a small program over `reuse`: `probe odin DIR [NAME=PATH]...` and
`probe lean ROOT FILE [strict]` (`strict`: not compiled only) print `known KEY` or `unknown`, then `reason TEXT` or `reason` alone; for `odin`, TEXT is `Odin_Use.runtime`.

Base project: `r/main.odin` imports `../quint-odin` and `../dep` and is a replay **without** `inputs`; `dep/dep.odin` declares `N`; `dep/dep_test.odin` imports `core:testing`,
`core:sys/posix`, `../only` and has a `@(test)` procedure `t_one` and `@(private="file") local`; `only/only.odin` imports `core:os` and opens a file in a procedure.

**Permitted, and each change is noticed**

| Id | Case | Expected |
| --- | --- | --- |
| T1 | second run | everything reused |
| T2 | edit `dep_test.odin`; edit `only/only.odin`; add `only/more.odin`; edit a file that `dep_test.odin` loads with `#load` | each time the build and the replays run once, then are reused |
| T3 | `dep.odin` uses a local variable named `local`; `dep_test.odin` has `table := [2]u64{1, max(u64)}` and `x := transmute(f32)u32(1)`; `dep.odin` has `@(private="file") max :: proc` | reused: file-private, constant calls |
| L1 | proof with `s!"{f "q"} \{ {n}"` | reused; edit of `n` inside the braces runs the proof |
| L2 | definitions file with `def main : IO Unit` and `s!"{x}"`; imported proof with `#print axioms` | reused; an edit of the import runs both |

**Exceptions, each refuses twice in a row with its reason**

| Id | Change to the base project | Reason contains |
| --- | --- | --- |
| X1 | `@(init)`; `@init`; `@(fini)`; `@(init)` in a file-scope `when` | `dep/dep_test.odin uses @(init)`, `@(init)`, `@(fini)`, `when at file scope` |
| X2 | `@(export, link_name="getpid")` | `uses @(export)` |
| X3 | `g := f()`; `a, b := 1, f()`; `h: int = f()`; `k := (f)()`; `m := max(1)` with `max :: proc` in `dep.odin` | `global initialiser for g`, `for b`, `for h`, `for k`, `for m` |
| X3a | `dep_test.odin` with `m := max(1)` and `@(private="file") max :: proc` | `dep/dep_test.odin uses a global initialiser for m` |
| X3b | `only/a.odin` with `m := max(1)`, `only/b.odin` with `max :: proc`: a dormant package | `only/a.odin uses a global initialiser for m` |
| X3c | `m := max(1)` in `dep_test.odin`; `max` declared in `dep.odin` inside a file-scope `when`; inside a `foreign` block | the declaration in `when`: `dep/dep_test.odin uses a global initialiser for m`; in `foreign`: `dep/dep.odin uses foreign`, the reason of today |
| X4 | `foreign import`; import of `vendor:x` | `uses foreign`, `uses vendor:x` |
| X5 | `main` moved from `r/main.odin` to `r/x_test.odin` | `r/x_test.odin uses main` |
| X6 | `dep.odin` calls `helper` of `dep_test.odin` | `dep/dep_test.odin declares helper, which dep/dep.odin names` |
| X7 | `r/main.odin` calls `dep.helper()`; the same through `q :: dep` in `r/b.odin` | `which r/main.odin names`; `r/b.odin gives package dep a second name` |
| X8 | `@(init)` in `only/only.odin` | `only/only.odin uses @(init)` |
| X9 | live `dep.odin` imports `core:sys/posix` | `dep/dep.odin uses core:sys/posix`, as today |
| X10 | `dep_test.odin` with `é := 1` | `a declaration Raven cannot read` |
| Y1 | `s!"{IO.x}"`, `s!"{←IO.x}"`, `s!"{s!"{IO.x}"}"`, each with `#eval` in the file | `Lean uses IO` and `runs #eval` |
| Y2 | `s!"{include_str "f"}"` | `Lean uses include_str` |
| Y3 | `IO` with `run_cmd`, `import Lean`, `macro`, `@[init a]`, `decide +native`; `#eval` only in an imported file | `runs ...` with the file that has it |
| Y4 | `println! "{x}"`; `throwError "{x}"`; `s!"{x` without an end; `r"\"` before `IO` | `string interpolation` three times, `raw string` |
| Y5 | bindings file whose source names `IO` | `Lean uses IO` |

Every procedure that an initialiser calls is `"contextless"`, so that the fixture is a program the compiler accepts.
X9 and the replay with declared `inputs` show that today's rules still hold. X1 to X10 and Y1 to Y5 run through `probe`; T1 to T3, L1, L2, X1, X6 and Y1 also through
`raven verify` with the fake tools. An `odin test` program: `raven builds odin test` on a package with a test file still runs, covered by `test:build-reuse`.

**W, the real tools behave as section 1.2 says.** With the real Odin: `@(init)` in a test file and in a test-only package print, `main` in a test file runs, a `@(test)` procedure does not, a type
error in a test file fails the build, and X3, X3a and X3b with `max` print from the redeclared procedure. W writes `@(require)` before `m`,
because the compiler may leave out an unused global; the probe cases do not, because that attribute refuses by itself. With the real Lean: `main` that writes a file does not run on `lean -o`, with `#eval main` it does. If a new tool version changes one of these, this test fails, not the rule silently.

**Unit tests.** `formal/program_test.odin`: each row of 4.1 and the permitted forms (`@(private)`, `@(private="file")`, constants, typed variables without a call, runes and strings that contain `(`, `@` or `foreign`,
comments); `names` and `calls` with callee and variable, `redeclared_call` with a visible, a file-private and a `foreign` block declaration. `formal/closure_test.odin`: the forms of 4.2 and 4.3. For both scanners, an allocator that fails at allocation 1, 2, 3 and so on until the scan succeeds: an error and nothing leaked each time.

**Mutation controls.** Each in a private copy of `formal`, `reuse` and `probe`; the named case must fail, the unchanged copy must pass:

| Id | Mutant | Rejected by |
| --- | --- | --- |
| M1 | `odin_source` skips test files instead of reading them later | T2: same key after the edit |
| M2 | `init` is added to the permitted attributes | X1 |
| M3 | the name check looks only at files of the same directory | X7 |
| M4 | the second pass does not set `dormant` for packages, only for test files | base project: `only/only.odin uses core:os` refuses T1 |
| M5 | an interpolated term is yielded as part of the string | Y2 |
| M6 | `runs` is ignored when files are combined | Y3 |
| M7 | `redeclared_call` is asked only for the files of `tests` | X3b |
| M8 | the check in the same file looks at `names` only | X3a |
| M9 | names inside a file-scope `when` are not collected | X3c |

**Speed.** `raven verify --list` in Emaki took 13.3 s of user time with the base binary (`bin/raven`, `-o:none`). The new one takes no more.

### 9.1 The mise task

```toml
[tasks."test:reuse-inputs"]
depends = ["test:prepare"]
description = "Reuse without a declaration: dormant test files, interpolated and compiled-only Lean, each exception, real tools and mutants"
run = "python -B tests/java_free.py python -B tests/reuse_inputs.py"
```

It does not repeat `odin test formal` and `odin test reuse`: `test:project-verify` and `test:verify-reuse` run them.

## 10. Part B: tasks

New tasks. Commands and environment are those of the base commit:

| Task | depends | run |
| --- | --- | --- |
| `test:prepare` | `build:cli` | `bin/raven ir build-worker`; `quint run specs/counter.qnt --backend rust --invariant safe --max-samples 1 --max-steps 1 --seed 1 --verbosity 1` |
| `check:cli` | `builds:prepare` | the three `odin check cli` commands |
| `test:cli-unit` | `build:cli` | `odin test cli -o:none -out:.raven/cli_unit -define:ODIN_TEST_TRACK_MEMORY=false` |
| `test:starter` | `test:prepare` | `python -B tests/java_free.py bin/raven verify` |
| `test:build-paths` | `build:cli` | `python tests/build_paths.py` |
| `test:harness` | `build:cli` | `python -B tests/java_free.py python -B tests/test_harness_timeout.py`; `python -B tests/test_phase_selection.py` |
| `test:negative` | `build:cli` | `python tests/negative.py` |
| `test:adversarial-NAME` for `cli`, `itf`, `bridge`, `frontend`, `quint`, `lean`, `advanced`, `backends` | `test:prepare` | its command of today |
| `test:adversarial-scratch` | `test:prepare` | `python -I -B tests/scratch_lifecycle.py` |
| `test:adversarial-self` | `test:prepare` | `test_placement.py`, then `run.py --jobs 2` (shared shadow directory) |

The other commands of the `run` list already have a task with the same text: `test:itf`, `test:quint`, `test:lean`, `test:contract`, `test:ir` (three commands), `test:extract`, `test:extract-lean`, `test:examples`.
Compared line by line; no wrapper differs.

`test:adversarial` keeps its name, loses `run` and depends on its ten parts. `test:cli` and `test:native-helpers` depend on `test:cli-unit` and drop their own `odin test cli`; `test:native-helpers` and
`test:direct-output` depend on `check:cli` and drop their three checks. `test:prepare` replaces `build:cli` in the depends of every task that starts Quint or `raven ir`:
the eight named above, `test:project-verify`, `test:verify-reuse`, `test:build-reuse`, `verify:init`, `verify:self`, `test:self`, `test:native`, `test:backends`, `test:parity`, `test:helpers`, `test:advanced`, `test:advanced-quint`, `test:advanced-lean`.

```toml
[tasks.test]
description = "Every check. mise runs the tasks side by side: `mise run --jobs N test` sets how many"
# verify:self is not here: test:self runs the same freshness check and the same proof (steps 2a and 5f).
depends = [
  "verify:packages", "verify:tidy", "build:cli", "verify:init",
  "test:adversarial", "test:examples", "test:native-helpers", "test:project-verify", "test:lean", "test:parity",
  "test:veil", "test:build-reuse", "test:verify-reuse", "test:reuse-inputs", "test:direct-output", "test:cli",
  "test:advanced-quint", "test:self", "test:extract", "test:extract-lean", "test:ir", "test:ir-allocation",
  "test:helpers", "test:contract", "test:advanced-lean", "test:advanced", "test:quint", "test:starter", "test:harness",
  "test:backends", "test:native", "test:itf", "test:negative", "test:build-paths",
]
```

Run for this design with mise 2026.12.20: a task without `run` works, a task named by several others runs once, a failing dependency makes the whole run exit with its code.

mise starts eight tasks at a time by default. Several suites have two or three workers of their own. The hosted runner is smaller, so the workflow uses
`mise run --jobs 3 test`. A user with little memory does the same.

### 10.1 The semantic lock of `test:self`

`test:self` already fails at the base commit, so `mise run test` could not pass there. Step S6a compares hashes of the sources that the
semantic proofs mirror with `proofs/self/semantics.lock.json`. The base commit changed `ir/types.odin` and left the lock. Its hash there is the one of
`87e09b4`, and the only difference since then is the removal of the unused procedure `span_string`, a wrapper that formatted a source position.
No type, layout or evaluation rule changed, the proofs do not name it, and nothing calls it. The lock is renewed with
`tests/self/run.py --update-lock`, which writes only after every other step has passed. Only the `ir/types.odin` line may change.

## 11. Instructions

Run the prebuild type check after each edit. Build only what then runs.

1. `formal/scan.odin`: teach `tokens` the interpolated strings of 4.2 for `.Lean`. Decide with the last two tokens: `!` directly before the quote and the word `s`, `m` or `f` directly before the `!`. Keep a
   `[16]int` of open braces and a depth. In a term `{` and `}` count; the closing one returns to the literal. At the end of the text with an open term or string, or at a 17th level, append one token with empty text that is not a quote. Do not change
   how other languages are read. Check that `scan_lean` and `lean_source_imports` ignore the empty token.
2. `formal/lean_use.odin`: `lean_use` as in 4.2 and 4.3. Compare each run of ASCII word characters inside a word. `lean_reads_outside` becomes `outside`, else `effect`. Take the order of the text within each field.
3. `formal/program.odin`: `is_test_file`, `scan_program`, `program_file_destroy`, `names_test_file`, `redeclared_call`. Take `tokens(text, .Odin)` once. First collect the import names and all file-scope names, with the file-private ones marked (both may stand below their use), then one pass:
   depth counts `(`, `[`, `{`. At depth 0 a `:` whose previous token is no `:` declares the word before it and, going back over `, word`, the words before that. A `:` directly after it makes a constant; otherwise a variable, and each `(` before the
   next file-scope declaration, `@`, `import` or the end of the file is judged as in 4.1, at any depth. For the reason use the last name of the list.
   A permitted builtin call goes to `calls` with that name, or sets `start` when the file itself declares the callee. `@(private="file")` holds for the next declaration only.
   `main` counts only when `is_test_file(path)`.
4. Unit tests of section 9 for 1 to 3. Change `closure_test.odin`: `s!"{IO.FS.readFile path}"` now gives `IO`.
5. `reuse/capture.odin`: the cached scans, `Odin_Walk`, the two passes and the two checks of section 5. `odin_operand` stays. In `add_lean` keep the first `effect` and the first `runs` of the closure, each with its file,
   in two private fields of `Capture`; decide at depth 0. Without `compiled_only` an `effect` gives up at once, as today. The Odin walk is in `reuse/odin_walk.odin`. The source mutants M5 of `tests/verify_reuse.py` and N5 of `tests/build_reuse.py` edit this code, so their anchors move with it.
6. `cli/verify_reuse.odin`: `part_odin_inputs` passes `part.kind == .Build`; `lean_part_inputs` gets `compiled_only`, true for Proof and Definitions. Leave `cli/builds_odin_inputs.odin` alone.
7. `tests/verify_reuse.py`, U5: the `IO` line gets `#eval x` after it; add that the file without it is reused. No other expectation changes.
8. `tests/reuse_inputs/probe/main.odin` and `tests/reuse_inputs.py` as in section 9. Build `probe` once for the cases and once per mutant; W builds its small programs with `-o:none`. Show once that T1 and L2 fail with the base code.
9. `mise.toml` as in 9.1 and 10. Put the reason for each edge in a comment. In `tests/stage9_examples.py` guard the first `prove` of phase `mutants` with `if not phase("prove")`. Set `--jobs 3` in the workflow.
   `tests/adversarial/cli/run.py:805` reads the tasks `build:cli`, `build:raven`, `builds:prepare`, `build:ir` and `test:cli`: they stay.
10. README, section "Verify a project": which test files and which `IO` files are reused without a declaration, the exceptions in one sentence each, and that `inputs` is still needed for a program that reads files. Section on tests: `mise run --jobs N test`
    and the parts of `test:adversarial`. No machine path, no user name. Add the pointer in `raven-verify-reuse.md` 4.3.
11. Run `raven verify --list`, and nothing else, in the two project checkouts with the new binary. Record the numbers beside 4.4 and the user time beside section 9.
12. Run the gate tasks, then `mise run test` once. Record in section 13: total time before and after, the time of each task, the three slowest and what they do, and each failure with its log. If a task fails only in the complete run, find the shared
    place, name it in 1.3 and add an edge or a private directory. Do not raise a timeout to hide it.
13. Run the safety check with `--base 5421cda0d2317d3135f37ca4a0f10a7df7f1f5f3`.

## 12. Left open

- Replays with live `vendor:`, Foundation or `core:os` use, `«»` names and Java checks: declare `inputs`, or run each time.
- A finer name check for local variables that share a name with a test declaration (12 parts of Emaki fail for this alone). It needs the scopes of Odin, because a nested procedure sees the package and not the
  locals around it. `@(private="file")` on the test helper solves each case today.
- File-scope `when` (2 parts of Gekko) and calls into `core:math` in an initialiser (up to 4 parts of Emaki).
- `IO` in Bindings and Vectors parts.
- `adversarial/backends` runs its 16 cases in sequence and is the longest single task. Its cases are independent, but none repeats another, so there is nothing to remove. Workers inside it are a later step, after the measurement of step 12.
- Gekko gaps: none. Nothing here touches native code, and no duplication between Emaki and Bukko was looked for.

## 13. Results

### Reuse eligibility

Both binaries ran only `raven verify --list` in the Emaki and Gekko checkouts. All four commands exited 0.
Eligibility counts parts for which Raven can identify the inputs. The measured runs had no stored passes for
either binary.

| Project | Eligible at base | Eligible with this change | Replays with uncertain inputs | Lean parts with uncertain inputs | User CPU time at base → final |
| --- | ---: | ---: | ---: | ---: | ---: |
| Emaki | 347/497 | 423/497 | 122 → 71 | 27 → 2 | 12.41 s → 6.77 s |
| Gekko | 140/198 | 177/198 | 32 → 18 | 26 → 3 | 3.14 s → 2.91 s |

Gekko's `ui/scene.qnt` and `window/capture/lifecycle.qnt` checks use Veil in both measured runs. They account
for the two-part difference from the Gekko counts in section 4.4. Neither project gained eligibility from a
runtime rule change for a live Odin file.

### Verification and test timing

`mise run --jobs 2 test:reuse-inputs` exited 0 in 23.72 s, including task preparation. The suite rejected all
nine mutations and checked real Odin startup and Lean compilation. The base binary reproduced the T1 and L2
refusals. The 33 `formal` and 9 `reuse` unit tests passed with fatal bad-memory checks enabled. The focused U5
fixture, the safety check and the task dependency audit also passed.

The original full run took 3867.55 s, including 2603.60 s in its serial run list. Its three slowest measured
tasks were `test:adversarial` at 766.96 s, mostly repeated backend tool invocations across independent cases,
`test:native-helpers` at 554.00 s, mostly CLI builds for source mutants, and `test:project-verify` at 448.24 s,
running real and fake verification projects. The separate three-lane measurements in section 1.3 timed
`test:adversarial-backends` at 795.7 s, the Stage 9 suite at 607.0 s, and the Stage 4 Lean ABI suite at 393.2 s
under higher load. Stage 9 runs extraction, proofs, native replay and mutants. Stage 4 generates and tests the
Lean ABI and runs negative proof and binding gates. These are measurements from before the task changes.

The dependency audit covered 50 reachable tasks and accounted for every base command. The existing self
suite retains the freshness check and proof. The CLI check and unit tasks are shared by their callers.
Standalone Stage 9 mutant runs retain the clean proof, and a complete Stage 9 run uses the successful proof
already performed in that run.

The first independent gate found two stale mutation anchors and the semantic lock mismatch inherited
from the base commit (section 10.1). The lock updater exited 0 in 80.65 s and changed only the hash for
`ir/types.odin`. After correcting the anchors and renewing the lock, a targeted parallel run passed in
128.37 s wall time. `test:verify-reuse` rejected M1–M8 in 72.36 s, `test:build-reuse` rejected N1–N8 in
96.70 s, and `test:self` passed all 72 commands in 128.12 s, including the lock check. Each task exited 0.
The independent gate rerun, complete parallel suite, and timings for the rest of the tasks remain open.

## 14. Part C: Raven source identity

Odin can emit executables with different bytes from identical inputs. Both stores now
add one `raven-source-v1` fact in place of the fact for the executable file. Its SHA-256
covers sorted, relative names and SHA-256 digests of the exact embedded bytes, using
the same name and length framing as the support tree. macOS uses the CommonCrypto
SHA-256 routine already provided by libSystem for each file. The portable Odin
implementation produces the same 32 bytes. The manifest covers CLI sources, linked packages,
and loaded support sources, including the IR worker, Lean audit and C runtime.
It also covers the Odin runtime and core package directories from the compiler's source
closure. The directory entries include target variants. The CLI files are listed
individually because the bootstrap executable can occupy that directory. The compiler
dependency audit in `test:reuse-inputs` checks both `source_files` and `load_files` against
the manifest returned by the production code. Add newly imported package directories or
new types of loaded assets when the audit reports them.

The invariant is that both keys identify the inputs from which the running Raven was
built, even when its original tree is absent or has since changed. Raven computes
the identity once per verification plan or shared-program request. Its compiler
version and revision, target, debug, bounds and assertion settings, and the
behavioral configuration values used by the CLI and runtime are included. Odin's
optimization level and module emission mode preserve defined behavior, so those
settings are omitted. Flags for the *project's* Odin build remain in that program's
key. The record formats and stores stay compatible. Old keys naturally miss and the
normal store cleanup rules still apply.

The acceptance checks compare real passes and stored programs across `-o:none` and
`-o:size` builds from different source paths, verify that legacy keys miss, and
exercise one-byte edits in each Raven source directory and changes to behavioral
compiler settings. No state transition or verdict rule changed.

### Measured result

`mise run --jobs 2 test:reuse-inputs` exited 0 in 46.05 s. The compiler audit covered
all 761 reported source and load files. Both stores reused results across the two
builds and accepted the old store alongside new records without reusing legacy keys.
The checks detected 13 one-byte source or asset edits, five behavioral flag changes,
and all nine existing scanner mutants.

On macOS arm64, 15 foreground runs of the `-o:none` probe measured 6.47 ms median
(6.08–7.77 ms) to collect, sort and hash the embedded inputs. The same probe took
12.09 ms during the parallel suite. The initial portable SHA-256 implementation took
31.07–39.16 ms in ten separate runs. The pre-change `-o:none` binary was 4,862,248
bytes. With the embedded sources the `-o:none` binary was 13,219,208 bytes and the
`-o:size` binary was 10,837,736 bytes. The Darwin amd64, Linux amd64 and arm64,
and Windows amd64 CLI packages type-checked. Native timing on Linux and Windows
and the post-Part-C independent gate remain open.
