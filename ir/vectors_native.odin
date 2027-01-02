package ir

// Native oracle for the differential vectors (advanced fragment).
//
// While quint_vectors / lean_vectors generate the vectors of a module, this sink records every committed vector
// twice more:
//   * an Odin driver that calls the *actual* procedures of the package (`import p "<import>"`) with the same
//     inputs, and prints their results in a canonical text format;
//   * the IR evaluator's outcome of the same vector in the same format.
// A driver run is `driver all` (every in-domain vector, one line each) or `driver K` (vector K alone, used for the
// out-of-domain vectors that must trap natively). The expected file has one line per vector:
//     K R:<result> O<j>:<final value of mutable parameter j>        in-domain
//     K F:<Fault_Kind> trap | model                                  trap: native Odin must die; model: the
//                                                                    fault only exists in the semantics (Odin
//                                                                    wraps, ignores spec.bound, may not stop)
// The driver does not run the model-only vectors at all.

import "core:mem"
import "core:fmt"
import "core:strings"
import "core:slice"

Vec_Native :: struct {
    import_path: string,
    dep_imports: [dynamic]Native_Import,
    dep_paths:   strings.Builder, // owns the bytes referenced by dep_imports offsets
    driver:      strings.Builder, // the v_K procedures
    expected:    strings.Builder,
    in_domain:   [dynamic]int,
    traps:       [dynamic]int, // out-of-domain vectors that must kill the native process
    k:           int,
    gate:        Alloc_Gate, // the builders and lists grow through it: a Vec_Native is never copied
    refused:     bool,
    call_arena:  bool,
    unusable:    bool, // the sink itself could not be built: every generation into it fails
}

// The answer when not even a sink can be had. Callers read it and never write it.
@(private)
unusable_native := Vec_Native{unusable = true}

@(private)
Native_Import :: struct {
    index, start, end: int,
}

Vec_Native_Mark :: struct {
    driver, expected, in_domain, traps, k, dep_imports, dep_paths: int,
    call_arena: bool,
}

vec_native_mark :: proc(n: ^Vec_Native) -> Vec_Native_Mark {
    if n == nil {
        return {}
    }
    return {len(n.driver.buf), len(n.expected.buf), len(n.in_domain), len(n.traps), n.k, len(n.dep_imports), len(n.dep_paths.buf), n.call_arena}
}

// Forget everything committed after `mark`: a failed generation leaves no vector and no advanced counter.
vec_native_rollback :: proc(n: ^Vec_Native, mark: Vec_Native_Mark) {
    if n == nil {
        return
    }
    resize(&n.driver.buf, mark.driver)
    resize(&n.expected.buf, mark.expected)
    resize(&n.in_domain, mark.in_domain)
    resize(&n.traps, mark.traps)
    resize(&n.dep_imports, mark.dep_imports)
    resize(&n.dep_paths.buf, mark.dep_paths)
    n.k = mark.k
    n.call_arena = mark.call_arena
    n.refused = false
}

// Never nil: a sink that cannot be allocated makes the generation that was asked to fill it fail,
// so a requested driver is not silently left out.
vec_native_make :: proc(import_path: string, allocator := context.allocator) -> ^Vec_Native {
    refused := false
    once := Alloc_Gate{allocator, &refused}
    n, err := new(Vec_Native, gate_allocator(&once))
    if err != nil {
        return &unusable_native
    }
    n.gate = {allocator, &n.refused}
    grow := gate_allocator(&n.gate)
    n.import_path = import_path
    n.dep_imports.allocator = grow
    n.dep_paths.buf.allocator = grow
    n.driver = strings.builder_make(grow)
    n.expected = strings.builder_make(grow)
    n.in_domain = make([dynamic]int, grow)
    n.traps = make([dynamic]int, grow)
    if n.refused {
        delete(n.driver.buf)
        delete(n.expected.buf)
        free(n, allocator)
        return &unusable_native
    }
    return n
}

// The driver source and the expected text; both empty when an allocation is refused.
vec_native_texts :: proc(n: ^Vec_Native, allocator := context.allocator) -> (driver, expected: string) {
    x: Extraction_Gate
    out, temp := extraction_begin(&x, allocator)
    context.allocator, context.temp_allocator = out, temp
    sb := native_driver(n, out)
    defer strings.builder_destroy(&sb) // at its capacity, with the allocator that grew it
    if x.refused {
        return "", ""
    }
    // exact copies, published together or not at all
    d, d_ok := publish_text(strings.to_string(sb), out)
    e, e_ok := publish_text(strings.to_string(n.expected), out)
    if !d_ok || !e_ok || x.refused {
        delete(d, allocator)
        delete(e, allocator)
        return "", ""
    }
    return d, e
}

