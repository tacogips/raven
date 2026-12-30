# Tidying Raven after two weeks of growth

Design for base commit `843450b`. There is no Rust reference: the reference is the behaviour at the base commit.
"Run" means observed for this design, "read" means taken from the source.

Behaviour, command output, exit codes, file formats and the public names of `quint-odin` stay byte for byte. `quint-odin/` and
`lean-odin/` are not touched at all: projects import or embed them. No tracked file is deleted, no dependency is added.

## 1. Survey

Production code is every tracked `.odin` file outside `tests/`, `examples/`, `*_test.odin`, `ir/adv_tests/` and `*.gen.odin`. The
numbers come from `scripts/verify_tidy.py --report` (section 6), run on the base commit.

| Measure | Base |
| --- | --- |
| Production files, lines, procedures | 121, 41,707, 1,683 |
| Procedures over 150 lines | 17 |
| Lines in repeated blocks of 7 or more equal lines | 610 |
| Procedures that nothing names | 5 |

### 1.1 What the candidates turned out to be

**Same name, several packages.** Most of these are not duplicates. The names agree, the rules do not:

| Name | Owners | Verdict |
| --- | --- | --- |
| `path_join` | `cli/compat_path.odin:22` follows Python's pathlib and Windows drives; `formal/discover.odin:176` resolves `..` and refuses to leave the root | two rules, keep |
| `cat`, `join` | `reuse/capture.odin:180`, `:187` record a failure in the capture; `formal/discover.odin:213` and `support/publish.odin:226` return an error | different error channel, keep |
| `os_error` | `cli/compat_text.odin:222` renders Python's text; `support/publish.odin:214` maps to an enum | keep |
| `entry_of` | `cli/compat_fs_posix.odin:8` converts a stat; `reuse/capture.odin:196` is a cache lookup | keep |
| `hex_value` | `cli/compat_json.odin:75` accepts `A-F` (JSON); `support/publish.odin:127` refuses it (manifest) | keep, a merge would change a file format |
| `quint_literal` | `formal/verdict.odin:109` quotes a string; `ir/emit_quint.odin:2259` prints an integer | keep |
| `add_file` | `reuse/capture.odin:235` adds a fact; `support/files.odin:71` appends to a list | keep |

A shared package for them would have one line per helper and an import from every package. The real repetitions are elsewhere:
the two freshness checks and three diagnostic loops of `ir/cmd/main.odin`, the hex loops, the selection loop, one tree walk in `ir`.

**Names that occur once.** Five are dead: `slice_param_root` (`ir/advanced.odin:821`, otherwise only in two old notes),
`generic_is_state_update` (`ir/mono.odin:430`), `span_string` (`ir/types.odin:826`), `lean_val_name` and `lean_type_name`
(`ir/vectors_lean.odin:17`, `:21`). Three of the brief's names stay:

- `in_range_s`, `in_range_u` (`ir/kernel/kernel.odin:122`, `:126`) are extracted to `proofs/self/IrKernelExtracted.lean` and theorems of
  `proofs/self/IrKernelProofs.lean` are about them. Deleting them breaks `verify:self`;
- `capture_files` (`reuse/capture.odin:464`) is called by `tests/verify_reuse/closure/main.odin:32`.

**Long procedures.** `cmd_lean` 352 lines (`cli/lean.odin:306`), `codegen_generate` 221 (`cli/codegen.odin:149`), `cmd_quint` 203
(`cli/quint.odin:124`), `main` of `ir/cmd` 181 (`ir/cmd/main.odin:55`). Each holds named steps (4.4 to 4.7).

### 1.2 Where the time of `raven builds odin` goes (run)

Nothing changed, the program is reused. Darwin arm64 with other load, so wall times are upper bounds; CPU time is steady.

| Package | Raven | wall | user CPU |
| --- | --- | --- | --- |
| test program that imports `vendor:miniaudio` | `-o:none` | 3.4 to 7.7 s | 2.6 to 2.9 s |
| the same | `-o:size` | 1.1 to 2.0 s | 0.47 to 0.54 s |
| the same, with 4.3 | `-o:none` | 3.6 to 4.4 s | 2.4 s |
| the same, with 4.3 | `-o:size` | 1.2 to 1.5 s | 0.48 to 0.49 s |
| `cli` (no `vendor:`) | `-o:none` | 2.1 to 2.2 s | 1.55 s |
| the same | `-o:size` | 0.6 s | 0.33 s |

Building `cli` took 2.5 s with `-o:none` and 26 to 33 s with `-o:size` on the loaded machine (the brief measured 9 s on a quiet one).
The brief's reference is a large application package: 3.9 to 4.2 s, and 1.5 s with `-o:size`.

Work done twice in one call:

