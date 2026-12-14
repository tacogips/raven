package main

// Adversarial frontend probe (see impl-plans/fable-frontend.md).
//
//   probe check [--checked] FILE
//       prints `ACCEPT` or `REJECT <codes...>` (always exit 0)
//   probe eval  [--checked] FILE CALLS
//       loads FILE with the production frontend and runs every line of CALLS
//       through the production evaluator. A CALLS line is
//           label proc int...
//       where, for a state-update procedure, the leading ints are the flattened
//       state followed by the flattened arguments (bool 0/1, enum numeric value,
//       struct fields in declaration order). Output per line:
//           label ret=<flat|-> state=<flat|->
//           label fault=<Kind>
//       A rejected module prints `REJECT <codes...>` only.
// Exit 3 means the probe itself could not make the measurement.

import ir "../../../../ir"
import "core:fmt"
import "core:os"
import "core:strings"

parse_int :: proc(s: string) -> (v: i128, ok: bool) {
    t := s
    neg := false
    if len(t) > 0 && t[0] == '-' {
        neg = true
        t = t[1:]
    }
    if len(t) == 0 {
        return 0, false
    }
    for ch in t {
        if ch < '0' || ch > '9' {
            return 0, false
        }
        v = v * 10 + i128(ch - '0')
    }
    return -v if neg else v, true
}

build :: proc(m: ^ir.Module, t: ir.Type, toks: []string, pos: ^int) -> (v: ir.Value, ok: bool) {
    #partial switch t.kind {
    case .Struct:
        sd := ir.find_struct(m, t.name)
        if sd == nil {
            return {}, false
        }
        v = ir.Value{kind = .Struct, fields = make([]ir.Value, len(sd.fields))}
        for f, i in sd.fields {
            v.fields[i] = build(m, f.type, toks, pos) or_return
        }
        return v, true
    case .Bool, .Int, .Enum:
        if pos^ >= len(toks) {
            return {}, false
        }
        i := parse_int(toks[pos^]) or_return
        pos^ += 1
        return ir.Value{kind = t.kind, i = i}, true
    }
    return {}, false
}

flat :: proc(sb: ^strings.Builder, v: ir.Value, first: ^bool) {
    if v.kind == .Struct {
        for f in v.fields {
            flat(sb, f, first)
        }
        return
    }
    if !first^ {
        strings.write_byte(sb, ',')
    }
    first^ = false
    fmt.sbprintf(sb, "%d", v.i)
}

flat_string :: proc(v: ir.Value) -> string {
    sb := strings.builder_make()
    first := true
    flat(&sb, v, &first)
    return strings.to_string(sb)
}

die :: proc(format: string, args: ..any) -> ! {
    fmt.eprintfln(format, ..args)
    os.exit(3)
}

main :: proc() {
    args := os.args[1:]
    opts := ir.Options{}
    rest: [dynamic]string
    for a in args {
        if a == "--checked" {
            opts.default_mode = .Checked
        } else {
            append(&rest, a)
        }
    }
    if len(rest) < 2 {
        die("usage: probe check|eval [--checked] FILE [CALLS]")
    }
    m := ir.load_path(rest[1], opts)
    if !ir.module_ok(m) {
        sb := strings.builder_make()
        strings.write_string(&sb, "REJECT")
        for d in m.diags {
            fmt.sbprintf(&sb, " %v", d.code)
        }
        fmt.println(strings.to_string(sb))
        return
    }
    switch rest[0] {
    case "check":
        fmt.println("ACCEPT")
    case "eval":
        if len(rest) != 3 {
            die("eval needs FILE CALLS")
        }
        data, err := os.read_entire_file_from_path(rest[2], context.allocator)
        if err != nil {
            die("cannot read %s", rest[2])
        }
        text := string(data)
        for line in strings.split_lines_iterator(&text) {
            l := strings.trim_space(line)
            if l == "" || l[0] == '#' {
                continue
            }
            toks := strings.fields(l)
            if len(toks) < 2 {
                die("bad call line: %s", l)
            }
            pd := ir.find_proc(m, toks[1])
            if pd == nil {
                die("no procedure %s", toks[1])
            }
            pos := 2
            state: ir.Value
            has_state := pd.kind == .State_Update
            if has_state {
                s, ok := build(m, ir.Type{kind = .Struct, name = pd.state_type}, toks, &pos)
                if !ok {
                    die("bad state in: %s", l)
                }
                state = s
            }
            vals := make([]ir.Value, pd.param_count)
            for i in 0 ..< pd.param_count {
                v, ok := build(m, pd.locals[i].type, toks, &pos)
                if !ok {
                    die("bad argument %d in: %s", i, l)
                }
                vals[i] = v
            }
            if pos != len(toks) {
                die("too many values in: %s", l)
            }
            ret, f, ok := ir.call_proc(m, toks[1], &state if has_state else nil, vals)
            if !ok {
                die("call_proc refused: %s", l)
            }
            if f.kind != .None {
                fmt.printfln("%s fault=%v", toks[0], f.kind)
                continue
            }
            fmt.printfln("%s ret=%s state=%s", toks[0], flat_string(ret) if pd.has_result else "-", flat_string(state) if has_state else "-")
        }
    case:
        die("unknown command %s", rest[0])
    }
}
