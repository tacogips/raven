package main

// raven-ir command line:
//   raven-ir check [--checked] PATH...   typecheck and lower; print diagnostics as file:line:col
//   raven-ir dump [--checked] PATH       canonical JSON of the IR
//   raven-ir obligations [--checked] PATH   explicit overflow / partial-operation obligations
//   raven-ir extract-quint [--checked] [--module NAME] PATH [-o FILE]   executable Quint
//   raven-ir check-quint [--checked] [--module NAME] PATH FILE          FILE is a fresh extraction
//   raven-ir quint-vectors [--checked] [--module NAME] [--seed N] [--count N] PATH -o FILE
//                                         differential vectors: IR evaluator results as Quint tests
//   raven-ir extract-lean [--checked] [--module NAME] PATH [-o FILE]   standalone Lean 4 definitions
//   raven-ir check-lean [--checked] [--module NAME] PATH FILE          FILE is a fresh Lean extraction
//   raven-ir lean-vectors [--checked] [--module NAME] [--import MOD] [--seed N] [--count N] PATH -o FILE
//                                         differential vectors: IR evaluator results as Lean #guards
// PATH is one .odin file or a directory holding one package.

import ir ".."
import irargs "../args"
import "core:fmt"
import "core:os"
import "core:strings"

// --check-invariants: the Quint extraction (and its vectors) faults with Invariant_Violation on a false spec.invariant
check_invariants := false
// --quint-bound PROC=K (repeatable)
quint_bounds: [dynamic]ir.Quint_Bound
// --native PREFIX --native-import IMPORT (quint-vectors / lean-vectors, advanced modules): also write PREFIX.odin
// (a native driver calling the package's procedures with the same vectors) and PREFIX.expected (the evaluator's outcomes)
native_prefix := ""
native_import := ""

USAGE :: `raven-ir check [--checked] PATH...
raven-ir dump [--checked] PATH
raven-ir obligations [--checked] PATH
raven-ir extract-quint [--checked] [--module NAME] PATH [-o FILE]
raven-ir check-quint [--checked] [--module NAME] PATH FILE
raven-ir quint-vectors [--checked] [--module NAME] [--seed N] [--count N] PATH -o FILE
raven-ir extract-lean [--checked] [--module NAME] PATH [-o FILE]
raven-ir check-lean [--checked] [--module NAME] PATH FILE
raven-ir lean-vectors [--checked] [--module NAME] [--import MOD] [--seed N] [--count N] PATH -o FILE
raven-ir bounds [--checked] [--fragment=advanced] PATH   loops / recursive procedures without an explicit finite bound
  PATH is an .odin file or a directory with one package.
  --fragment=core|advanced  advanced adds arrays, slices, annotated loops, recursion, generics and borrows to the IR
                 (default core). Both backends translate all of it. Quint needs an explicit bound for loops and
                 recursion; Lean proves termination from the measures (no bound needed), and refuses with a
                 diagnostic what it does not translate (loops inside recursive procedures, calls inside spec expressions).
  --allow-odin NAME=DIR  authorize a pure source collection (repeatable)
  --contract-root NAME=DIR  authorize exact contracted imports (repeatable)
  --contracts FILE  declare advanced library contracts
  --workspace-root DIR   set the boundary for advanced directory imports
  --quint-bound PROC=K  Quint: bound the unbounded loops (and recursion) of PROC by K; it applies to the IR, so vectors agree
  --check-invariants  Quint / Lean: a false spec.invariant is a fault (Invariant_Violation); by default invariants are only documentation
  --native PREFIX --native-import PATH  emit PREFIX.odin and PREFIX.expected for advanced vectors
  --module   the Quint module / Lean namespace (default: package name / CamelCase package name)
  --import   Lean module that holds the extraction (default: proofs.extracted.<namespace>)
  --checked  make @(raven_checked) the default overflow mode (default is wrapping)
exit status: 0 success, 1 rejected source or stale/edited extraction, 2 usage`