| Suspected | Finding |
| --- | --- |
| Same file hashed before and after when nothing was compiled | No. The reuse path makes one capture and hashes the stored program once (`acquire_odin_program`, `cli/builds_odin.odin:156`) |
| `vendor` read twice | **Yes.** `add_tree` hashes all of it, then `program_tree_words` reads every `.odin` file (26 MB) again, because the cached entry has no text (`cli/builds_odin_inputs.odin:244`, `reuse/capture.odin:202`) |
| Every vendor file goes through the lexer | **Yes**, although a file without `system:` cannot name a library (`formal/closure.odin:198`) |
| Versions asked by a process each time | Yes: `odin version` 0.02 s, `odin root` 0.02 s, `clang --version` 0.11 s, `xcrun --show-sdk-path` 0.08 s. **It stays.** The compiler's LLVM library and the selected SDK can change while the hashed binary does not; the case `@odin-version` of `tests/verify_reuse.py` requires that such a change is seen |

## 2. User journey

A project builds Raven once for each pin and then runs it hundreds of times:

```sh
odin build vendor/raven/cli -o:size -out:vendor/raven/cli/raven-boot
vendor/raven/cli/raven-boot install bin
```

In a Raven checkout `mise run build:tool DIR` does the same. Every command then prints and returns what it did before, sooner.
A person who works on Raven sees no difference, except that `mise run test` names a procedure that nothing uses.

## 3. Invariants

- T1 For the same arguments, files and environment every command gives the same stdout, stderr, exit status and written files. Two
  things differ by nature: hashes over Raven's own sources or binary (IR worker stamp, tool tree name, keys of the stores) and temporary names.
- T2 Where a procedure is split, checks, messages and side effects keep their order.
- T3 A key covers exactly the facts it covered before. Content is always hashed; no modification time is trusted.
- T4 `program_words` returns the same result for every text, with or without the test before the lexer.
- T5 Locks and private directories live as long as before: the `defer` stays in the procedure whose frame outlives the last user.
- T6 Every production procedure is named outside its own definition, or has a reasoned exception.
- T7 `bin/raven` of Raven's own tests is built with `-o:none`. Checks compile unoptimized.
- T8 Import directions do not change; `verify:packages` keeps its lines.

## 4. Items

### 4.1 `verify:tidy`, and the five dead procedures go

Add `scripts/verify_tidy.py` and the task (section 6). Delete the five procedures of 1.1 with the comment that belongs to each.
`EXCEPTIONS` is then empty. No import becomes unused (checked with `-vet`).

### 4.2 Projects build Raven with `-o:size`

`mise.toml`, directly after `build:raven`:

```toml
[tasks."build:tool"]
description = "Build raven as projects use it (-o:size) and install it with its aliases in DIR (an absolute path)"
usage = 'arg "<dir>" help="Directory that receives raven and its aliases"'
run = [
  "odin build cli -o:size -out:cli/raven-boot",
  'cli/raven-boot install "$usage_dir"',
]
```

- `build:raven` keeps `-o:none`: every check of this repository depends on it, and after an edit it takes 2.5 s.
- DIR has no default. With `bin` as a default, mise would take the optimized binary for a fresh output of `build:raven`, and the tests would run it.
- `raven init` builds nothing itself, so nothing changes there. The IR worker keeps `-o:minimal` (`cli/ir.odin:34`): `-o:size`
  saves 0.3 to 0.4 s in a run with 2,000 vectors and costs 28 s more for its build (run), and recorded command lines name the flag.

README: a section `### Build Raven for a project` before `## Build output` with the two commands of section 2, the sentence
"Raven runs often and is built once for each pin; `-o:size` makes `raven builds odin` more than twice as fast as with `-o:none` and keeps bounds
checks." and the task. In the instruction for a coding agent, step 2, write "rebuild Raven with `-o:size`". Do not edit
`cli/raven-builds.md`: `raven skill` prints it.

### 4.3 Read `vendor` once and lex only what can match

`formal/closure.odin`, first statement of `program_words`:

```odin
// Tokens borrow text, so a text without these words has none of them.
if !strings.contains(text, "system:") && !strings.contains(text, "ODIN_COMPILE_TIMESTAMP") {return nil, false, nil}
```

The caller's `delete` of a nil slice is valid. `reuse/capture.odin`:

```odin
// Adds a tool tree and collects the system library names of its Odin files. Each file is read once.
// lifetime: names belongs to the caller and borrows the text from the cache.
add_tree_words :: proc(c: ^Capture, path: string, names: ^[dynamic]string) {
	program_tree_words(c, path, names)
	add_tree(c, path, tool = true) // from the cache; reports a missing tree as before
}
```

`program_tree_words` becomes `@(private)`, asks for its entry with `entry_of(c, path, strings.has_suffix(path, ".odin"), true)` and
uses `item.text`; the second `entry_of` goes. The order matters: an entry with text also answers a request without text, not the other way round.
`cli/builds_odin_inputs.odin` calls `reuse.add_tree_words(&c, path, &link.libraries)` in place of the two calls. Facts are sorted before they
are hashed, so the key does not depend on the order (T3). The texts were kept in the cache before as well: no new memory.

