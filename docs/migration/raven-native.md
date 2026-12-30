# Step 2: the Python helpers in Odin

Steps 3 and 4 are covered in [verification](raven-verify.md), [Veil](raven-veil.md) and [output without the `.raven` link](raven-direct-output.md). The current task definitions are in `mise.toml`.

Status: steps 1 and 2 implemented and joined (see the status section before section 13). Base commit `32b596f656173dc72175adc26c713a25de70b11a` (called BASE below).

The owner's goal is that model, proof, bindings, replay and freshness checks need the
`raven` command and nothing else. The plan has four steps: 1 `raven init`, 2 this one,
3 `raven verify`, 4 the migration of the template and the projects. This slice replaces
the six Python programs that `raven` starts with Odin code in the same binary. Step 1 was
built in parallel and is described in [raven-init.md](raven-init.md). Sections 1 to 12 describe
this step on BASE; **section 14 describes both steps joined and wins where they differ.**

There is no Rust reference. The reference is what the six files do at BASE under the
pinned Python 3.13.18.

## 1. Current gap

| Helper | Lines | Started from | What it does |
|---|---|---|---|
| `quint-odin/codegen.py` | 501 | `cli/quint.odin:172` | typed Odin decoders from Quint's typechecked IR |
| `quint-odin/shrink.py` | 264 | `cli/quint.odin:76`, `:204` | smallest failing prefix of an ITF trace |
| `lean-odin/bindings.py` | 163 | `cli/lean.odin:414` | Odin wrappers from the C prototypes and the export table |
| `lean-odin/audit_axioms.py` | 115 | `cli/lean.odin:29` (`AUDIT`), used at the end of `lean_build_module`, in `prove`/`audit` and twice in `build` | runs `Audit.lean` over an isolated olean |
| `cli/build_paths.py` | 374 | `cli/run_dir.odin:33-51`, embedded with `#load` | per-checkout output directory, links, migration |
| `cli/run_dir.py` | 33 | `cli/run_dir_posix.odin:54`, embedded | identity check and removal of a private run |

Consequences today:

- Every command that prepares output needs Python 3.11 or later, because `build_paths.py`
  imports `tomllib` when a `config.toml` exists. `raven builds run` fails with 127 without
  Python (`cli/run_dir.odin:21-24`).
- `raven quint codegen` and `shrink` search for a script in `quint-odin/` or
  `vendor/raven/quint-odin/` of the current directory (`quint_helper`,
  `cli/quint.odin:28-38`). `raven lean` needs `lean-odin/audit_axioms.py` and
  `lean-odin/bindings.py` relative to the current directory. This is why projects carry links.
- `RAVEN_PREPARE_CALLBACK` exists only so that a Python child can call `raven` back
  (`cli/main.odin:348`).
- `python cli/build_paths.py` is the bootstrap of the mise tasks (`mise.toml:148`, `:152`),
  before a `raven` binary exists.
- A failed run can leave a truncated file: `codegen.py` opens the checked-in files with
  `"wb"`, and `cli/lean.odin:410` truncates `$RAVEN_LEAN_OUT/<lib>.odin` before the generator runs.

Two statements of the brief did not match the code at BASE:

- **No test in `tests/adversarial` patches Python text.** The suite only calls the helpers
  (`tests/adversarial/itf/run.py:222`, `:305`) and records the calls to a fake `python`
  (`tests/adversarial/cli`). The nearest controls are the 21 `patch.object` fault
  injections in `tests/build_paths.py` and the module substitutions in
  `tests/port_regression.py`. Section 8 keeps all of them and adds 18 source mutants.
- `odin check cli -vet` fails at BASE (`cli/ir.odin:10`, unused `core:strconv`), so the cheap
  type check leaves this package to its build. This slice removes the import, and from then
  on `cli` is really checked.

Work outside this repository that depends on the files is listed in section 10.

## 2. User journey

1. A user with `raven`, `quint` and `lean` on PATH, and no Python, runs
   `raven quint codegen model/raven.model.json`, `raven quint shrink t.json s.json --runner bin/r`,
   `raven lean prove P.lean`, `raven lean bindings`, `raven builds run -- prog`. All work from
   any directory that holds the inputs. No script or link is looked up.
2. The files, messages and exit codes are the same as before, so checked-in generated files
   stay fresh. An existing checkout keeps its output directory: the directory name contains a
   digest of the resolved path, and that digest must not change.
3. A script that called a helper directly uses the command in section 10.

## 3. The compatibility contract

For each input the following are compared with BASE: exit code, standard output, standard
error, and the name, bytes and mode of each file left behind. They are equal except for the
rules below. This table is the complete list of allowed differences. A reviewer accepts or
rejects each line; the implementation may not add one silently.

| Id | Difference | Reason |
|---|---|---|
| N1 | An uncaught Python exception printed a traceback. `raven` prints only its last line, `Type: message`, byte-equal (`FileNotFoundError: [Errno 2] No such file or directory: 'spec.qnt'`, `json.decoder.JSONDecodeError: ...`, `UnicodeDecodeError: ...`). Exit 1. | The frames name files of the interpreter. `tests/placement_cli.py` reads this last line. |
| N2 | JSON that is well formed but has the wrong shape (a missing key, a list where a name belongs, a list or object as a scalar manifest value): exit 1, no stdout, no file written, stderr is our own message with the prefix of the tool. | Python raised `KeyError`, `TypeError` or `AttributeError`, or printed the repr of a container into generated code. |
| N3 | After a failure the previous output file is unchanged. Python left it truncated or partly written. When the second of two generated files cannot be written, no `wrote` line is printed for the first. | Required by the owner. |
| N4 | If several Lean exports lack a C prototype, the first in the order of the export table is named. | Python iterated over a set, in an order that changes from run to run. |
| N5 | JSON nested deeper than 2000, or Quint types nested deeper than 400 (`codegen: type: Quint type nested deeper than 400`), are refused with exit 1. Python stopped at an unspecified depth: the parser between 9000 and 20000, nested tuples between 480 and 900. | A fixed bound instead of a stack overflow. Quint produces neither. |
| N6 | SIGINT, SIGTERM and SIGHUP end `raven` itself with 128+n. Scratch below `.raven` can remain. A published file is always the old or the complete new one. `builds migrate` rolls back first (Python did this for SIGINT only). | There is no child to absorb the signal. |
| N7 | `RAVEN_TOOL_PYTHON`, `RAVEN_TOOL_PYTHON3` and `RAVEN_TOOL_PYTHON3_13` have no effect, and the message `cannot find Python for verification storage` is gone. | Nothing starts Python. |
| N8 | The argparse interface of `build_paths.py` (`--help`, abbreviated options) is not kept. Section 4 gives the options of the commands. | It was never a `raven` interface. |
| N9 | Helper scratch paths are absolute and output lives in the decided directory. Audit storage errors name the resolved path. | [Direct output migration](raven-direct-output.md) |

Text is UTF-8 whatever the locale. Bytes that are not UTF-8 in a path are printed to stderr as
`\udcXX`, as Python does.

Kept on purpose, although the text looks odd, because tests or projects read it:

- `usage: shrink.py TRACE NEW_FILE [--runner BIN]`, `codegen: usage: codegen.py generate|check MANIFEST`,
  `usage: bindings.py ...`, `audit: usage: audit_axioms.py ...`.
- `invalid build root None` from a migration: the command never passes a root.
- `codegen` and `check-codegen` use `RAVEN_TOOL_QUINT` when set and otherwise find `quint` on PATH.

## 4. Commands

Existing commands keep their arguments. New forms:

```text
raven home [--project DIR]
raven builds path|prepare|migrate [--project DIR]
raven lean audit-file axioms|defs FILE
raven lean audit-file exports FILE OUT.json
raven lean bindings-file MODULE.c EXPORTS.json [ODIN_PACKAGE [LIBRARY]]
```