main :: proc() {
    args := os.args[1:]
    if len(args) == 0 || args[0] == "help" || args[0] == "--help" {
        write_stdout(fmt.tprintln(USAGE))
        os.exit(0 if len(args) > 0 else 2)
    }
    cmd := args[0]
    parsed, diagnostic := irargs.parse(cmd, args[1:])
    if diagnostic != "" {
        if strings.has_prefix(diagnostic, "unknown fragment ") {
            diagnostic = fmt.aprintf("unknown option %s", diagnostic[len("unknown fragment "):])
        }
        fmt.eprintln(USAGE if diagnostic == "missing IR operands" || diagnostic == "unknown IR command" else diagnostic)
        os.exit(2)
    }
    opts := ir.Options{workspace_root = parsed.workspace_root, allow_odin = parsed.allow_odin[:],
        contract_roots = parsed.contract_roots[:], contracts = parsed.contracts}
    if parsed.checked {opts.default_mode = .Checked}
    if parsed.advanced {opts.fragment = .Advanced}
    paths := parsed.paths
    if len(parsed.allow_odin) != 0 || len(parsed.contract_roots) != 0 {
        operands := paths[:len(paths) - 1] if cmd == "check-quint" || cmd == "check-lean" else paths[:]
        for operand in operands {
            if !os.is_directory(operand) {
                fmt.eprintln("library policy requires an advanced directory operand")
                os.exit(2)
            }
        }
    }
    out_file, module_name, import_name := parsed.output, parsed.module, parsed.import_name
    seed, count := parsed.seed, parsed.count
    check_invariants = parsed.invariants
    native_prefix, native_import = parsed.native_prefix, parsed.native_import
    for bound in parsed.bounds {append(&quint_bounds, ir.Quint_Bound{bound.name, bound.limit})}
    switch cmd {
    case "check":
        status := 0
        for p in paths {
            if !check_one(p, opts) {
                status = 1
            }
        }
        os.exit(status)
    case "dump":
        m := must_load(paths[0], opts)
        write_stdout(ir.module_to_json(m))
    case "obligations":
        m := must_load(paths[0], opts)
        for row in m.contract_assumptions {
            subject := row.path if row.procedure == "" else fmt.tprintf("%s.%s", row.path, row.procedure)
            choice := "" if row.choice < 0 else fmt.tprintf(" choice=%d", row.choice)
            write_stdout(fmt.tprintfln("%s: assumes %s sha256=%s%s", ir.fmt_span(row.span), subject, m.contract_manifest_hash, choice))
            if row.requires do write_stdout(fmt.tprintfln("%s: Requires %s", ir.fmt_span(row.span), subject))
        }
        obligations, err := ir.collect_obligations(m)
        if err != nil {
            fmt.eprintln("cannot allocate obligation list")
            os.exit(1)
        }
        defer delete(obligations)
        for ob in obligations {
            write_stdout(fmt.tprintfln("%s: %v %s (%s)", ir.fmt_span(ob.span), ob.kind, ob.proc_name, ir.type_string(ob.type)))
        }
    case "bounds":
        // Every dynamic loop and recursive procedure without an explicit finite bound.
        // A backend that cannot prove termination itself (Quint) must refuse these.
        m := must_load(paths[0], opts)
        gaps := ir.find_bound_gaps(m)
        for g in gaps {
            what := "loop" if g.is_loop else "recursive procedure"
            write_stdout(fmt.tprintfln("%s: unbounded %s in %s (needs spec.bound for a bounded backend)", ir.fmt_span(g.span), what, g.proc_name))
        }
        write_stdout(fmt.tprintfln("%d unbounded", len(gaps)))
    case "extract-quint":
        text, ok := extract(paths[0], opts, module_name)
        if !ok {
            os.exit(1)
        }
        write_output(text, out_file)
    case "check-quint":
        fresh, ok := extract(paths[0], opts, module_name)
        if !ok {
            os.exit(1)
        }
        check_extraction(QUINT_CHECK, paths[0], paths[1], fresh)
    case "quint-vectors":
        // vectors call the extraction, so a module the extractor refuses gets no vectors
        if _, extractable := extract(paths[0], opts, module_name); !extractable {
            os.exit(1)
        }
        m := must_load(paths[0], opts)
        if unknown, bounds_ok := ir.apply_quint_bounds(m, quint_bounds[:]); !bounds_ok {
            fmt.eprintfln("--quint-bound: '%s' is not a procedure of %s", unknown, paths[0])
            os.exit(2)
        }
        native := native_begin(m)
        text, ok := ir.quint_vectors(m, module_name if module_name != "" else m.package_name, seed, count, check_invariants = check_invariants, vec_native = native)
        if !ok {
            fmt.eprintln("cannot generate vectors for this module")
            os.exit(1)
        }
        write_vectors(native, text, out_file)
    case "extract-lean":
        text, ok := extract_lean_text(paths[0], opts, module_name)
        if !ok {
            os.exit(1)
        }
        write_output(text, out_file)
    case "check-lean":
        fresh, ok := extract_lean_text(paths[0], opts, module_name)
        if !ok {
            os.exit(1)
        }
        check_extraction(LEAN_CHECK, paths[0], paths[1], fresh)
    case "lean-vectors":
        // vectors call the extraction, so a module the extractor refuses gets no vectors
        if _, extractable := extract_lean_text(paths[0], opts, module_name); !extractable {
            os.exit(1)
        }
        m := must_load(paths[0], opts)
        namespace := module_name if module_name != "" else ir.lean_module_name(m.package_name)
        native := native_begin(m)
        text, ok := ir.lean_vectors(m, namespace, import_name if import_name != "" else fmt.aprintf("proofs.extracted.%s", namespace), seed, count, check_invariants = check_invariants, vec_native = native)
        if !ok {
            fmt.eprintln("cannot generate Lean vectors for this module")
            os.exit(1)
        }
        write_vectors(native, text, out_file)
    case:
        fmt.eprintln(USAGE)
        os.exit(2)
    }
}