@(private = "file")
native_driver :: proc(n: ^Vec_Native, allocator: mem.Allocator) -> strings.Builder {
    sb := strings.builder_make(allocator)
    fmt.sbprintf(&sb, "package main\n\nimport \"core:fmt\"\nimport \"core:os\"\nimport \"core:strconv\"\nimport p \"%s\"\n", n.import_path)
    if n.call_arena {
        strings.write_string(&sb, "import \"core:mem\"\n")
    }
    if len(n.dep_imports) > 0 {
        deps, err := slice.clone(n.dep_imports[:], context.temp_allocator)
        if err != nil {
            return sb
        }
        slice.sort_by(deps, proc(a, b: Native_Import) -> bool { return a.index < b.index })
        paths := strings.to_string(n.dep_paths)
        for dep in deps {
            fmt.sbprintf(&sb, "import d%d \"%s\"\n", dep.index, paths[dep.start:dep.end])
        }
    }
    strings.write_byte(&sb, '\n')
    strings.write_string(&sb, "// generated by raven-ir (vectors_native.odin); do not edit\n\n")
    strings.write_string(&sb, strings.to_string(n.driver))
    strings.write_string(&sb, "main :: proc() {\n    if len(os.args) < 2 { os.exit(64) }\n")
    strings.write_string(&sb, "    if os.args[1] == \"all\" {\n")
    for k in n.in_domain {
        fmt.sbprintf(&sb, "        v_%d()\n", k)
    }
    strings.write_string(&sb, "        return\n    }\n")
    strings.write_string(&sb, "    k, ok := strconv.parse_int(os.args[1])\n    if !ok { os.exit(64) }\n    switch k {\n")
    for k in n.traps {
        fmt.sbprintf(&sb, "    case %d: v_%d()\n", k, k)
    }
    strings.write_string(&sb, "    case: os.exit(64)\n    }\n}\n")
    return sb
}

vec_native_traps :: proc(k: Fault_Kind) -> bool {
    #partial switch k {
    case .Index_OOB, .Slice_OOB, .Div_By_Zero, .Type_Assertion:
        return true
    }
    return false
}

@(private = "file")
odin_arg_name :: proc(a: string) -> string {
    if len(a) == 0 {
        return a
    }
    c := a[0]
    if c >= '0' && c <= '9' || c == '-' {
        return a
    }
    switch a {
    case "bool", "int", "uint", "i8", "i16", "i32", "i64", "u8", "u16", "u32", "u64":
        return a
    }
    return fmt.tprintf("p.%s", a)
}

@(private = "file")
odin_type :: proc(m: ^Module, t: Type) -> string {
    if t.nominal == "int" || t.nominal == "uint" do return t.nominal
    if t.nominal != "" do return odin_named_type(m, t.nominal)
    switch t.kind {
    case .Bool:
        return "bool"
    case .Int:
        return int_name(t.int_kind)
    case .Enum:
        return odin_named_type(m, t.name)
    case .Struct:
        sd := find_struct(m, t.name)
        if sd != nil && sd.mono.origin != "" {
            sb: strings.Builder
            fmt.sbprintf(&sb, "p.%s(", sd.mono.origin)
            for a, i in sd.mono.args {
                if i > 0 {
                    strings.write_string(&sb, ", ")
                }
                strings.write_string(&sb, odin_arg_name(a))
            }
            strings.write_string(&sb, ")")
            return strings.to_string(sb)
        }
        return odin_named_type(m, t.name)
    case .Array:
        return fmt.tprintf("[%d]%s", t.array_len, odin_type(m, t.elem^))
    case .Slice:
        return fmt.tprintf("[]%s", odin_type(m, t.elem^))
    case .Invalid, .Untyped_Int:
    }
    return "?"
}

@(private = "file")
odin_value :: proc(sb: ^strings.Builder, m: ^Module, t: Type, v: Value) {
    switch t.kind {
    case .Bool:
        if t.nominal == "" {
            strings.write_string(sb, "true" if v.i != 0 else "false")
        } else {
            fmt.sbprintf(sb, "%s(%s)", odin_type(m, t), "true" if v.i != 0 else "false")
        }
    case .Int:
        fmt.sbprintf(sb, "%s(%d)", odin_type(m, t), v.i)
    case .Enum:
        fmt.sbprintf(sb, "%s(%d)", odin_type(m, t), v.i)
    case .Struct:
        sd := find_struct(m, t.name)
        fmt.sbprintf(sb, "%s{{", odin_type(m, t))
        for f, i in sd.fields {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            fmt.sbprintf(sb, "%s = ", f.name)
            odin_value(sb, m, f.type, v.fields[i])
        }
        strings.write_string(sb, "}")
    case .Array, .Slice:
        // a slice is passed as a view of a backing array of its length
        fmt.sbprintf(sb, "[%d]%s{{", len(v.elems), odin_type(m, t.elem^))
        for e, i in v.elems {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            odin_value(sb, m, t.elem^, e)
        }
        strings.write_string(sb, "}")
    case .Invalid, .Untyped_Int:
    }
}