- `--project DIR` replaces `build_paths.py --project DIR`. The default is `.`. It may appear once.
  A missing or empty value, a repeated option or another word keeps today's usage error (exit 2,
  `raven: expected raven home` or `BUILDS_ACTIONS`). `raven builds home` stays accepted.
- `audit-file` has the arguments and output of `audit_axioms.py`. It audits this one file with the
  caller's `LEAN_PATH` and does not build imports; `raven lean audit` still does. It needs no
  prepared output beyond `.raven/audit`, which it creates as the script did.
- `bindings-file` has the arguments and output of `bindings.py` and writes to stdout only after
  the whole text exists.
- `codegen.py generate|check M` is `raven quint codegen|check-codegen M`.
  `shrink.py T N --runner B` is `raven quint shrink T N --runner B`.

Both `audit-file` and `bindings-file` are dispatched in `cmd_lean` before the check for a Lean
file. `audit-file` calls `use_mise_lean` first, `bindings-file` does not need Lean.

## 5. Package boundaries

All new code is in the existing package `cli` (package `main`), as separate files.

Reasons: projects rebuild `raven` from the glob `vendor/raven/cli/*.odin`. A new package
directory would not be in that glob, and a project that updates its pin would keep a stale
binary. (Step 1 adds such a directory, `support`, and embeds more files, so the lists must be
extended anyway: pattern P9 in section 10.) The helpers have one consumer. `quint-odin` stays free of `cli`, which
`verify:packages` checks. The strict parser in `quint-odin/json_strict.odin` cannot be
reused: it refuses duplicate keys, floats and lone surrogates that Python's `json` accepts.

Decisions are separated from IO inside the package: the procedures marked *pure* take bytes
and return text or an error. They read no file, environment or clock.

| File | Content | Limit |
|---|---|---|
| `cli/compat_text.odin` | UTF-8 decoding, repr, newline and whitespace rules, errno text | 350 lines |
| `cli/compat_printable.gen.odin` | 713 ranges that `str.isprintable` rejects (Unicode 15.1) | generated |
| `cli/compat_json.odin` | JSON reader and writers | 500 |
| `cli/compat_toml.odin` | TOML 1.0 reader | 750 |
| `cli/compat_path.odin` | lexical path rules, `realpath`, `expanduser` | 300 |
| `cli/publish.odin`, `publish_posix.odin`, `publish_windows.odin` | complete-or-nothing files, exclusive rename | 300 |
| `cli/alloc.odin` | the allocator that stops the process when memory ends | 60 |
| `cli/codegen.odin`, `cli/codegen_types.odin` | port of `codegen.py` | 800 |
| `cli/shrink.odin` | port of `shrink.py` | 400 |
| `cli/bindings.odin` | port of `bindings.py` | 300 |
| `cli/audit.odin` | port of `audit_axioms.py` | 200 |
| `cli/build_paths.odin` | policy, prepare, home | 450 |
| `cli/build_migrate.odin` | migration and rollback | 500 |
| `cli/run_dir_posix.odin` | the identity check and removal move into this file | changed |

### API inside the package

```odin
// compat_text.odin
Text_Error :: struct { kind: string, message: string, errno: int } // kind "" means none; "ValueError", ...
decode_utf8_strict  :: proc(data: []byte) -> (text: string, err: Text_Error)      // pure
decode_utf8_replace :: proc(data: []byte) -> string                               // pure
universal_newlines  :: proc(text: string) -> string                               // pure
py_repr             :: proc(text: string) -> string                               // pure
strip_unicode       :: proc(text: string) -> string                               // pure, borrows text
os_error            :: proc(errno: int, path: string, second := "") -> Text_Error // pure
write_stderr        :: proc(text: string)  // replaces what stderr cannot show by \udcXX or \udXXX
report_uncaught     :: proc(err: Text_Error) -> int // N1: "Kind: message", returns 1

// compat_json.odin
Json_Number_Int   :: distinct string // canonical digits, no limit up to 4300 (as Python)
Json_Kind_Null    :: struct {}
Json_Pair         :: struct { key: string, value: Json_Data }
Json_Dict         :: distinct []Json_Pair // first position, last value of a repeated key
Json_List         :: distinct []Json_Data
Json_Data         :: union { Json_Kind_Null, bool, Json_Number_Int, f64, string, Json_List, Json_Dict }
json_loads        :: proc(text: string) -> (value: Json_Data, err: Text_Error) // pure
json_dumps        :: proc(value: Json_Data, indent := 0) -> string             // pure
json_truthy       :: proc(value: Json_Data) -> bool                            // pure
json_scalar_text  :: proc(value: Json_Data) -> (text: string, ok: bool)        // str(); false for containers
float_repr        :: proc(value: f64) -> string                                // pure

// compat_toml.odin
toml_build_dir :: proc(text: string) -> (value: Json_Data, state: Toml_Build, err: Text_Error) // pure
Toml_Build     :: enum { Absent, Not_A_Table, Present } // the zero value never names a directory

// publish.odin
publish_files     :: proc(files: []Output_File) -> Text_Error  // all temporaries first, then renames
publish_exclusive :: proc(path: string, data: []byte) -> Text_Error // fails when path exists
rename_exclusive  :: proc(source, destination: string) -> Text_Error

// ports
codegen_render :: proc(in_: Codegen_Input) -> (files: [2]Output_File, err: string, ok: bool) // pure
cmd_codegen    :: proc(mode, manifest: string) -> int
shrink_scan    :: proc(text: string) -> (trace: Trace_Spans, err: string)      // pure
shrink_prefix  :: proc(trace: Trace_Spans, n: int) -> string                   // pure
cmd_shrink     :: proc(trace, output, runner: string, implicit: bool) -> int
bindings_render :: proc(c_text: string, exports: Json_Data, c_name, exports_name, pkg, library: string) -> (text, err: string, ok: bool) // pure
audit_file     :: proc(mode, file, out: string) -> int
build_paths    :: proc(action: string, project := ".") -> int // same name and callers as today
```

`Output_File` is `struct { path: string, data: string }`.

## 6. Rules that decide equality

An engineer who gets one of these wrong still passes the simple examples. Each has a test.

### Text, JSON, errors

1. Offsets in messages count code points, not bytes. JSON errors end in
   `: line L column C (char N)`. The messages are those of Python 3.13, including
   `Illegal trailing comma before end of object` and `... of array`, whose position is the comma.
2. The manifest and the spec are read as bytes. The IR, the export table, the C file and the audit
   result are text files: `\r\n` and `\r` become `\n` before parsing. The manifest is not converted.
3. A byte order mark gives `Unexpected UTF-8 BOM (decode using utf-8-sig)` at char 0.
4. Accepted: duplicate keys (first position, last value), `NaN`, `Infinity`, `-Infinity`, floats
   that overflow to infinity, lone surrogate escapes. A surrogate is stored as its 3-byte form,
   which cannot come from valid input, and refused when a file is written (`UnicodeEncodeError`, N1).
   An integer with more than 4300 digits is the `ValueError` of Python.
5. `json_dumps` escapes only `"`, `\`, and characters below 0x20 (`\n \r \t \b \f`, others
   `\u00xx`). Floats use the shortest text that reads back, exponent form when the exponent is
   below -4 or at least 16, two exponent digits, `.0` for whole numbers. `core:strconv` prints
   `+5` and `+1e+15`, so the digits are taken from its `'e'` form and laid out here.
   `parse_f64` returns `ok = false` together with infinity for `1e400`; that is not an error.
6. Truncated or invalid UTF-8 is replaced by one U+FFFD per maximal invalid part.
7. `os_error` gives `[Errno 2] No such file or directory: 'x'`, with ` -> 'y'` for symlink and
   rename. Quotes and escapes follow `repr`: single quotes unless the text has `'` and no `"`.

### Codegen