// What differs between the two freshness checks.
Extraction_Check :: struct {
    comment, ok_text, language, command: string,
    check: proc(existing, fresh_text: string) -> ir.Quint_Check,
}

QUINT_CHECK := Extraction_Check{"//", "the extraction", "Quint", "extract-quint", ir.check_quint_text}
LEAN_CHECK := Extraction_Check{"--", "the Lean extraction", "Lean", "extract-lean", ir.check_lean_text}

check_extraction :: proc(kind: Extraction_Check, source, path, fresh: string) {
    data, err := os.read_entire_file_from_path(path, context.allocator)
    if err != nil {
        fmt.eprintfln("%s: cannot read the extraction", path)
        os.exit(1)
    }
    // The provenance label is outside the body hash. Source content is
    // covered by the source-file hashes, so freshness ignores the label.
    existing := with_source_label(string(data), fresh, kind.comment)
    switch kind.check(existing, fresh) {
    case .Ok:
        write_stdout(fmt.tprintfln("ok %s is %s of %s", path, kind.ok_text, source))
    case .Malformed:
        fmt.eprintfln("%s: not a raven-ir %s extraction (header missing)", path, kind.language)
        os.exit(1)
    case .Edited:
        fmt.eprintfln("%s: edited by hand (the body does not match its recorded hash); regenerate with raven-ir %s", path, kind.command)
        os.exit(1)
    case .Stale:
        fmt.eprintfln("%s: stale; %s no longer produces this text (run raven-ir %s)", path, source, kind.command)
        have_lines := strings.split_lines(existing)
        want_lines := strings.split_lines(fresh)
        for i in 0 ..< min(len(have_lines), len(want_lines)) {
            if have_lines[i] != want_lines[i] {
                fmt.eprintfln("  first difference at line %d:\n    file:  %s\n    fresh: %s", i + 1, have_lines[i], want_lines[i])
                break
            }
        }
        os.exit(1)
    }
}

// lifetime: the worker owns the module until the command exits.
must_load :: proc(path: string, opts: ir.Options) -> ^ir.Module {
    m := load(path, opts)
    if m == nil {
        os.exit(1)
    }
    return m
}

print_diagnostics :: proc(path: string, diags: []ir.Diagnostic) {
    for d in diags {
        shown := d
        if shown.span.file != "" {
            shown.span.file = fmt.tprintf("%s/%s", normalize_label(path), d.span.file) if os.is_directory(path) else path
        }
        fmt.eprintln(ir.format_diagnostic(shown))
    }
}

// Extraction of PATH as Lean text; diagnostics go to stderr.
extract_lean_text :: proc(path: string, opts: ir.Options, module_name: string) -> (string, bool) {
    m, label := load_extraction(path, opts)
    if m == nil {
        return "", false
    }
    text, diags, ok := ir.extract_lean(m, ir.Lean_Options{module_name = module_name, source_label = label, check_invariants = check_invariants})
    if !ok {
        print_diagnostics(path, diags)
        fmt.eprintfln("%s: cannot extract Lean (%d error(s))", path, len(diags))
        return "", false
    }
    print_diagnostics(path, diags) // warnings of a successful extraction
    return text, true
}