// Odin statements that print `expr` of type t in the canonical format.
@(private = "file")
odin_print :: proc(sb: ^strings.Builder, m: ^Module, t: Type, expr: string, depth: int) {
    switch t.kind {
    case .Bool:
        fmt.sbprintf(sb, "        fmt.print(\"true\" if %s else \"false\")\n", expr)
    case .Int:
        fmt.sbprintf(sb, "        fmt.printf(\"%%d\", %s)\n", expr)
    case .Enum:
        decl := find_enum(m, t.name)
        backing := "i64" if int_signed(decl.backing) else "u64"
        fmt.sbprintf(sb, "        fmt.printf(\"%%d\", %s(%s))\n", backing, expr)
    case .Struct:
        sd := find_struct(m, t.name)
        strings.write_string(sb, "        fmt.print(\"{\")\n")
        for f, i in sd.fields {
            if i > 0 {
                strings.write_string(sb, "        fmt.print(\",\")\n")
            }
            odin_print(sb, m, f.type, fmt.tprintf("%s.%s", expr, f.name), depth)
        }
        strings.write_string(sb, "        fmt.print(\"}\")\n")
    case .Array, .Slice:
        strings.write_string(sb, "        fmt.print(\"[\")\n")
        fmt.sbprintf(sb, "        for x%d, i%d in %s {{\n", depth, depth, expr)
        fmt.sbprintf(sb, "            if i%d > 0 {{ fmt.print(\",\") }}\n", depth)
        odin_print(sb, m, t.elem^, fmt.tprintf("x%d", depth), depth + 1)
        strings.write_string(sb, "        }\n        fmt.print(\"]\")\n")
    case .Invalid, .Untyped_Int:
    }
}

// The canonical text of a value (the same format the driver prints).
canon_value :: proc(sb: ^strings.Builder, m: ^Module, t: Type, v: Value) {
    switch t.kind {
    case .Bool:
        strings.write_string(sb, "true" if v.i != 0 else "false")
    case .Int, .Enum:
        fmt.sbprintf(sb, "%d", v.i)
    case .Struct:
        sd := find_struct(m, t.name)
        strings.write_string(sb, "{")
        for f, i in sd.fields {
            if i > 0 {
                strings.write_string(sb, ",")
            }
            canon_value(sb, m, f.type, v.fields[i])
        }
        strings.write_string(sb, "}")
    case .Array, .Slice:
        strings.write_string(sb, "[")
        for e, i in v.elems {
            if i > 0 {
                strings.write_string(sb, ",")
            }
            canon_value(sb, m, t.elem^, e)
        }
        strings.write_string(sb, "]")
    case .Invalid, .Untyped_Int:
    }
}

// Before the call (the evaluator writes through slice arguments): the Odin body of the vector.
vec_native_body :: proc(m: ^Module, pd: ^Proc_Decl, state: ^Value, args: []Value) -> string {
    sb: strings.Builder
    if state != nil {
        strings.write_string(&sb, "        state := ")
        odin_value(&sb, m, state_value_type(pd), state^)
        strings.write_string(&sb, "\n")
    }
    callee := pd.mono.origin if pd.mono.origin != "" else pd.name
    for j in 0 ..< pd.param_count {
        fmt.sbprintf(&sb, "        a%d := ", j)
        odin_value(&sb, m, pd.locals[j].type, args[j])
        strings.write_string(&sb, "\n")
    }
    if m.collection_call_arena {
        strings.write_string(&sb, `        collection_arena: mem.Dynamic_Arena
        saved_allocator := context.allocator
        mem.dynamic_arena_init(&collection_arena, saved_allocator, saved_allocator)
        defer mem.dynamic_arena_destroy(&collection_arena)
        context.allocator = mem.dynamic_arena_allocator(&collection_arena)
        defer context.allocator = saved_allocator
`)
    }
    strings.write_string(&sb, "        ")
    if len(pd.result_names) > 1 {
        for _, i in pd.result_names {
            if i > 0 do strings.write_string(&sb, ", ")
            fmt.sbprintf(&sb, "r%d", i)
        }
        strings.write_string(&sb, " := ")
    } else if pd.has_result {
        strings.write_string(&sb, "r := ")
    }
    fmt.sbprintf(&sb, "p.%s(", callee)
    if state != nil {
        strings.write_string(&sb, "&state")
    }
    for j in 0 ..< pd.param_count {
        if j > 0 || state != nil {
            strings.write_string(&sb, ", ")
        }
        switch pd.param_modes[j] {
        case .Value, .Shared_Ptr:
            fmt.sbprintf(&sb, "a%d", j)
        case .Mut_Ptr:
            fmt.sbprintf(&sb, "&a%d", j)
        case .Shared_Slice, .Mut_Slice:
            fmt.sbprintf(&sb, "a%d[:]", j)
        }
    }
    strings.write_string(&sb, ")\n")
    return strings.to_string(sb)
}