1. Order of work: manifest, spec, prepare output, typecheck, render, write. A missing spec is
   reported before anything is prepared.
2. `quint typecheck SPEC --out ABSOLUTE/.raven/typecheck.XXXXXXXX/result.json`. Its output is
   discarded. Status text: the exit code, `-N` for a signal, `null` if it cannot start.
3. The counter for `Rec_N`, `Tuple_N`, `decode_set_N`, `decode_list_N`, `decode_map_N` is shared.
   Sets, lists and maps take their number after their elements, tuples and records before.
4. The memo key is the structural key, `@` and the path. The structural key is computed first and can
   itself report a row error, so the order decides which message appears.
5. Declarations and decoders sort by class (`_`, digit, letter), lower-cased character, then length,
   then lower case before upper case. Names are ASCII here because `ident` has checked them.
6. Fingerprint: SHA-256 of spec bytes, one zero byte, manifest bytes.
7. An absolute manifest path that is already normal is made relative to the working directory;
   any other path is used as given. `check` compares decoded text and names the path the user gave.
8. Falsy manifest values (`null`, `""`, `0`, `false`, `[]`, `{}`) count as absent.

### Shrink

1. The input is decoded with replacement, then only cut and joined. It is never re-serialised.
2. A token that is not a string or container ends after at most 4096 code points. A number of 4097
   digits is therefore refused with `unexpected character at offset`.
3. Nesting deeper than 256 is refused. Top-level keys are compared after unescaping.
4. `loop` is kept if its text is not an integer or if its value is below the prefix length. The value
   can be larger than 64 bits: compare sign, stripped length and digits.
5. Each prefix is probed twice. The two results must be equal in verdict, step, action and kind.
6. The runner's stderr is decoded with replacement and universal newlines, then split at `\n`.
   A step number is an integer of any size and is printed without leading zeros.
7. The first output line is found by the literal prefix `CASE step `. Status text is `null` for a signal.
8. The case file is `.raven/shrink.XXXXXXXX/case.json`, relative, because the runner prints it back.
9. For a runner built by `raven`, `RAVEN_RUNNER_BIN` stays set in the environment of the runner.

### Bindings and audit

1. Validation order: every export (name, reserved, duplicate, parameters, types), then the C file,
   then missing on either side, then each export in name order (arity, parameters, result).
2. `[^)]*` in the prototype can contain newlines, and `$` accepts the end of the file.
3. An empty parameter list and `void` mean zero parameters. A single space means one empty parameter.
4. The audit directory is `ABSOLUTE/.raven/audit/run.XXXXXXXX`. Its name appears in Lean's messages.
   It is first on `LEAN_PATH`. The compiler is `RAVEN_TOOL_LEAN` or `lean`; if that has a directory,
   the directory goes to the front of PATH for the two Lean processes only.
5. `Audit.lean` is embedded with `#load("../lean-odin/Audit.lean")` and written into the audit directory.
   The checked digest in `tests/port_regression.py` stays.

### Output paths

1. The checkout directory name is `SLUG-DIGEST`: runs of bytes outside `[A-Za-z0-9._-]` become one
   `-`, then 64 characters, then `.` and `-` are stripped from both ends, then `project` if empty.
   The digest is the first 16 hex digits of the SHA-256 of the resolved path bytes.
2. **The path is resolved by our own `realpath`, not by `os.get_absolute_path`.** Python walks the
   components with `lstat` and `readlink` and keeps the spelling the user gave. The platform call
   returns the spelling on disk on a case-insensitive volume. That would change the digest and
   detach a checkout from its output.
3. Strict and non-strict resolution differ: strict stops at the first missing component and names it.
   A link loop is an error only in strict mode.
4. `exists`, `is_dir`, `is_file` and `is_symlink` return false for ENOENT, ENOTDIR, EBADF and ELOOP
   only. Every other error is reported.
5. Policy order: `RAVEN_BUILD_ROOT`, then `$XDG_CONFIG_HOME/raven/config.toml` or
   `~/.config/raven/config.toml`, then `~/.builds/raven`. Empty variables count as unset.
   A path keeps `..` and exactly two leading slashes, and drops `.` and repeated slashes.
6. The whole TOML document is validated, also tables that Raven does not read, with the messages and
   `(at line L, column C)` of `tomllib`. The reference is `tomllib/_parser.py` and `_re.py` of
   Python 3.13.18.
7. All failures print `Raven output setup failed: MESSAGE` and exit 1.

### Languages of the former regular expressions

Each becomes one procedure. The unit test holds the shortest accepted word, the listed borders on
both sides, and every single byte 0 to 255 at the first and last position.

| Procedure | Accepts | Borders tested |
|---|---|---|
| `is_identifier` | `[A-Za-z_][A-Za-z0-9_]*`, whole text | empty, `9a`, `a\n`, `é` |
| `is_reserved_type` | `Rec_` or `Tuple_` and one or more ASCII digits | `Rec_`, `Rec_0x`, `XRec_0` |
| `is_package_name` | `[a-z][a-z0-9_]*` | `Pkg`, `_a`, `a\n` |
| `is_library_name` | `[A-Za-z][A-Za-z0-9_]*` | `9x`, `_x` |
| `is_export_name` | `raven_[a-z0-9_]+` | `raven_`, `raven_A`, trailing newline |
| `is_reserved_export` | starts with `raven_initialize` or `raven_is_initialized`, then `_` or the end | `raven_initializer`, `raven_initialize_` |
| `next_prototype` | at a line start `LEAN_EXPORT `, non-space text, one space, `raven_` and ASCII word characters, `(`, no `)`, `);`, line end | two spaces, NBSP in the type, `) ;`, comment after `;`, parameter list over two lines |
| `scan_token` | 1 to 4096 code points outside `, ] } : " { [` and the space set below | 4096 and 4097, U+FEFF, U+180E |
| `parse_diagnostic` | `PATH step DIGITS action WORD`, optional ` kind [A-Za-z0-9_]+`, rest ignored | ` kind ` without a word gives `LEGACY`, tab instead of space |
| `is_decimal` | optional `-`, one or more ASCII digits | `-`, `+1`, `007`, Arabic digits |
| `is_run_name` | `run.` and 16 of `[0-9a-f]` | 15, 17, upper case |
| TOML number, date, time | as `tomllib/_re.py` | `0x_1`, `1__0`, `1.`, `24:00:00`, `2023-02-29` |

Space set of the shrinker: U+0009 to U+000D, U+0020, U+00A0, U+1680, U+2000 to U+200A, U+2028,
U+2029, U+202F, U+205F, U+3000, U+FEFF.

## 7. Ownership, failures, interruption

**Memory.** `main` owns one growing arena. All helper memory comes from `context.allocator` and lives
until the command ends; nothing is freed separately. Pure procedures return text in that arena.
No thread is started, and no pointer is kept across calls.

**Failed allocation.** Many existing helpers ignore allocation errors, and a failed `append` is silent.
`fatal_allocator` wraps the arena: if any allocation or growth fails, it writes
`raven: out of memory` to stderr and exits with 1. It uses no memory for this. As a file is
published only from finished text, a failure cannot leave a partial result. `main` installs the wrapper;
unit tests use the plain allocator.

**Files.** `publish_files` works in this order:

1. Resolve a symlink at the destination, so that the link stays and its target changes, as today.
   A destination that exists and is not a regular file (a device or FIFO) is written in place in step 4.
2. Create `.NAME.raven-PID` beside each destination with `O_CREAT|O_EXCL|O_NOFOLLOW` and mode 0666
   less the umask, or the mode of the existing file.
3. Write in a loop that handles short writes and EINTR, then close and check the result.
4. When all temporaries are complete, rename them in order.
5. On an error remove each temporary and return the error text with the destination as its path.