### 4.4 `cmd_lean`

The private modules (`prove`, `audit`, `olean`) and the native library (`build`, `run`, `bindings`) share only the source file. All
code between the source and the first `switch command` that tests `managed` concerns the first group, since `managed` is false for the second.

```odin
// lifetime: the command arena owns every string.
Lean_Source :: struct {
	file, canonical, run_root: string,
	canonical_ok, in_run, in_output, explicit_src, explicit_out: bool,
	location: Output,
}

lean_source :: proc(file: string) -> Lean_Source
lean_escapes_run :: proc(s: Lean_Source) -> bool
cmd_lean_modules :: proc(command: string, source: Lean_Source) -> int
cmd_lean_native :: proc(command: string, source: Lean_Source, package_dir: string, check_bindings: bool) -> int
lean_initializer :: proc(c_text: string) -> (name: string, ok: bool)
lean_link_library :: proc(lib, init_name, private_c, runtime_c, library: string) -> int
```

- `cmd_lean` keeps the command switch, the operand checks and the `is_file` test. `tests/init_run.py` (`command_labels`) reads the words from
  `case "…":` with one tab inside `cmd_lean`; the word `olean` stays in the first switch.
- `lean_source` reads, in today's order, `managed_run_root`, `lean_real_path`, `find_output`, the two environment variables.
- `lean_escapes_run` is the body of the block `if run_root != "" && !in_run && !explicit_src`, true where it fails today. The caller prints the one message.
- `cmd_lean_modules` holds the rest up to `audit_file("axioms", …)`, with the scratch directory and its `defer`.
- `cmd_lean_native` starts at "build / run / bindings". It owns `native_locks`, `directory` and both `defer`s, because the program that `run` starts still needs them (T5).
  `ctx` shrinks to a local `olean_dir`.
- `lean_initializer` is the search for the unique initializer: ok only for exactly one match. `lean_link_library` starts with `lean --print-prefix` and ends with the run of `cc`.
- Keep this line as it is, once in the file; a mutant edits it:
  `if same_bindings_text(checked_in, out, basename(bindings), generated) {return 0}`.

Target: no procedure of the file above 150 lines.

### 4.5 `cmd_quint`

```odin
quint_codegen_command :: proc(check: bool, manifests: []string) -> int
quint_shrink_command :: proc(args: []string) -> int
quint_traces_command :: proc(cmd: string, args, consumer: []string) -> int
trace_files :: proc(dir: string) -> (files: [dynamic]string, code: int)
quint_operand :: proc(args: []string, i: int, default: string) -> string // today's nested arg_or
```

`cmd_quint` keeps the consumer marker and the command switch with all its words (same reader as above) and `return cmd_refute(rest)`
(a mutant edits it). `quint_traces_command` is everything after the switch; the cleanup and ownership code moves unchanged. `trace_files` reads the directory and
keeps the message `cannot read %s: %v`. The files stay in directory order; only the replay sorts them.

### 4.6 `codegen_generate`

```odin
codegen_fingerprint :: proc(in_: Codegen_Input) -> string
codegen_module :: proc(g: ^Generator, manifest: Json_Dict, modules: Json_List, spec: string) -> (mod: Json_Data, ok: bool)
codegen_variables :: proc(g: ^Generator, mod: Json_Data, modules: Json_List) -> (variables: [dynamic]Variable, ok: bool)
codegen_import_types :: proc(g: ^Generator, declaration: Json_Data, modules: Json_List) -> (ok: bool)
// chosen belongs to the caller and receives the names of the action variables.
codegen_action :: proc(g: ^Generator, variables: []Variable, chosen: ^map[string]bool) -> (declaration, decode: string, ok: bool)
```

The rest (expected fields, header, text of the two files) stays in `codegen_generate`: cutting it further would pass eight values. The error that is
reported is always the first in today's order, so the calls stand in the order of the list. Keep in `cli/codegen.odin`, once each and with the same
indentation of one tab, `append(&digest_input, 0)`, and the condition `if pair.key != "default" && !g.used_paths[pair.key] {`: `tests/native_helpers/mutants.py` edits both.

### 4.7 `ir/cmd/main.odin`

```odin
// What differs between the two freshness checks.
Extraction_Check :: struct {
    comment, ok_text, language, command: string,
    check: proc(existing, fresh_text: string) -> ir.Quint_Check,
}
QUINT_CHECK := Extraction_Check{"//", "the extraction", "Quint", "extract-quint", ir.check_quint_text}
LEAN_CHECK := Extraction_Check{"--", "the Lean extraction", "Lean", "extract-lean", ir.check_lean_text}

check_extraction :: proc(kind: Extraction_Check, source, path, fresh: string) // exits 1 unless fresh
must_load :: proc(path: string, opts: ir.Options) -> ^ir.Module               // exits 1 after load printed why
print_diagnostics :: proc(path: string, diags: []ir.Diagnostic)               // the loop of extract and extract_lean_text
```