// After the call: commit the vector (driver procedure and expected line). Returns false when the module has a
// procedure shape the native driver does not support.
vec_native_commit :: proc(n: ^Vec_Native, m: ^Module, pd: ^Proc_Decl, body: string, state: ^Value, ret: Value, outs: []Value, f: Fault) -> bool {
    mark := vec_native_mark(n)
    x: Extraction_Gate
    out, temp := extraction_begin(&x, context.allocator)
    context.allocator, context.temp_allocator = out, temp
    if !native_commit(n, m, pd, body, state, ret, outs, f) || x.refused || n.refused {
        vec_native_rollback(n, mark)
        return false
    }
    return true
}

@(private = "file")
native_commit :: proc(n: ^Vec_Native, m: ^Module, pd: ^Proc_Decl, body: string, state: ^Value, ret: Value, outs: []Value, f: Fault) -> bool {
    if m.contract_manifest_hash != "" do return false
    if m.linked {
        if _, ok := native_local_path(n.import_path, ""); !ok {
            return false
        }
        if state != nil && !native_register_type(n, m, Type{kind = .Struct, name = pd.state_type}) {
            return false
        }
        for j in 0 ..< pd.param_count {
            if !native_register_type(n, m, pd.locals[j].type) {
                return false
            }
        }
    }
    if (pd.kind == .State_Update) != (state != nil) {
        return false
    }
    n.call_arena ||= m.collection_call_arena
    k := n.k
    n.k += 1
    if f.kind != .None {
        mode := "trap" if vec_native_traps(f.kind) && !mem_model_only(pd, f) else "model"
        fmt.sbprintf(&n.expected, "%d F:%v %s\n", k, f.kind, mode)
        if mode == "trap" {
            append(&n.traps, k)
            consume := ""
            if m.has_bounded_values && pd.has_result {
                consume = "    _ = r\n"
            }
            fmt.sbprintf(&n.driver, "v_%d :: proc() {{ // %s\n%s%s    fmt.println(\"survived\")\n}}\n\n", k, pd.name, body, consume)
        }
        return true
    }
    append(&n.in_domain, k)
    printer: strings.Builder
    fmt.sbprintf(&printer, "        fmt.print(\"%d\")\n", k)
    exp: strings.Builder
    fmt.sbprintf(&exp, "%d", k)
    if state != nil {
        t := state_value_type(pd)
        strings.write_string(&printer, "        fmt.print(\" S:\")\n")
        odin_print(&printer, m, t, "state", 0)
        strings.write_string(&exp, " S:")
        canon_value(&exp, m, t, state^)
    }
    if pd.has_result {
        strings.write_string(&printer, "        fmt.print(\" R:\")\n")
        if len(pd.result_names) > 1 {
            pack := find_struct(m, pd.result.name)
            strings.write_string(&printer, "        fmt.print(\"{\")\n")
            for slot, i in pack.fields {
                if i > 0 do strings.write_string(&printer, "        fmt.print(\",\")\n")
                odin_print(&printer, m, slot.type, fmt.tprintf("r%d", i), 0)
            }
            strings.write_string(&printer, "        fmt.print(\"}\")\n")
        } else {
            odin_print(&printer, m, pd.result, "r", 0)
        }
        strings.write_string(&exp, " R:")
        canon_value(&exp, m, pd.result, ret)
    }
    for mode, j in pd.param_modes {
        if mode == .Mut_Ptr || mode == .Mut_Slice {
            fmt.sbprintf(&printer, "        fmt.print(\" O%d:\")\n", j)
            odin_print(&printer, m, pd.locals[j].type, fmt.tprintf("a%d", j), 0)
            fmt.sbprintf(&exp, " O%d:", j)
            canon_value(&exp, m, pd.locals[j].type, outs[j])
        }
    }
    strings.write_string(&printer, "        fmt.println()\n")
    fmt.sbprintf(&n.driver, "v_%d :: proc() {{ // %s\n%s%s}}\n\n", k, pd.name, body, strings.to_string(printer))
    fmt.sbprintf(&n.expected, "%s\n", strings.to_string(exp))
    return true
}