INT, TERM and HUP are blocked from step 2 to the end, then restored, so a temporary can remain only
after SIGKILL. `publish_exclusive` renames without replacing (`renamex_np` with `RENAME_EXCL` on
macOS, `renameat2` with `RENAME_NOREPLACE` on Linux) and falls back to `link` and `unlink` if the
file system does not support it. It never opens the destination.

Two generated files cannot be replaced in one atomic step. If the process dies between the two
renames, one is new and one is old, both complete, and `check-codegen` reports the old one.
Codegen preserves byte-identical regular files after checking the destination. Changed files still
go through staging, and a destination symlink keeps pointing to its original target.

**Children.** Every child is waited for. Stdout and stderr are drained together through
`os.process_exec`. A child killed by a signal is a failure with the text given in section 6.

**Migration.** The steps and the rollback order of `migrate_pair` stay as they are, with every message.
Copies keep data, mode, access and modification time in nanoseconds, the file flags on macOS and the
extended attributes on Linux, as `shutil.copy2` did. FIFOs are recreated and never opened. A tree is
removed by descriptor with `openat`, `fstatat` and `unlinkat`, never following a link. The signals
above are blocked during the migration; between two steps a pending one is treated as a failure, so
the rollback runs before the process ends.

System calls that a test must make fail go through one table:

```odin
Fs_Ops :: struct {
	data:             rawptr, // lifetime: owned by the caller of prepare_paths, outlives the call
	rename_exclusive: proc(data: rawptr, source, destination: string) -> Text_Error,
	symlink:          proc(data: rawptr, target, path: string) -> Text_Error,
	mkdir:            proc(data: rawptr, path: string) -> Text_Error,
	rmdir:            proc(data: rawptr, path: string) -> Text_Error,
	unlink:           proc(data: rawptr, path: string) -> Text_Error,
	list_dir:         proc(data: rawptr, path: string) -> ([]string, Text_Error),
	copy_entry:       proc(data: rawptr, source, destination: string) -> Text_Error,
	remove_tree:      proc(data: rawptr, path: string) -> Text_Error,
	exists:           proc(data: rawptr, path: string) -> (bool, Text_Error),
	pending_signal:   proc(data: rawptr) -> bool,
	before_link:      proc(data: rawptr, path, target: string), // nil outside tests
	after_link:       proc(data: rawptr, path, target: string), // nil outside tests
}
```

`Text_Error.errno` is 0 for errors that are not system errors. EXDEV selects the copy.

**Private runs.** `run_in_private_directory` keeps its two open directories. After the child, it opens
`.raven` again and compares device and inode of the slot, the opened parent and the named child with
the values taken before. Any difference is `verification directory was replaced`. Both lines of today
stay: `Raven verification storage: ...` and `raven: could not verify or remove private output ...`.

**Windows.** `prepare`, `path` and `home` work through `core:os`. `migrate` reports
`exclusive rename unavailable`, `builds run` is refused as today. This is type checked, not run.

### Invariants

- I1. The output directory of a checkout is the same as at BASE for every path spelling.
- I2. At each moment a published file is absent, the old one or the complete new one.
- I3. After a failed or interrupted migration every original file exists at exactly one place, and that
  place is its first location or is named in the message.
- I4. No entry that Raven did not create is replaced or removed.
- I5. No command starts Python, and none reads a script from the project or the Raven source tree.

### Lean and Quint

No new model or proof. Codegen, bindings, audit, shrink and the parsers are text functions whose
specification is the BASE program; a differential test compares them directly, and a Lean statement
would restate the code. The migration is a state machine, but its risk is the behaviour of real file
system calls. I3 is checked by exhaustive fault injection on real directories: every operation of
every initial layout fails once (section 8). A Quint model would cover the same finite steps without
the calls. The bisection in `shrink` keeps its algorithm and its fail-closed final check.

## 8. Acceptance tests

New directory `tests/native_helpers/`:

```text
run.py            driver (Python 3.13, standard library)
cases.py          case table and the generators with fixed seeds
fakes.py          fake quint, lean and runner programs
mutants.py        source mutants and the cases that must reject them
golden/*.json     reviewed results of BASE, one file per helper
```

**Expectations are independent of the port.** `run.py --record` extracts the six files from BASE with
`git show`, runs them with the pinned interpreter in scratch directories, applies N1 and the
placeholders, and writes `golden/`. It refuses to run if BASE is not available. A golden result holds
exit code, stdout, stderr, and per file the mode and text; a text above 16 KiB is kept as its length
and SHA-256. Placeholders are only `<W>` for the scratch directory and `<R>` for the 8 random
characters after `typecheck.`, `run.`, `shrink.`, `.move-` and `.copy-`. An N-rule that applies to a
case is named in the case table, and the driver fails if a case differs without a rule or names a rule
that it does not need.

Two kinds of runs:

- *Golden*: every case against `golden/`. It needs no history and works in the shallow clone of CI.
- *Live*: the BASE programs and `raven` side by side on generated inputs. It runs when the object BASE
  exists. In a shallow clone the driver prints `live comparison: not run (shallow clone)`. If the clone
  is complete and BASE is missing, it fails.

Corpus:

| Area | Cases |
|---|---|
| Codegen, real Quint | `check-codegen` on the six manifests under `examples/`; `rich.qnt`, `collide.qnt`; `tests/codegen_negative`; every spec in `specs/` and `specs/extracted` with a generated manifest whose action is its first variable |
| Codegen, prepared IR through a fake `quint` | all cases of `t_codegen`; key order; repeated keys; CRLF; BOM; invalid UTF-8; unicode names; type depth 1, 100, 400, 401; 5,000 variables; `errors` with floats, 80-digit integers, controls and surrogates; status 1, a killed child, no `quint`, no result file; relative, absolute and non-normal manifest paths; spaces |
| Shrink | all traces under `tests/itf` and `tests/regression`; all cases of `t_shrink`; the borders of section 6; loop of 10^30; invalid UTF-8; an empty and a 50 MB trace; a runner that is missing, not executable, killed, random, or prints 2 MB; an existing, dangling and unwritable NEW_FILE |
| Bindings | all cases of `t_bindings`; the prototypes of the real library build; CRLF; the borders of section 6; 2,000 exports |
| Audit, fake Lean | all cases of `t_audit_static`, a killed compiler, invalid result files |
| Audit, real Lean | modes `axioms`, `defs` and `exports` on every file of `tests/lean_negative`, `tests/adversarial/bridge/fixtures`, `proofs` and `proofs/extracted` that has no local import |
| Paths | 60 layouts of `.raven`, `_apalache-out`, target and policy, each with `path`, `home`, `prepare` and `migrate`; upper-case spelling of the checkout; a link to the checkout; `~`, `~user`, `//x`, `..`; a 100-character and a non-ASCII checkout name |
| TOML | 150 valid and invalid documents from the TOML 1.0 grammar, one per `raise` in `_parser.py` |
| Generated, live | 2,000 JSON documents and 20,000 floats through `errors`; 2,000 TOML documents; 500 IR schemas; 500 traces; 500 C files. Seeds are printed. |

Unit tests in `cli/*_test.odin` cover the language table, `realpath`, `py_repr` against known values
(U+00A0, U+200B, U+E000, U+0378, U+1F600, quotes) and the following failures:

- *Migration faults*: for each initial layout (none, one or both originals; same or other volume;
  empty or filled) run once without a fault, count the calls of `Fs_Ops`, then run again for each
  call with that call failing, with a competitor creating the entry just before it, and with a pending
  signal. After each run check I3 and I4 by comparing the tree with its first state. The 21 injections of
  `tests/build_paths.py` are included by name with their expected messages.
- *Allocation*: `codegen_render`, `bindings_render`, `shrink_scan`, `json_loads` and `toml_build_dir` with an
  allocator that calls a test hook at the first, second and every later allocation. In addition a
  test binary built with `-define:RAVEN_TEST_FAULTS=true` reads `RAVEN_TEST_FAIL_ALLOC=N`; the driver runs
  codegen, bindings and shrink for N = 1, 2, 3, 5, 8 and so on until success. Each failure must exit 1 with
  `raven: out of memory` and leave the old files byte-equal and no temporary. In the normal build
  the variable has no effect, which is a test too.