`load` keeps its own loop: it fills in a file for a diagnostic without one. Adjust the parameter name of `check` to the declarations in `ir`. The file keeps its
four spaces. It is embedded in Raven, so projects rebuild the worker once.

### 4.8 One owner for four small repetitions

| Repetition | Owner |
| --- | --- |
| Hex text of digest bytes, `cli/build_paths.odin:53` and `cli/codegen.odin:164` | `hex_text :: proc(bytes: []byte) -> string` in `cli/compat_text.odin`; allocates in the command arena |
| Hex loops in `support`: `tree_name` (`files.odin:57`), `manifest_text` (`publish.odin:196`); random names in `replace` (`:330`) and `make_temp_directory` (`:604`) | private in `support/publish.odin`: `hex_into :: proc(out, bytes: []byte)` and `random_name :: proc(out: []byte)` (16 digits of one `rand.uint64()`). Both write into the caller's memory; no allocation moves |
| Selection operands, `cli/renew.odin:78` and `cli/verify.odin:362` | `read_selection :: proc(operands: []string, refuse_options: bool) -> (selection: [dynamic]string, code: int)` beside `selection_operand`. Renewing refuses an option when it reaches it, so an earlier bad path is still reported first |
| `view_root_local` (`ir/advanced.odin:848`) and `expr_root_local` (`ir/borrow.odin:1222`), equal texts | `view_root_local`, now `@(private)` in `ir/advanced.odin` |

`cli` cannot use the private helper of `support` or `reuse`, and exporting three lines is no gain.

### 4.9 Test helpers

`tests/project_verify.py` already imports `computed_output` from `init_run`. It takes `Failed`, `require`, `real_tool`, `shown` and `write` from there too and drops its
equal copies (`:38` to `:52`, `:216` to `:222`). `ROOT` and `TIMEOUT` have the same values in both. Remove imports that become unused.

### 4.10 Notes that describe a past state

One sentence each at the top, no deletion:

| File | Change |
| --- | --- |
| `docs/migration/raven-init.md` | The status line says that steps 3 and 4 are open. They are done: point to `raven-verify.md`, `raven-veil.md`, and to `raven-direct-output.md` for output without the `.raven` link |
| `docs/migration/raven-native.md` | Same pointer; its task texts show the state of that step, `mise.toml` is current |
| `docs/migration/raven-veil.md` | "implemented in the worktree" becomes "implemented" |

### 4.11 Not worth it

- One owner for Lean imports: `parse_import` (`cli/lean.odin:114`) and `formal.lean_source_imports` answer differently, see section 8. A merge changes behaviour.
- One environment list: `reuse_env_name` and `odin_build_env_key` are parts of two keys with different child environments; `VERIFY_REMOVED_ENV` is a third rule.
- A list of tools: `Reuse_Tool` is the only one.
- `same_bindings` and `same_bindings_text`: one prints a published file, the other a private copy; a merge saves four lines.
- `prepare_managed_directory`, `plan_directory`, `part_steps`: long, but one decision each, with tests on every branch.
- Splitting files of `ir` above 1,000 lines: each holds one concept, and up to 90 file-private names per file would become visible in the package. Mutants name the files.
- Repetition between the emitters and vector writers: their output is checked against stored answers, and they may diverge on purpose.
- `legacy_object_get`, `replay_trace` beside `contract_replay_trace`: in `quint-odin`, which stays as it is.
- Report helpers of `tests/adversarial/*/run.py` and builders of `tests/port_regression.py`: small, and only the longest suites would prove the change.
- Starting the version commands side by side: saves about 0.1 s for a process pool with one user.
- Names used only by tests (about 20, such as `load_source`): the tests need them.

## 5. Ownership and failure

All of `cli` and `ir/cmd` allocates in the command arena or for the process; what moves there keeps that owner, and nothing is released alone. No allocation gets a new owner:

- `Lean_Source`, `trace_files`, `codegen_variables`, `read_selection`: command arena. Return dynamic arrays as such, not `list[:]`.
- `chosen` belongs to `codegen_generate` and is lent to `codegen_action` for the call.
- `add_tree_words`: the cache owns texts and paths, the caller owns `names`. On refused memory the capture fails as today: no key, the program is compiled.
- `lean_link_library` and `lean_initializer` own nothing that outlives them; the scratch directory belongs to `cmd_lean_native`.
- No thread, callback or lock is added.

Lean and Quint: nothing new. No state and no arithmetic changes. The existing proofs of `reuse/rule`, the models and replays of the stores and `verify:self` must pass unchanged.