// `existing` with its `<comment> source:` header line replaced by the one of `fresh`.
with_source_label :: proc(existing, fresh: string, comment := "//") -> string {
    key := strings.concatenate({comment, " source: "}, context.temp_allocator)
    line_of :: proc(text, key, comment: string) -> (start, end: int, ok: bool) {
        pos := 0
        for pos < len(text) && strings.has_prefix(text[pos:], comment) {
            nl := strings.index_byte(text[pos:], '\n')
            if nl < 0 {
                return 0, 0, false
            }
            if strings.has_prefix(text[pos:], key) {
                return pos, pos + nl, true
            }
            pos += nl + 1
        }
        return 0, 0, false
    }
    es, ee, eok := line_of(existing, key, comment)
    fs, fe, fok := line_of(fresh, key, comment)
    if !eok || !fok {
        return existing
    }
    return strings.concatenate({existing[:es], fresh[fs:fe], existing[ee:]})
}

normalize_label :: proc(path: string) -> string {
    p := strings.trim_right(path, "/")
    for strings.has_prefix(p, "./") {
        p = p[2:]
    }
    return p
}

// Load in-tree sources through the recorded spelling so headers and file names agree.
// Preserve a selected symlink so a later check follows retargeting.
extraction_source :: proc(path: string) -> (label, operand: string) {
    source, source_err := os.get_absolute_path(path, context.allocator)
    if source_err != nil {return normalize_label(path), path}
    root, root_err := os.get_absolute_path(".", context.temp_allocator)
    if root_err != nil {return source, path}
    prefix := strings.concatenate({strings.trim_right(root, os.Path_Separator_String), os.Path_Separator_String}, context.temp_allocator)
    if source != root && !strings.has_prefix(source, prefix) {return source, path}
    canonical := "." if source == root else source[len(prefix):]
    if path == root {return ".", "."}
    if !os.is_absolute_path(path) {
        label = relative_source_label(path, canonical)
        return label, label
    }
    if strings.has_prefix(path, prefix) {
        label = relative_source_label(path[len(prefix):], canonical)
        return label, label
    }

    // An absolute operand may reach the checkout through a link to the root.
    for end in 1..=len(path) {
        if end < len(path) && path[end] != os.Path_Separator {continue}
        ancestor, err := os.get_absolute_path(path[:end], context.temp_allocator)
        if err == nil && ancestor == root {
            label = relative_source_label(path[end:], canonical)
            return label, label
        }
    }
    return path, path
}

relative_source_label :: proc(path, canonical: string) -> string {
    if path == canonical {return canonical}
    parts := make([dynamic]string, context.temp_allocator)
    uses_link := false
    rest := path
    for {
        part, more := strings.split_iterator(&rest, os.Path_Separator_String)
        if !more {break}
        if part == "" || part == "." {continue}
        if part == ".." && len(parts) > 0 && parts[len(parts) - 1] != ".." {
            // Cancel only an ordinary directory. A symlink's parent is the target's parent.
            parent := strings.join(parts[:len(parts) - 1], os.Path_Separator_String, context.temp_allocator)
            if real_parent, err := os.get_absolute_path(parent, context.temp_allocator); err == nil {
                directory := strings.concatenate({real_parent, os.Path_Separator_String, parts[len(parts) - 1]}, context.temp_allocator)
                if info, err := os.lstat(directory, context.temp_allocator); err == nil && info.type == .Directory {
                    pop(&parts)
                    continue
                }
            }
        }
        append(&parts, part)
        if !uses_link && part != ".." {
            selected := strings.join(parts[:], os.Path_Separator_String, context.temp_allocator)
            if info, err := os.lstat(selected, context.temp_allocator); err == nil {
                uses_link = info.type == .Symlink
            }
        }
    }
    return strings.join(parts[:], os.Path_Separator_String) if uses_link else canonical
}

// Compute an extraction label only after the advanced loader has checked the raw path.
load_extraction :: proc(path: string, opts: ir.Options) -> (^ir.Module, string) {
    if opts.fragment == .Advanced {
        m := load(path, opts)
        if m == nil do return nil, ""
        label, _ := extraction_source(path)
        return m, label
    }
    label, operand := extraction_source(path)
    return load(path, opts, operand), label
}