- *Partial write*: the driver sets `RLIMIT_FSIZE` to 100 bytes with SIGXFSZ ignored and
  `restore_signals=False`. Old files must remain and no temporary may exist.
- *Killed raven*: SIGKILL, SIGTERM and SIGINT while a fake child waits on a barrier file. The output is
  absent or unchanged. There are no timed sleeps.
- *No Python*: all commands of the corpus run with a PATH that holds only the tools they need and
  recording programs named `python`, `python3` and `python3.13`. The record must stay empty. In addition the
  driver fails if `cli/*.odin` contains `"python` or loads a `.py` file.

### Mutation controls

`run.py --mutants` copies `cli/`, `ir/args` and `lean-odin/Audit.lean`, applies one replacement that must
match exactly once, checks and builds with `-o:none`, and runs the named golden cases. A mutant that does
not compile or that no case rejects fails the task. A first build without a change must pass.

| Id | Change in the Odin source | Rejected by |
|---|---|---|
| M1 | set number taken before the element | nested set schema |
| M2 | upper case sorts before lower case | names `Ab`, `aB` |
| M3 | fingerprint without the zero byte | every generated file |
| M4 | memo key without the path | two widths by path |
| M5 | scope of an imported module not restored | imported schema |
| M6 | unknown `int_types` key accepted | typo case |
| M7 | `loop <= n` kept | lasso trace |
| M8 | second probe skipped | random runner |
| M9 | token limit removed | 4097 digits |
| M10 | offsets counted in bytes | `é` before the error |
| M11 | existing NEW_FILE replaced | existing output |
| M12 | `Int32` treated as unsigned | signed export |
| M13 | C result type not compared | tampered prototype |
| M14 | prototype pattern stops at a line end | two-line prototype |
| M15 | audit accepts zero theorems | `NoProof.lean` |
| M16 | audit result `problems` ignored | `CustomAxiom.lean` |
| M17 | `realpath` replaced by the platform call | upper-case spelling (macOS), link loop (Linux) |
| M18 | destination opened with truncation | partial write |

Together with the 21 injected faults this is 39 controls, against 21 at BASE.

## 9. Files to change in this repository

Added: the files of sections 5 and 8, `cli/compat_test.odin`, `cli/helpers_test.odin`,
`cli/build_paths_test.odin`, this document.

Deleted by instruction 14, after every caller is moved: exactly these six tracked files, and no other.

`quint-odin/codegen.py`, `quint-odin/shrink.py`, `lean-odin/bindings.py`, `lean-odin/audit_axioms.py`,
`cli/build_paths.py`, `cli/run_dir.py`

The first design review asked to keep them until step 4, because the independent gate rejects deleted files
and the projects still call `cli/build_paths.py`. Neither reason holds, so the deletion stays in this slice:

- The gate skips the exact paths in the `allowDeleted` list of the slice specification, which only the operator
  sets. For this slice the list holds these six paths. Any seventh deleted file is still rejected.
- The slice requires the deletion once every caller, test and document *of this repository* uses the new code. For the
  callers in the projects it requires a list for step 4, which is section 10.
- The projects pin a commit. At their present pin the files still exist; a project moves its pin and its callers in
  one commit (section 10).

| File | Change |
|---|---|
| `cli/main.odin` | install the allocator; `--project`; drop the callback at line 348; two help lines |
| `cli/run_dir.odin`, `run_dir_posix.odin` | direct calls; no interpreter |
| `cli/quint.odin` | direct calls; drop `quint_helper` |
| `cli/lean.odin` | direct calls; `audit-file`, `bindings-file`; publish bindings and the checked-in copy through `publish_files` |
| `cli/ir.odin` | drop the unused import |
| `mise.toml` | section 9.1 |
| `.agents/skills/odin-package-design/scripts/deps.py` | section 9.2 |
| `README.md:61-68`, `:81`, `:194`, `:435` | no Python; new commands and file names |
| `quint-odin/driver.odin:293` | the comment names `raven quint shrink` |
| `tests/build_paths.py` | black-box tests of `bin/raven` with `--project`; the injected ones move to Odin and are listed by name in its docstring |
| `tests/port_regression.py` | the four helper sections call `bin/raven` with fake tools; same expected literals; `PORTS` loses four entries |
| `tests/negative.py:33`, `stage3_quint_connect.py:114,154,161`, `stage5_contract.py:174,234`, `stage7_extract_quint.py:467`, `stage9_examples.py:464` | `raven-quint shrink ... --runner BIN`; stages 7 and 9 start the script with `sys.executable -I` today |
| `tests/stage4_lean_abi.py` | `raven lean bindings-file` |
| `tests/runner_isolation.py`, `runner_isolation_matrix.py` | no copied script; the matrix uses a valid trace and a runner that records its environment |
| `tests/placement_cli.py` | only the setup that links `quint-odin`; the assertions stay |
| `tests/builds_run_edges.py` | the fake interpreter must *not* be called by `prepare` |
| `tests/cli/main.odin` | section 9.3; `copy_tree` also takes `lean-odin` |
| `tests/adversarial/itf/run.py` | the two calls; no copy of `quint-odin` is needed to generate |
| `tests/adversarial/cli/*` | section 9.3; the bootstrap copy also takes `lean-odin` |

### 9.1 mise.toml

The `sources` below are those before the join; the joined list is pattern P9 in section 10, without the prefix.

The bootstrap changes direction: the binary is built first and prepares the output. `bin/` and
`cli/raven-boot` are outside `.raven`, so nothing is written there too early. Task names and what a caller may
rely on stay the same: `build:cli` still means that the binary exists and the output is prepared, also
when the binary was already fresh.

```toml
[tasks."build:raven"]
description = "Build bin/raven and its alias links from cli/ (clean-checkout bootstrap)"
sources = ["cli/*.odin", "ir/args/*.odin", "cli/raven-builds.md", "lean-odin/Audit.lean"]
outputs = ["bin/raven", "bin/raven-ir", "bin/raven-lean", "bin/raven-quint"]
run = [
  "odin build cli -out:cli/raven-boot",
  "cli/raven-boot install bin",
]

[tasks."builds:prepare"]
depends = ["build:raven"]
description = "Link Raven and Apalache scratch directories to per-checkout storage"
run = "bin/raven builds prepare"

[tasks."builds:migrate"]
depends = ["build:raven"]
description = "Move existing local scratch directories to per-checkout storage while idle"
run = "bin/raven builds migrate"

[tasks."build:cli"]
depends = ["builds:prepare"]
description = "Build bin/raven and prepare the output directory"

[tasks."test:native-helpers"]
depends = ["build:cli"]
description = "Compare the Odin helpers with the recorded Python results, inject faults and reject source mutants"
run = [
  "odin check cli -vet",
  "odin check cli -target:linux_amd64",
  "odin check cli -target:windows_amd64",
  "odin test cli -o:none -out:.raven/native-helpers-unit -define:ODIN_TEST_TRACK_MEMORY=false",
  "python -I -B tests/native_helpers/run.py",
  "python -I -B tests/native_helpers/run.py --mutants",
]
```

`[tasks.test]` becomes
`depends = ["verify:packages", "test:ir-allocation", "test:native-helpers", "build:cli"]`; its `run` list
does not change. `ODIN_TEST_TRACK_MEMORY=false` is the present setting of this package: tests share the
arena convention of the command. The allocation tests bring their own allocator.

### 9.2 deps.py

