package main

// Adversarial probe for the advanced fragment (stages 10-14).
//
//   probe CASE.odin CALLS.txt
//   probe CASE.odin --json        canonical JSON of the accepted module (ir.module_to_json)
//
// Loads CASE.odin with the production frontend (ir.load_path, --fragment=advanced) and runs every call of CALLS.txt
// through the production evaluator. Nothing here knows any fixture: values are built from the parameter types of the
// lowered module and printed from the declared types.
//
// CALLS.txt, one call per line (`#` starts a comment):
//     LABEL PROC [s=VALUE] VALUE...
//     opts inv | opts noinv            evaluate spec.invariant from here on (Eval_Options.check_invariants)
// VALUE: integer | true | false | {V,V,...} (struct) | [V,V,...] (array or slice); no blanks inside a value.
//
// Output, one line per call:
//     LABEL [ret=V] [st=V] [aI=V]...   aI: final pointee of pointer parameter I / final elements of slice parameter I
//     LABEL FAULT Kind
// Exit status: 0 evaluated, 3 the frontend rejected the source (`DIAG code line:col` lines), 2 usage or a bad script.

import ir "../../../../ir"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

Tree :: struct {
    is_list: bool,
    atom:    string,
    kids:    [dynamic]Tree,
}

parse_tree :: proc(s: string, pos: ^int) -> (t: Tree, ok: bool) {
    if pos^ >= len(s) {
        return {}, false
    }
    if s[pos^] == '{' || s[pos^] == '[' {
        close: u8 = '}' if s[pos^] == '{' else ']'
        pos^ += 1
        t.is_list = true
        if pos^ < len(s) && s[pos^] == close {
            pos^ += 1
            return t, true
        }
        for {
            kid := parse_tree(s, pos) or_return
            append(&t.kids, kid)
            if pos^ >= len(s) {
                return {}, false
            }
            if s[pos^] == ',' {
                pos^ += 1
                continue
            }
            if s[pos^] == close {
                pos^ += 1
                return t, true
            }
            return {}, false
        }
    }
    start := pos^
    for pos^ < len(s) && s[pos^] != ',' && s[pos^] != '}' && s[pos^] != ']' {
        pos^ += 1
    }
    t.atom = s[start:pos^]
    return t, len(t.atom) > 0
}

build :: proc(m: ^ir.Module, t: ir.Type, tr: Tree) -> (v: ir.Value, ok: bool) {
    #partial switch t.kind {
    case .Bool:
        if tr.is_list || (tr.atom != "true" && tr.atom != "false") {
            return {}, false
        }
        return ir.value_bool(tr.atom == "true"), true
    case .Int, .Enum:
        if tr.is_list {
            return {}, false
        }
        n := strconv.parse_i128(tr.atom) or_return
        if t.kind == .Enum {
            return ir.value_enum(n), true
        }
        if !ir.in_range(t.int_kind, n) {
            return {}, false
        }
        return ir.value_int(n), true
    case .Struct:
        sd := ir.find_struct(m, t.name)
        if sd == nil || !tr.is_list || len(tr.kids) != len(sd.fields) {
            return {}, false
        }
        fields := make([]ir.Value, len(sd.fields))
        for f, i in sd.fields {
            fields[i] = build(m, f.type, tr.kids[i]) or_return
        }
        return ir.Value{kind = .Struct, fields = fields}, true
    case .Array, .Slice:
        if !tr.is_list || (t.kind == .Array && len(tr.kids) != t.array_len) {
            return {}, false
        }
        elems := make([]ir.Value, len(tr.kids))
        for k, i in tr.kids {
            elems[i] = build(m, t.elem^, k) or_return
        }
        if t.kind == .Slice {
            return ir.value_slice(elems), true // fresh storage: the caller of the entry call owns it
        }
        return ir.Value{kind = .Array, elems = elems}, true
    }
    return {}, false
}

show :: proc(sb: ^strings.Builder, m: ^ir.Module, t: ir.Type, v: ir.Value) {
    #partial switch t.kind {
    case .Bool:
        strings.write_string(sb, "true" if v.i != 0 else "false")
    case .Int, .Enum:
        fmt.sbprintf(sb, "%d", v.i)
    case .Struct:
        sd := ir.find_struct(m, t.name)
        strings.write_string(sb, "{")
        for f, i in sd.fields {
            if i > 0 {
                strings.write_string(sb, ",")
            }
            show(sb, m, f.type, v.fields[i])
        }
        strings.write_string(sb, "}")
    case .Array, .Slice:
        strings.write_string(sb, "[")
        for e, i in v.elems {
            if i > 0 {
                strings.write_string(sb, ",")
            }
            show(sb, m, t.elem^, e)
        }
        strings.write_string(sb, "]")
    case:
        strings.write_string(sb, "?")
    }
}