// Extraction of PATH as Quint text; diagnostics go to stderr.
extract :: proc(path: string, opts: ir.Options, module_name: string) -> (string, bool) {
    m, label := load_extraction(path, opts)
    if m == nil {
        return "", false
    }
    if unknown, bounds_ok := ir.apply_quint_bounds(m, quint_bounds[:]); !bounds_ok {
        fmt.eprintfln("--quint-bound: '%s' is not a procedure of %s", unknown, path)
        os.exit(2)
    }
    text, diags, ok := ir.extract_quint(m, ir.Quint_Options{module_name = module_name, source_label = label, check_invariants = check_invariants, cli_bounds = quint_bounds[:]})
    if !ok {
        print_diagnostics(path, diags)
        fmt.eprintfln("%s: cannot extract Quint (%d error(s))", path, len(diags))
        return "", false
    }
    return text, true
}

write_output :: proc(text, out_file: string) {
    if out_file == "" {
        write_stdout(text)
        return
    }
    outputs := [1]Output{{path = out_file, text = text}}
    if !publish_outputs(outputs[:]) {
        os.exit(1)
    }
}

write_checked :: proc(file: ^os.File, text: string) -> os.Error {
    n, err := os.write_string(file, text)
    if err != nil {return err}
    if n != len(text) {return .Short_Write}
    return nil
}

write_stdout :: proc(text: string) {
    if err := write_checked(os.stdout, text); err != nil {
        fmt.eprintfln("cannot write stdout: %v", err)
        os.exit(1)
    }
}

Output :: struct {
    path, text: string,
    destination, temporary: string,
    info: os.File_Info,
    exists: bool,
}

publish_outputs :: proc(outputs: []Output) -> bool {
    for &output, i in outputs {
        destination, info, err := output_destination(output.path)
        if err == nil && info.type == .Directory {err = .Is_Dir}
        if err != nil && err != .Not_Exist {
            fmt.eprintfln("cannot write %s: %v", output.path, err)
            return false
        }
        output.destination = destination
        output.info = info
        output.exists = err == nil
        for previous in outputs[:i] {
            overlaps, compare_err := output_overlap(output, previous)
            if compare_err != nil {
                fmt.eprintfln("cannot compare output destinations %s and %s: %v", previous.path, output.path, compare_err)
                return false
            }
            if overlaps {
                fmt.eprintfln("overlapping output destinations: %s and %s", previous.path, output.path)
                return false
            }
        }
    }
    defer {
        for output in outputs {
            if output.temporary != "" {os.remove(output.temporary)}
        }
    }
    for &output in outputs {
        if err := stage_output(&output); err != nil {
            fmt.eprintfln("cannot write %s: %v", output.path, err)
            return false
        }
    }
    for &output in outputs {
        if output.temporary == "" {continue}
        if err := os.rename(output.temporary, output.destination); err != nil {
            fmt.eprintfln("cannot publish %s: %v", output.path, err)
            return false
        }
        output.temporary = ""
    }
    return true
}

output_overlap :: proc(a, b: Output) -> (matches: bool, err: os.Error) {
    if a.destination == b.destination {return true, nil}
    if a.exists && b.exists {return same_output_file(a.info, b.info), nil}
    if a.exists || b.exists {return false, nil}
    // A missing file still occupies a slot in a real directory, which can have aliases of its own.
    a_dir, b_dir := os.dir(a.destination), os.dir(b.destination)
    a_parent := os.stat(a_dir if a_dir != "" else ".", context.temp_allocator) or_return
    b_parent := os.stat(b_dir if b_dir != "" else ".", context.temp_allocator) or_return
    if !same_output_file(a_parent, b_parent) {return false, nil}

    // Ask the destination filesystem about names in a private directory on the same volume.
    probe := os.make_directory_temp(a_dir if a_dir != "" else ".", ".raven-ir-names-", context.temp_allocator) or_return
    defer os.remove_all(probe)
    first := strings.concatenate({probe, os.Path_Separator_String, os.base(a.destination)}, context.temp_allocator)
    second := strings.concatenate({probe, os.Path_Separator_String, os.base(b.destination)}, context.temp_allocator)
    if err := os.make_directory(first); err != nil {return false, err}
    _, err = os.lstat(second, context.temp_allocator)
    if err == .Not_Exist {return false, nil}
    return err == nil, err
}

same_output_file :: proc(a, b: os.File_Info) -> bool {
    return a.inode != 0 && a.inode == b.inode && a.device == b.device
}