It looks for `build_paths.py` to find the output directory. Replace that part: the Raven command is the first
executable of `bin/raven`, `.raven/raven` and `raven` on PATH. `--print-path`, no option and `--print-home`
become `builds path`, `builds prepare` and `home`, each with `--project ROOT`. The check for an initialised
submodule tests `cli/main.odin`. If the checkout has or declares Raven but no command is found, it stops with
`Raven command not found; build or install raven before continuing` instead of using a local directory.
All other checks and messages stay.

### 9.3 Recorded tool calls

The expectations of `tests/adversarial/cli/expected.json` and `tests/cli/main.odin` change by these rules only.
`expected.json` is edited by a throwaway script that applies them, and the diff is reviewed by hand:

- An `audit_axioms.py MODE FILE` entry becomes two `lean` entries: the compilation into
  `.raven/audit/run.X` and `--run .../Audit.lean MODE ...`. The random part is normalised.
- A `bindings.py`, `codegen.py` or `shrink.py` entry disappears. For codegen the fake `quint` now records the
  typecheck, for shrink the runner records its probes. The cases get a small valid manifest and trace.
- `fake_tool.py` answers `lean --run` by writing a result file, has a default prototype and export, and gets
  `audit_exit`, `exports` and `problems` settings. The setting `bindings` goes away: cases L35 and L36 change the
  prototype and the export instead, and the default checked-in file is the real output.
- L14, L17, L44 and L45 used exit codes 4, 3, 5 and 6 of a fake Python. The native audit and generator always
  fail with 1, as the real scripts did.
- Q16 likewise changes from 4 to 1: the fake `quint typecheck` status was passed through by the fake Python, while
  `codegen.py` itself exits 1.
- In every case the list has no `python` entry. Exit codes of all other cases are unchanged.
- A native shrink runs `.raven/replay` itself, and a later `replay` builds it again. A fake compiler that is a native
  program must therefore remove the old output before it writes the new one, as the real linker does (`odin build`
  gives the file a new inode). macOS can kill (SIGKILL, status 137) a program whose file was rewritten in place
  after it ran. Fakes that copy a script are not affected.

## 10. Uses in the projects, for step 4

Found with `git grep` in the tracked files of the eight projects. Their pins are not changed here. A project
breaks only when it moves its pin past this slice, so its edits belong in the same commit as the new pin.

| Pattern | Today | Replacement |
|---|---|---|
| P1 | `python vendor/raven/cli/build_paths.py --project D` | `raven builds prepare --project D` |
| P2 | `... --project D --migrate` | `raven builds migrate --project D` |
| P3 | `... --project D --print-path`, `configured_dir(D)` | `raven builds path --project D` |
| P4 | `... --project D --print-home`, `active_home(D)` | `raven home --project D` |
| P5 | `python .../audit_axioms.py axioms\|defs F` | `raven lean audit-file axioms\|defs F` |
| P6 | `python .../codegen.py generate\|check M` | `raven quint codegen\|check-codegen M` |
| P7 | `python .../shrink.py T N --runner B` | `raven quint shrink T N --runner B` |
| P8 | `RAVEN_RUNNER_BIN=B python .../shrink.py T N` | `raven quint shrink T N --runner B` |
| P9 | `cli/run_dir.py`, `cli/build_paths.py` as `sources` or `--input` of a build | replace the whole list by the build inputs below |
| P10 | `LINKS` of `scripts/raven-setup.py` and ignore lines for `lean-odin/{Audit.lean,audit_axioms.py,bindings.py}` | remove these three names in the commit that moves the pin. Better: delete the script and all its links, then run `raven init` |
| P11 | `tests/build_paths.py`, a copy of the test of this repository | delete; the behaviour is tested here |
| P12 | `.agents/skills/odin-package-design/scripts/deps.py` lines 43, 67, 70 | copy the new file |

P9, the inputs of the binary, all below `vendor/raven/`: `cli/*.odin`, `cli/raven-builds.md`, `ir/args/*.odin`,
`support/*.odin`, `ir/*.odin`, `ir/cmd/*.odin`, `ir/kernel/*.odin`, `quint-odin/*.odin`, `lean-odin/Audit.lean`,
`lean-odin/runtime.c`, `tests/parity_native/spec/*.odin`. With a shorter list the project keeps a stale binary.
ign-template lists `cli/*` and `ir/args/*.odin` (`odin-v1/mise.toml:114`) and needs the same extension.

P10 matters at once: `raven-setup.py` stops with `missing Raven submodule source` in a fresh clone when a name in
`LINKS` does not exist in the pinned Raven. In an existing checkout its links to the two deleted files dangle;
`raven init` reports them as unused (section 14.3).

The bootstrap order changes in all of them: `builds:prepare` runs before the binary exists today. Use an
installed `raven`, or build to the ignored `bin/` first and prepare afterwards. A project that builds to
`.raven/raven` (viko, gekko, and the `build:port-raven` task of soko, music-things, ai-usage-gauge, emaki and bukko)
must build the first binary outside `.raven`.

Every project has P12, except that it is under `odin-v1/` in ign-template. The other uses:

**soko** — `mise.toml:101` P1, `:106` P2, `:111` P9, `:217` P1 for `vendor/odin-http-client`; `mise.toml:54` and
`tests/build_paths.py` P11; `scripts/raven-setup.py:10`, `.gitignore:28-29` P10; `tests/negative.py:33` P8;
`tests/stage3_quint_connect.py:113,153,160` P7.

**viko** — `mise.toml:34` P1; `AGENTS.md:31` P4, `:33` P1. `lean-odin` and `quint-odin` are tracked links (step 1).

**music-things** — `mise.toml:101` P1, `:106` P2, `:111` P9; `odin/pitch/check.py:382` P1; `mise.toml:54` and
`tests/build_paths.py` P11; `scripts/raven-setup.py:10`, `.gitignore:30-31` P10; `tests/negative.py:33` P8;
`tests/stage3_quint_connect.py:114,154,161` P7.

**ai-usage-gauge** — `mise.toml:353` P1, `:358` P2, `:363` P9; `odin/resident_app/check.py:943` P1, `:762` and
`:957` P5; `odin/tray_host/check_test.py:6,23` (path constant, P1 to P4 by use);
`tests/test_resident_mirror.py:15,120` P1; `tests/test_gauge_output.py:32,46` and `tests/test_gauge_publication.py:73` call `configured_dir` of `scripts/gauge_bundle.py`, P3;
`scripts/gauge_bundle.py:17,45,53` imports `configured_dir`, `policy_dir` and
`placement_conflict`: use P3 for the path, and run P1 first, which refuses an explicit policy conflict with the same
message; `mise.toml:306` and `tests/build_paths.py` P11; `scripts/raven-setup.py:10`, `.gitignore:31-32` P10;
`tests/negative.py:33` P8; `tests/stage3_quint_connect.py:113,153,160` P7.

**emaki** — `mise.toml:379` P1, `:384` P2, `:389`, `:391` and `:410` P9; `scripts/raven_home.sh:14` P1, `:15` P4;
`scripts/run_riela_codex.py:71` P1 to P4 by argument;
`scripts/test_riela_codex.py:554,568,607,744,857,1224,1258` P3 and stub files;
`scripts/riela_codex_followup.py:273,427` embeds the *text* of `build_paths.py` and calls `configured_dir`: run P3 instead;
`odin/media_playback/check.py:57` and `odin/media_playback/check_placement_test.py:66,105,111,247,296,311,335` P1, P3, P4 and
stubs that must become a fake `raven`; `tests/ffmpeg_source/check_placement_test.py:31,188,310,320` the same;
`odin/video_source/check_env_test.py:20,40` P3; `odin/video_source/check.py:43` P4, `:91` P1;
`active_home` imports, P4: `odin/video_pass/check.py:12`, `odin/video_pass/ownership_mutations.py:10`,
`odin/video_pass/test_check.py:17`, `odin/video_source/region/benchmark/run.py:18`,
`odin/video_source/region/check.py:21`, `odin/video_source/region/closures.py:11`,
`odin/video_source/region/commands/audit.py:359`, `odin/video_source/region/mutations/run.py:174`,
`odin/video_source/region/tests/run.py:12`; `odin/widgets/tests/vectors/audit.py:11` and
`tests/drawing-layout/check.py:403` P5; `tests/ffmpeg_source/check.py:452` P6; `tests/document_pdf/replay/check.py:29` and
`tests/pdf_embed/replay/check.py:16,33` P7; `tests/build_once/test_build_once.py:90` P9; `mise.toml:332` and
`tests/build_paths.py` P11; `scripts/raven-setup.py:10`, `.gitignore:31-32` P10; `tests/negative.py:33` P8;
`tests/stage3_quint_connect.py:110,150,157` P7. Comments in `odin/markup/replay/main.odin:18` and
`odin/typeset/replay/main.odin:16` name `shrink.py`.