main :: proc() {
    if len(os.args) != 3 {
        fmt.eprintln("usage: probe CASE.odin CALLS.txt")
        os.exit(2)
    }
    m := ir.load_path(os.args[1], ir.Options{fragment = .Advanced})
    if m == nil {
        fmt.eprintln("probe: load_path returned nil")
        os.exit(2)
    }
    if len(m.diags) > 0 {
        for d in m.diags {
            fmt.printfln("DIAG %v %d:%d", d.code, d.span.start_line, d.span.start_col)
            fmt.eprintln(ir.format_diagnostic(d))
        }
        os.exit(3)
    }
    if problems := ir.validate_module(m); len(problems) > 0 {
        for p in problems {
            fmt.eprintfln("probe: the accepted module fails validate_module: %s", p)
        }
        os.exit(2)
    }
    if os.args[2] == "--json" {
        os.write_string(os.stdout, ir.module_to_json(m))
        return
    }
    script, err := os.read_entire_file_from_path(os.args[2], context.allocator)
    if err != nil {
        fmt.eprintfln("probe: cannot read %s", os.args[2])
        os.exit(2)
    }
    opts := ir.Eval_Options{}
    text := string(script)
    for raw in strings.split_lines_iterator(&text) {
        line := strings.trim_space(raw)
        if line == "" || strings.has_prefix(line, "#") {
            continue
        }
        toks := strings.fields(line)
        if toks[0] == "opts" && len(toks) == 2 {
            opts.check_invariants = toks[1] == "inv"
            continue
        }
        if len(toks) < 2 {
            fmt.eprintfln("probe: bad line: %s", line)
            os.exit(2)
        }
        label, name := toks[0], toks[1]
        pd := ir.find_proc(m, name)
        if pd == nil {
            fmt.eprintfln("probe: %s: no procedure '%s'", label, name)
            os.exit(2)
        }
        rest := toks[2:]
        state: ir.Value
        state_ptr: ^ir.Value
        st_type := ir.Type{kind = .Struct, name = pd.state_type}
        if pd.kind == .State_Update {
            if len(rest) == 0 || !strings.has_prefix(rest[0], "s=") {
                fmt.eprintfln("probe: %s: '%s' updates state; the first value must be s=...", label, name)
                os.exit(2)
            }
            pos := 0
            tr, tok := parse_tree(rest[0][2:], &pos)
            sv, bok := build(m, st_type, tr)
            if !tok || !bok {
                fmt.eprintfln("probe: %s: bad state value", label)
                os.exit(2)
            }
            state = sv
            state_ptr = &state
            rest = rest[1:]
        }
        if len(rest) != pd.param_count {
            fmt.eprintfln("probe: %s: '%s' takes %d value(s), the script has %d", label, name, pd.param_count, len(rest))
            os.exit(2)
        }
        args := make([]ir.Value, pd.param_count)
        for a, i in rest {
            pos := 0
            tr, tok := parse_tree(a, &pos)
            av, bok := build(m, pd.locals[i].type, tr)
            if !tok || !bok || pos != len(a) {
                fmt.eprintfln("probe: %s: bad value %d for a %s", label, i, ir.type_string(pd.locals[i].type))
                os.exit(2)
            }
            args[i] = av
        }
        ret, outs, f, ok := ir.call_proc_borrows(m, name, state_ptr, args, opts)
        if !ok {
            fmt.printfln("%s REFUSED", label)
            continue
        }
        if f.kind != .None {
            fmt.printfln("%s FAULT %v", label, f.kind)
            continue
        }
        sb := strings.builder_make()
        strings.write_string(&sb, label)
        if pd.has_result {
            strings.write_string(&sb, " ret=")
            show(&sb, m, pd.result, ret)
        }
        if state_ptr != nil {
            strings.write_string(&sb, " st=")
            show(&sb, m, st_type, state)
        }
        for i in 0 ..< pd.param_count {
            t := pd.locals[i].type
            is_ptr := i < len(pd.param_modes) && pd.param_modes[i] == .Mut_Ptr
            if is_ptr && i < len(outs) {
                fmt.sbprintf(&sb, " a%d=", i)
                show(&sb, m, t, outs[i])
            } else if t.kind == .Slice {
                fmt.sbprintf(&sb, " a%d=", i)
                show(&sb, m, t, args[i]) // the storage the entry call handed in
            }
        }
        fmt.println(strings.to_string(sb))
    }
}