// Follow final-component links just as opening the original output path would.
// Keep '..' in relative link targets for the filesystem to resolve.
output_destination :: proc(path: string) -> (target: string, info: os.File_Info, err: os.Error) {
    target = path
    for _ in 0..<40 {
        dir, name := os.split_path(target)
        // lstat must preserve traversal before the final component on every target.
        parent := os.get_absolute_path(dir, context.temp_allocator) or_return
        if name != "" {
            target = strings.concatenate({strings.trim_right(parent, os.Path_Separator_String), os.Path_Separator_String, name})
        }
        info, err = os.lstat(target, context.temp_allocator)
        if err != nil || info.type != .Symlink {return}
        // Let the OS follow links to non-regular sinks.
        sink, sink_err := os.stat(target, context.temp_allocator)
        if sink_err == nil && sink.type != .Regular {return target, sink, nil}
        next := os.read_link(target, context.allocator) or_return
        if os.is_absolute_path(next) {
            target = next
        } else {
            target = strings.concatenate({parent, os.Path_Separator_String, next})
        }
    }
    return target, {}, .Invalid_Path
}

stage_output :: proc(output: ^Output) -> os.Error {
    path, info, exists := output.destination, output.info, output.exists
    if os.base(path) == "" {return .Invalid_Path}
    if exists {
        // Check the original file's write access before replacing it. For a
        // device or pipe, write to the open sink without replacing its entry.
        file := os.open(path, {.Write}) or_return
        write_err: os.Error
        if info.type != .Regular {write_err = write_checked(file, output.text)}
        close_err := os.close(file)
        if write_err != nil {return write_err}
        if close_err != nil || info.type != .Regular {return close_err}
    }
    dir := os.dir(path)
    file := os.create_temp_file(dir if dir != "" else ".", ".raven-ir-") or_return
    temp, clone_err := strings.clone(os.name(file))
    if clone_err != nil {
        os.remove(os.name(file))
        os.close(file)
        return clone_err
    }
    output.temporary = temp
    write_err := write_checked(file, output.text)
    close_err := os.close(file)
    if write_err != nil {return write_err}
    if close_err != nil {return close_err}
    if exists {return os.chmod(temp, info.mode)}
    return nil
}

// Load PATH; on rejection print every diagnostic and return nil.
load :: proc(path: string, opts: ir.Options, operand := "") -> ^ir.Module {
    m := ir.load_path(path if operand == "" else operand, opts)
    if !ir.module_ok(m) {
        is_dir := os.is_directory(path)
        for d in m.diags {
            shown := d
            if d.span.file != "" {
                shown.span.file = path if !is_dir else fmt.tprintf("%s/%s", strings.trim_right(path, "/"), d.span.file)
            } else {
                shown.span.file = path
            }
            fmt.eprintln(ir.format_diagnostic(shown))
        }
        fmt.eprintfln("%s: rejected with %d error(s)", path, len(m.diags))
        ir.destroy_module(m)
        return nil
    }
    return m
}

check_one :: proc(path: string, opts: ir.Options) -> bool {
    m := load(path, opts)
    if m == nil {
        return false
    }
    obligations := ir.collect_obligations(m)
    write_stdout(fmt.tprintfln("ok %s: package %s, %d enums, %d structs, %d consts, %d procs, %d obligations",
        path, m.package_name, len(m.enums), len(m.structs), len(m.consts), len(m.procs), len(obligations)))
    ir.destroy_module(m)
    return true
}

// Keep driver generation local to this vector request.
native_begin :: proc(m: ^ir.Module) -> ^ir.Vec_Native {
    if native_prefix == "" {
        return nil
    }
    if m.contract_manifest_hash != "" {
        fmt.eprintln("--native cannot sample a contract graph")
        os.exit(2)
    }
    if !ir.module_is_advanced(m) {
        fmt.eprintln("--native requires a module using advanced constructs")
        os.exit(2)
    }
    return ir.vec_native_make(native_import)
}

write_vectors :: proc(native: ^ir.Vec_Native, text, out_file: string) {
    if native == nil {
        write_output(text, out_file)
        return
    }
    if native.k == 0 {
        fmt.eprintln("no native vectors were generated")
        os.exit(1)
    }
    driver, expected := ir.vec_native_texts(native)
    if driver == "" || expected == "" {
        fmt.eprintln("cannot generate native vector outputs")
        os.exit(1)
    }
    outputs := [3]Output{
        {path = fmt.aprintf("%s.odin", native_prefix), text = driver},
        {path = fmt.aprintf("%s.expected", native_prefix), text = expected},
        {path = out_file, text = text},
    }
    if !publish_outputs(outputs[:]) {
        os.exit(1)
    }
}