## 6. The check

`mise.toml`, directly after `verify:packages`:

```toml
[tasks."verify:tidy"]
description = "Every production procedure is named somewhere else (scripts/verify_tidy.py)"
run = [
  "python -B scripts/verify_tidy.py --self-test",
  "python -B scripts/verify_tidy.py",
]
```

In `[tasks.test]`, `depends` begins with `"verify:packages", "verify:tidy",`; the rest stays. The task needs neither a build nor an output directory. It takes about one second.

`scripts/verify_tidy.py`, tried on the base commit: the self-test passes and the check names exactly the five procedures of 1.1.

```python
"""Fail when a top-level Odin procedure of a production package is named nowhere else.

  python -B scripts/verify_tidy.py              the check
  python -B scripts/verify_tidy.py --self-test  the check on small fixtures with known answers
  python -B scripts/verify_tidy.py --report     line, length and duplicate counts, never a failure

A name counts when it stands in tracked or new .odin, .lean, .py, .toml or .c text outside its own
definition; Odin comments and documents do not count. A private procedure, and every procedure of
a package main, must be named in its own directory (a file-private one in its own file).
"""

from collections import Counter, defaultdict
import os
from pathlib import Path
import re
import subprocess
import sys

# (file, procedure): why it stays although nothing names it. An entry that is not needed fails.
EXCEPTIONS = {}

SUFFIXES = (".odin", ".lean", ".py", ".toml", ".c")
WORD = re.compile(r"\w+")
TOKEN = re.compile(r'"(?:\\.|[^"\\\n])*"|`[^`]*`|\'(?:\\.|[^\'\\\n])+\'|//[^\n]*|/\*.*?\*/', re.S)
PROC = re.compile(r"([A-Za-z_]\w*)\s*::\s*(?:#force_(?:no_)?inline\s+)?proc\b")
CALLED_BY_NAME = re.compile(r"@\(\s*(?:test|init|fini|export|link_name|raven_\w+)\b|[(,]\s*(?:export|link_name)\b")
WINDOW = 7
LONG = 150


def without_comments(text):
    # Keep line numbers: a comment becomes its own line ends.
    return TOKEN.sub(lambda m: "\n" * m[0].count("\n") + " " if m[0][0] == "/" else m[0], text)


def is_test(name):
    return name.startswith(("tests/", "examples/")) or name.endswith("_test.odin") or "/adv_tests/" in name


def procedures(text):
    """(line, name, attributes, line count, uses of the name inside its own definition)"""
    lines = text.split("\n")
    for i, line in enumerate(lines):
        match = PROC.match(line)
        if not match:
            continue
        first = i
        while first and lines[first - 1].startswith("@"):
            first -= 1
        last = i
        if not line.rstrip().endswith(("}", "---")):
            while last + 1 < len(lines) and not lines[last].startswith("}"):
                last += 1
        body = "\n".join(lines[i:last + 1])
        yield i + 1, match[1], " ".join(lines[first:i]), last - i + 1, WORD.findall(body).count(match[1])


def unused(sources):
    counts, found, mains = {}, [], set()
    for name, text in sources.items():
        if name.endswith(".odin"):
            text = without_comments(text)
            if re.search(r"^package main\b", text, re.M):
                mains.add(os.path.dirname(name))
        counts[name] = Counter(WORD.findall(text))
        if name.endswith(".odin"):
            for line, proc, attributes, _, own in procedures(text):
                counts[name][proc] -= own
                if not is_test(name) and proc != "main" and not CALLED_BY_NAME.search(attributes):
                    found.append((name, line, proc, attributes))
    total, local = Counter(), defaultdict(Counter)
    for name, words in counts.items():
        total.update(words)
        if name.endswith(".odin"):
            local[os.path.dirname(name)].update(words)
    dead = []
    for name, line, proc, attributes in found:
        directory = os.path.dirname(name)
        if re.search(r'private\s*=\s*"file"', attributes):
            uses = counts[name][proc]
        elif "private" in attributes or directory in mains:
            uses = local[directory][proc]
        else:
            uses = total[proc]
        if uses <= 0:
            dead.append((name, line, proc))
    return dead


def check(sources, exceptions):
    dead = unused(sources)
    problems = [f"{name}:{line}: nothing names {proc}; delete it or add a reasoned exception"
                for name, line, proc in dead if not exceptions.get((name, proc))]
    known = {(name, proc) for name, _, proc in dead}
    problems += [f"{name}: the exception for {proc} is not needed" for name, proc in exceptions if (name, proc) not in known]
    return problems