**bukko** — `mise.toml:234` P1, `:239` P2, `:436` P1 for `vendor/hako`, `:530` P1 for the HTTP client;
`odin/image_reader/test_check_model.py:34` and `scripts/raven_workflow.py:31` P3; `tests/native_parity/run.py:101` P1;
`tests/native_parity/navigation/bootstrap_test.py:15,49` (copied file and recorded command, P1);
`tests/workspace_oracle/generate.py:21` and `tests/workspace_oracle/test_placement.py:31` P1;
`tests/reader_find/check.py:19` and `tests/reader_find/test_check.py:19,115` load the module, P3; `tests/settings/check.py:15` P4;
`.riela/workflows/epub-handoff/test_verify.py:68,82` and `.riela/workflows/epub-links/test_verify.py:27,41` P1;
`tests/image-projection/check.py:283` P5, `:580` is a comment on P7; `mise.toml:187` and `tests/build_paths.py` P11;
`scripts/raven-setup.py:10`, `.gitignore:31-32` P10; `tests/negative.py:33` P8;
`tests/stage3_quint_connect.py:111,151,158` P7.

**bukko** also: `odin/canvas/tests.md:185` tells the reader to shrink with `vendor/raven/quint-odin/shrink.py` (P7).

The emaki scripts `tests/{gesture,highlight,strip,strip_layout,router}_oracle/check.sh` and `tests/metal_bench/compare.sh`
reach the storage only through `scripts/raven_home.sh` and need no edit of their own.

**gekko** — `mise.toml:430` P1, `:433` P2, `:35` P9; `pixel_buffer/raven_paths.py:9` P4 (keep its own `active_home`, which other files and tests import or patch, and change only
its body); `pixel_buffer/pass/check.py:189` and
`pixel_buffer/pass/lifetime/verify.py:192` P5; `.riela/workflows/caret-boundaries/verify.py:24` and `test_verify.py:291` (list of
tool files, P10); `tests/build_once/test_build_once.py:103` P9. `lean-odin` is a tracked link (step 1).

**ign-template** — `odin-v1/mise.toml:104` P1, `:109` P2; `odin-v1/AGENTS.md:29` P3, `:32` and `:38` P4, `:37` P1;
`odin-v1/mise.toml:56` and `odin-v1/tests/build_paths.py` P11; `odin-v1/scripts/raven-setup.py:10`, `odin-v1/.gitignore:27-28` P10;
`odin-v1/tests/negative.py:33` P8; `odin-v1/tests/stage3_quint_connect.py:113,153,160` P7;
`tests/test_odin_generated.py:14,433,434,459,523,533,547` stubs of the resolver for `deps.py`: replace by a fake `raven`.

The file lists `.ign/ign-files.json` of soko, viko, music-things and ai-usage-gauge name `tests/build_paths.py`. The nested
repositories `odin-http-client` (`mise.toml:89,92`, `scripts/prepare_tls.py:14`, `tests/tls/cache.py:19-60,217`) and `hako` pin Raven
themselves and need their own migration. Design notes and review logs that mention the scripts are history and stay.

## 11. Implementation instructions

Work in this order. After each instruction run the prebuild type check. The Python files stay in place until
instruction 14, so each port is compared while both exist.

1. Read the memory and thread safety guide. Remove the unused import from `cli/ir.odin`; `odin check cli -vet`
   must pass.
2. Write `tests/native_helpers/{run,cases,fakes}.py` with `--record`. The table maps each case to the Python argument list and
   the `raven` argument list. Record `golden/` from BASE and read the diff once. Do this before any port, so that the
   expectations cannot follow the Odin code.
3. Add `cli/alloc.odin`, `cli/compat_text.odin` and the printable table. `run.py --tables` prints the table from the pinned
   interpreter; the driver checks that the file is up to date. Unit tests first.
4. Add `cli/compat_json.odin`. If the 20,000 floats show that `parse_f64` or the shortest output of `core:strconv` differs,
   use `core:strconv/decimal`; do not accept a difference.
5. Add `cli/publish*.odin` with the short-write, existing-file, dangling-link, mode and signal tests.
6. Add `cli/bindings.odin` and `raven lean bindings-file`. In `raven lean bindings` and `build`, render first and publish then.
   Publish the checked-in copy the same way instead of `os.copy_file`.
7. Add `cli/audit.odin` and `raven lean audit-file`. Replace the calls in `cli/lean.odin`. Remove `AUDIT`. Always remove the audit
   directory before returning, as local clean-up, not in a `defer` that changes a result.
8. Add `cli/codegen.odin` and `cli/codegen_types.odin`. Keep the order of the Python procedures so that a reviewer can read
   both side by side. Unset `RAVEN_PREPARE_CALLBACK` before a child starts, here and in `shrink`: children do not see it today.
9. Add `cli/shrink.odin`. Keep the usage checks in `cmd_quint` as they are. Remove `quint_helper`.
10. Add `cli/compat_path.odin` and `cli/compat_toml.odin`.
11. Add `cli/build_paths.odin` and `cli/build_migrate.odin` with `Fs_Ops`; keep the name `build_paths`, so that its callers in
    `main.odin`, `ir.odin`, `quint.odin` and `lean.odin` do not change. Add `--project`. Port the 21 injections and the exhaustive
    fault test. For a relative `--project`, resolve paths; never change the working directory.
12. Move the run check into `cli/run_dir_posix.odin`. Remove the interpreter lookup and the callback branch.
13. Install the allocator in `main`. Then change `mise.toml`, `deps.py`, the tests and the documents of section 9. After the
    `mise.toml` change delete `bin/`, `.raven` link and `_apalache-out` link in a *copy* of the checkout and run `build:cli` there.
14. First run `git grep` for the six names. Outside the six files it may find only: this document, `impl-plans/`, the usage
    texts of section 3 and the tests that assert them, `tests/native_helpers/` (golden files, case table and the paths that `--record`
    reads from BASE), and `tests/build_paths.py` with its line in `mise.toml`, which is a test and stays. Search
    also for `import build_paths` and `sys.executable`. When nothing else is left, delete exactly the six files listed in section 9.
    Remove `__pycache__` directories you made.
15. Add `tests/native_helpers/mutants.py` and the new task. Run the task, then `verify:packages`, `test:cli`, `test:helpers`,
    `test:lean`, `test:quint`, `test:contract`, `test:extract-lean`, `test:advanced-quint`, `test:advanced-lean`,
    `python tests/build_paths.py`, `python tests/negative.py`, `test:extract`, `test:adversarial` and `test:examples`. The last five are
    outside the gate but call the changed code.
16. Run the safety checker with `--base BASE`. Record in the notes: the number of cases and mutants, which N-rules were
    used by how many cases, each command with its exit code, and anything not run.

Do not: start a helper through a shell, add a dependency, change a generated file, change text outside the N-rules,
edit `vendor/` or another repository, or add `raven init` or `raven verify` behaviour.

The slice for step 1 edits `cli/main.odin`, `mise.toml` and `README.md` at the same time. Keep the changes there to the
lines named above.