def self_test():
    base = {"p/a.odin": "package p\nused :: proc() {\n}\n", "c/main.odin": 'package main\nimport "../p"\nmain :: proc() {p.used()}\n'}
    dead = "package p\ngone :: proc(n: int) {\n\tif n > 0 {gone(n - 1)}\n}\n"
    at = [("p/b.odin", 2, "gone")]
    cases = [
        ("all used", {}, []),
        ("only itself", {"p/b.odin": dead}, at),
        ("a comment and a document are no use", {"p/b.odin": dead + "// gone\n/* gone\n*/\n", "docs/x.md": "gone"}, at),
        ("a test, a proof or a script is a use", {"p/b.odin": dead, "proofs/X.lean": "theorem t : gone = 1"}, []),
        ("a proc group is a use", {"p/b.odin": dead + "group :: proc{gone}\n", "tests/t.odin": "package t\nx := p.group\n"}, []),
        ("private: another package does not count", {"p/b.odin": dead.replace("gone ::", "@(private)\ngone ::"), "q/q.odin": "package q\nx := gone\n"}, [("p/b.odin", 3, "gone")]),
        ("file: another file does not count", {"p/b.odin": dead.replace("gone ::", '@(private = "file")\ngone ::'), "p/c.odin": "package p\nx := gone\n"}, [("p/b.odin", 3, "gone")]),
        ("package main: a script does not count", {"c/b.odin": dead.replace("package p", "package main"), "tests/t.py": "gone"}, [("c/b.odin", 2, "gone")]),
        ("exported", {"p/b.odin": dead.replace("gone ::", "@(export)\ngone ::")}, []),
        ("a test package is not judged", {"tests/p/b.odin": dead}, []),
    ]
    for label, extra, expected in cases:
        sources = {name: text for name, text in {**base, **extra}.items() if name.endswith(SUFFIXES)}
        if unused(sources) != expected:
            sys.exit(f"verify:tidy self-test: {label}: {unused(sources)} instead of {expected}")
    sources = {**base, "p/b.odin": dead}
    if len(check(sources, {})) != 1 or check(sources, {("p/b.odin", "gone"): "kept"}) or \
       len(check(sources, {("p/b.odin", "gone"): ""})) != 1 or len(check(base, {("p/a.odin", "used"): "kept"})) != 1:
        sys.exit("verify:tidy self-test: exceptions")
    print(f"verify:tidy self-test: {len(cases) + 4} cases")


def report(sources):
    production = {name: text for name, text in sources.items() if name.endswith(".odin") and not is_test(name) and ".gen." not in name}
    lengths = [(count, name, line, proc) for name, text in production.items()
               for line, proc, _, count, _ in procedures(without_comments(text))]
    kept, places = {}, defaultdict(list)
    for name, text in production.items():
        stripped = [(i, re.sub(r"\s", "", line)) for i, line in enumerate(without_comments(text).split("\n"), 1)]
        kept[name] = [item for item in stripped if len(item[1]) > 1 and not item[1].startswith("import")]
        for i in range(len(kept[name]) - WINDOW + 1):
            places[tuple(line for _, line in kept[name][i:i + WINDOW])].append((name, i))
    repeated = {(name, i + k) for found in places.values() if len(found) > 1 for name, i in found for k in range(WINDOW)}
    print(f"{len(production)} production files, {sum(text.count(chr(10)) for text in production.values())} lines, {len(lengths)} procedures")
    print(f"{sum(n > LONG for n, *_ in lengths)} procedures over {LONG} lines, {len(repeated)} lines in repeated blocks of {WINDOW} or more")
    for count, name, line, proc in sorted(lengths, reverse=True)[:12]:
        print(f"{count:5} {name}:{line} {proc}")