## 12. Left open

- The Python test drivers of this repository, `deps.py` and `scripts/` remain. The goal is that using `raven` needs no Python, not that
  its own test suite avoids it.
- Linux and Windows are type checked, not run, on the development host. `renameat2` and the copy of extended attributes need a
  Linux run.
- Power loss is out of scope: files are not synchronised to disk, as before.
- `raven verify`, `raven lean bindings --all` and the edits in the projects are steps 3 and 4.

## Status of this step (2026-12-28)

Measured on the joined tree (base `15dfed5`), macOS, `-o:none`:

| Check | Result |
|---|---|
| `test:native-helpers` | 46 unit tests; 856 golden cases, 4540 live comparisons, 0 failures; 18 of 18 source mutants rejected |
| `verify:init` | 9 `support` tests; TLC; model replay with coverage; 28 of 28 cases and controls, M1 to M7 |
| `test:cli` | 46 unit tests, 489 integration checks and the Python drivers pass |
| `tests/adversarial/cli/run.py` | 222 pass, 0 defect, 0 broken |
| `verify:packages`, `test:helpers` (397), `test:lean`, `test:contract`, `tests/build_paths.py` (21) | pass |
| Safety checker against `15dfed5` | 0 findings |

The second verification run passed `test:quint`, `test:extract-lean`, `test:advanced-quint` and `test:advanced-lean`; its one
failure, in `test:cli`, was the fake compiler rewriting a program that had run (section 9.3), since fixed. Not run: `-o:speed`,
Linux, Windows.

The join found three things that neither step had:

- `publish_tree` left `.raven/support/.new.*` when an allocation failed, because `os.make_directory_temp` keeps the directory
  when its last clone fails. It now allocates the name before it makes the directory (U9).
- The golden results were recorded before `specs/init_publish.qnt` existed; its case was recorded from the old Python. The two
  `bindings` cases under rule N4, whose old message depends on set order, keep their reviewed results.
- `raven ir build-worker` in a project whose `ir` is a link to the Raven submodule parses `ir/ir_test.odin`, which imports
  `../examples/gate_controller`; without that directory in the project the build fails. This predates step 2 and is not changed.

Implemented as above, with these differences from the text:

- The allocation failures of `codegen_render`, `bindings_render`, `shrink_scan`, `json_loads` and `toml_build_dir` are not
  unit tests with a returning hook, because a helper cannot continue safely after a failed allocation. `cli/helpers_test.odin`
  tests the allocator itself; the driver injects failures into codegen, bindings and shrink through a
  `RAVEN_TEST_FAULTS` binary. `toml_build_dir` has no injected allocation failure of its own.
- A replaced run directory is tested by `tests/builds_run.py`, not by a unit test (`finish_run` works on the current
  directory).

Still open: everything in section 12, and the project edits of section 10.

## 13. Gekko gaps and duplication

This slice has no window, GPU or native text code, so there are no Gekko gaps. Duplicated between Emaki and Bukko, and
removed by step 4: `tests/build_paths.py`, `scripts/raven-setup.py`, `deps.py`, `tests/negative.py`,
`tests/stage3_quint_connect.py`, and several private readers of the output directory.

## 14. Joined state of steps 1 and 2

### 14.1 What the binary embeds and looks up

The binary contains no Python file, publishes none, looks up none and starts none.

| File | Used by | Found |
|---|---|---|
| `ir/**` (without tests) | the IR worker build | project `ir/cmd`, else tool tree |
| `lean-odin/runtime.c` | `raven lean build` and `run` | project, else tool tree |
| `tests/parity_native/spec/spec.odin` | `--fragment=advanced` | `RAVEN_SPEC_ROOT`, project, else tool tree |
| `quint-odin/*.odin` | imports of the project | written by `raven init` |
| `lean-odin/Audit.lean` | every Lean audit | always the copy inside `cli`; never the project, not in the tool tree |

`quint_helper` and its lookup in `vendor/raven/quint-odin` are gone. The tool tree has a new digest, so the new
binary never uses a tree published by step 1.

### 14.2 Where commands may run

The rule of step 1 stays for commands that **need a support file**: without the file and without a prepared
root they exit 1, name the project root and create nothing. These are all `raven ir` commands that build or run the
worker, and `raven lean build` and `run`. `quint codegen`, `check-codegen`, `shrink`, and `lean prove`, `audit`, `olean`
and `bindings` need no support file any more and work in any directory that holds their inputs, as section 2 says and
the golden cases record. A missing manifest, or a missing trace with an explicit runner, is reported before anything
is created.

IR extraction to a file and vector generation check the output policy and managed destinations,
including the native driver and expectations, even when the worker is current. For a linked output
file on macOS or Linux, Raven checks both the named path and the destinations along its link chain
before starting the worker. Read-only IR requests
can reuse a current worker under an existing output slot. The worker fingerprint covers build flags,
the compiler version and Odin source contents, including linked regular files on macOS and Linux.
The standalone `ir/adv_tests` package does not affect worker freshness.

### 14.3 Projects prepared earlier

`raven init` and `raven init --check` print one line on stdout, after the `kept` lines, for each leftover that Raven does
not read. It is not a change and not a problem, does not alter the exit code, and nothing is removed:

```text
unused lean-odin/audit_axioms.py: raven does not read it; it may be removed
unused .raven/support/0123456789abcdef: tool files of another raven version; it may be removed
```

| Leftover | Condition |
|---|---|
| `lean-odin/Audit.lean`, `audit_axioms.py`, `bindings.py` | `lean-odin` is not itself a link; the entry is a link, **also a dangling one**, or a regular file |
| `quint-odin/codegen.py`, `shrink.py` | the same, for a `quint-odin` directory that `raven init` manages |
| `.raven/support/<16 hex digits>` | a real directory, other than the tree of this binary |

Before the join the two links to deleted files were refused as dangling, so `raven init` failed in every project
set up by `raven-setup.py` as soon as its pin moved. The reason to refuse real copies of these three files is gone too:
they cannot replace anything Raven uses. Refused as before: a dangling `quint-odin`, `ir`, `lean-odin` or
`lean-odin/runtime.c`; a real copy of `ir` or `lean-odin/runtime.c`, which would shadow the embedded one; a copy of `cli`,
recognised by `cli/build_paths.py` or `cli/raven-builds.md`; an unmanaged `quint-odin` directory.

### 14.4 Two publication codes

They stay separate; joining them is not a small change, because the contracts differ:

| | `support/publish.odin` | `cli/publish*.odin` |
|---|---|---|
| Writes | directories that Raven owns, by plan and manifest | one or two files that the user names |
| A link at the destination | refused | followed; the link stays |
| Mode | 0644 | kept, or 0666 less the umask |
| Interruption | a crash is a modelled step; the next `init` completes it | signals wait; no temporary remains |
| Out of memory | returned as an error | cannot occur after the first temporary |
| Tested by | the Quint model and native replay, no process | golden cases and injected faults |

`support` must not import `cli`, and `cli` text errors reproduce Python's, which `support` does not want. A new writer of a
user's file uses `cli/publish.odin`; a new directory owned by Raven uses `support`.

Path helpers are shared inside `cli`: `init.odin` uses `stat_entry` and `path_lexists` of `compat_fs.odin`, and
`managed_run_root` uses `is_run_name`. `make_scratch` stays beside `os.make_directory_temp`, because its names are part of
the byte-equal output.

### 14.5 Allocation

`main` installs an allocator that ends the process. `support.publish_tree` instead expects an error, so that it can remove
its temporary directory. Measured on the joined code: a failed allocation during the first publication left
`.raven/support/.new.*`. `tool_tree` therefore passes a plain arena of its own, copies the resulting path into the
command arena, and reports `raven: out of memory`. The steps of `raven init` need no such care: each allocation failure
is a crash between two steps, and the next `init` completed in all 93 measured cases.