def main(argv):
    if argv == ["--self-test"]:
        return self_test()
    if argv not in ([], ["--report"]):
        sys.exit("usage: verify_tidy.py [--self-test | --report]")
    listed = subprocess.run(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"], check=True, capture_output=True)
    names = sorted(set(os.fsdecode(listed.stdout).split("\0")) - {""})
    sources = {name: Path(name).read_text(encoding="utf-8", errors="replace") for name in names
               if name.endswith(SUFFIXES) and not name.startswith("vendor/") and Path(name).is_file()
               and name != "scripts/verify_tidy.py"}
    if argv:
        return report(sources)
    problems = check(sources, EXCEPTIONS)
    if problems:
        sys.exit("\n".join(problems))
    print(f"verify:tidy: every production procedure is named; {len(EXCEPTIONS)} exceptions")


if __name__ == "__main__":
    main(sys.argv[1:])
```

It is conservative: a public name that also exists in another package, or that stands in a string of a test, counts as used. It never removes anything.

## 7. Acceptance

Expected values come from the base commit, from literals or from the rule stated here, never from the new code.

- A1 `mise run verify:tidy` passes; with the base sources it names the five procedures and exits 1.
- A2 `formal/closure_test.odin`, `closure_program_words`: a text with neither word gives no name, no timestamp, no error; `"system:"` only in a comment gives none; `ODIN_COMPILE_TIMESTAMP` without `system:`
  is still found (existing case).
- A3 `reuse/reuse_test.odin`, new `tree_words`: a tree with `a.odin` (`foreign import x "system:zed"`), `sub/b.odin` (no name) and `c.txt` (`"system:no"`). `add_tree` followed by
  `program_tree_words` on one cache, and `add_tree_words` on a fresh one, give the same key and the names `{"zed"}`. Then on a third cache call `program_tree_words`, rewrite `a.odin`, call `add_tree`:
  the key is still the first one, so the second step did not read the file. A missing tree gives `input does not exist`.
- A4 `cli/cli_test.odin`, new `test_lean_initializer`: none, two and exactly one line `LEAN_EXPORT lean_object* initialize_X(uint8_t …` ; a line without `(uint8_t`; a name with `-`. Only the single valid line is ok.
- A5 `support/support_test.odin` and `cli`: `hex_into` and `hex_text` of `{0x00, 0x0f, 0xa0, 0xff}` give `000fa0ff`. The names of output directories do not change (`test:cli`).
- A6 Comparison with the base (T1). Unpack `git archive 843450b` in `$TMPDIR`, build `cli` there and here with `-o:none`, and run both in equal scratch projects. Compare exit status, stdout, stderr and written files for:
  every usage error of `lean`, `quint` and `ir` (missing, extra and dashed operands, a missing file); `lean prove`, `audit`, `olean`, `bindings`, `bindings --check` fresh and stale, `build`, `run`; `quint codegen`, `check-codegen` fresh, stale and with each
  broken manifest of `tests/codegen_negative`, `shrink`, `simulate`, `test`, `replay`; `ir check-quint` and `check-lean` fresh, stale, edited and without a header; `ir check` of a rejected file; `verify --list`; `codegen --all` with a bad path before an option. Replace only the scratch path and the hashes of T1.
- A7 The `-o:size` binary passes as well: `mise run build:tool "$TMPDIR/tool"`, then `RAVEN_TEST_BINARY="$TMPDIR/tool/raven"` with `tests/project_verify.py` and `tests/veil_cli.py`. Once, outside `mise run test`.
- A8 Time, five runs each, median of wall and user CPU, base `-o:none` against new `-o:none` and new `-o:size`: a scratch project whose test package imports `core:fmt`, `core:testing` and `vendor:miniaudio`, and `raven builds odin build cli -o:none`.
  Expected from 1.2: user CPU falls to a quarter or less with `-o:size`. Report what was measured, also if it is less.

Mutation controls. Each is applied in a scratch copy, must fail for the stated reason, and the unchanged copy must pass:

- C1 (tried in a scratch copy) Add `orphan_helper :: proc() {}` to `formal/scan.odin`: `verify:tidy` exits 1 and names file, line and procedure. The same procedure named only in a comment or in a `.md` file: still 1.
- C2 Drop the `ODIN_COMPILE_TIMESTAMP` half of the test in `program_words`: `closure_program_words` fails.
- C3 `program_tree_words` asks for the entry without text: `tree_words` loses `zed`.
- C4 In `lean_initializer` accept two matches: `test_lean_initializer` fails.
- C5 In `check_extraction` treat `.Edited` as `.Ok`: `test:ir` or A6 reports the edited extraction as accepted.
- The existing mutants of `test:native-helpers`, `test:project-verify` and `test:verify-reuse` must still find their texts.

Swapping the two calls in `add_tree_words` changes only the time; no test rejects it. A8 shows it.

## 8. Wrong behaviour found, not changed

Copy these into the notes with their input.

- W1 (run) `parse_import` works on lines and does not know block comments. `P.lean` with `/-`, `import Broken`, `-/` and a valid theorem, beside a `Broken.lean` that does not compile: `lean P.lean` exits 0, `raven lean prove P.lean` compiles `Broken.lean` and fails.
- W2 (read) The key of a build part of `raven verify` does not contain `C_INCLUDE_PATH`, `COMPILER_PATH`, `GCC_EXEC_PREFIX`, `TOOLCHAINS` or `SOURCE_DATE_EPOCH` (`reuse_env_name`, `cli/verify_reuse.odin:52`), but its compiler inherits them. Input: verify, change `C_INCLUDE_PATH`, verify again: the pass is reused. `raven builds odin` has them in its key.
- W3 (read) The same part identifies the C toolchain as `cc`, while Odin starts `clang` or `ODIN_CLANG_PATH`. Changing that `clang` file alone keeps the key.

## 9. Boundaries and files

No import is added or removed between packages. Metal, native and platform code is not concerned: there are no Gekko gaps, and nothing here is repeated between Emaki and Bukko.

| Change | Files |
| --- | --- |
| Add | `scripts/verify_tidy.py`, `docs/migration/raven-tidy.md` |
| Odin | `cli/lean.odin`, `cli/quint.odin`, `cli/codegen.odin`, `cli/build_paths.odin`, `cli/compat_text.odin`, `cli/renew.odin`, `cli/verify.odin`, `cli/builds_odin_inputs.odin`, `formal/closure.odin`, `reuse/capture.odin`, `support/files.odin`, `support/publish.odin`, `ir/advanced.odin`, `ir/borrow.odin`, `ir/mono.odin`, `ir/types.odin`, `ir/vectors_lean.odin`, `ir/cmd/main.odin` |
| Tests | `formal/closure_test.odin`, `reuse/reuse_test.odin`, `cli/cli_test.odin`, `support/support_test.odin`, `tests/project_verify.py` |
| Other | `mise.toml`, `README.md`, the three notes of 4.10 |

New public name between packages: `reuse.add_tree_words`. `reuse.program_tree_words` becomes private; only `cli` used it.

## 10. Instructions

Check with the type check of the workflow after every edit; build only what is then run. Run at most two heavy commands at once.

1. Save the base: archive of `843450b` in `$TMPDIR`, its `cli` built with `-o:none`, the output of `--report`, and the times of A8.
2. Add `scripts/verify_tidy.py` and both tasks (section 6, 4.2). See the check fail with five names. Delete the five procedures. See it pass.
3. 4.3 with A2 and A3. Write A3 first with the calls of the base; it must give the names and the key.
4. 4.8: `hex_text`, `hex_into`, `random_name`, `read_selection`, `view_root_local`. Run the unit tests of `support` and `cli`.
5. 4.6. Run `python -I -B tests/native_helpers/run.py`.
6. 4.5, then 4.4 with A4. Move code first and change nothing else; compare the moved text with `git diff --color-moved`.
7. 4.7. Run `tests/ir_extraction_io.py`, `tests/ir_arguments.py` and `tests/stage6_ir.py`.
8. 4.9 and 4.10, README.
9. Search the anchors of `tests/native_helpers/mutants.py`, `tests/project_verify.py`, `tests/verify_reuse.py`, `tests/build_reuse.py` and `tests/adversarial/self/run.py` in the changed files: each still occurs exactly once.
10. A6, A7, C1 to C5, A8.
11. Gate tasks: `verify:tidy`, `verify:packages`, `test:cli`, `test:project-verify`, `test:verify-reuse`, `test:native-helpers`, `test:veil`. Beyond the gate, because the files changed: `verify:self`, `test:build-reuse`, `verify:init`, `test:ir`, `test:ir-allocation`.
12. Run the safety check against the base. Fill in section 11. Copy section 8 and the evidence into the notes.

If an item cannot keep T1, leave it out and say so; the others do not depend on it, except that 4.4 to 4.7 come after 4.1.

## 11. Implementation results

| Measure | Base | After |
| --- | --- | --- |
| Production lines, procedures | 41,707, 1,683 | 41,692, 1,701 |
| Procedures over 150 lines | 17 | 13 |
| Lines in repeated blocks | 610 | 555 |
| Unused procedures | 5 | 0 |

The four split entry points are now 49 lines (`cmd_lean`), 48 (`cmd_quint`), 96
(`codegen_generate`) and 111 (IR worker `main`). The longest Lean command
procedure is `cmd_lean_native` at 149 lines.

Each benchmark median uses five confirmed cache hits after a warm-up on Darwin
arm64. All of the reused programs were compiled with `-o:none`.

| Package | Base `-o:none` wall / user CPU | After `-o:none` wall / user CPU | After `-o:size` wall / user CPU |
| --- | --- | --- | --- |
| Test importing `vendor:miniaudio` | 1.00 s / 0.78 s | 0.70 s / 0.54 s | 0.27 s / 0.13 s |
| `cli` build | 0.28 s / 0.19 s | 0.28 s / 0.19 s | 0.14 s / 0.05 s |

The tidy check and its baseline control, the focused unit tests, and controls C1–C5
passed. The optimized installation passed the project verification and Veil CLI
suites. The kernel extraction remained fresh and its 313 theorems passed the
axiom audit.

The base comparison exercised 140 command cases. Exit statuses, stdout and
stderr matched after accounting for temporary paths, Quint's elapsed time and
`diff`'s file times. Captured artifacts matched after accounting for the creation
times Quint writes to traces, with one remaining byte comparison for the
native executable from `lean build`. Running the same build three times with the
base Raven binary produced three different native executables. Each executable
exited successfully with the same output. A follow-up fixture used Odin's
single-thread, single-module build for the same package. Two base runs and the
current run produced identical 378,000-byte executables. The default compiler
output remains non-reproducible.

## 12. Left open

W1 to W3 need a decision by the owner, since repairing them changes verdicts or keys. The build tasks of other projects and of the project template live in their own repositories: they get `-o:size` when they
move their pin. An optimized IR worker, and more than one checker for unused constants or types (a search found none today), are not planned.
