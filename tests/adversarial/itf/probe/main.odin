package main

// Adversarial probe for quint-odin (strict JSON, ITF decoder, Big_Int).
// Used only by tests/adversarial/itf/run.py. Line-oriented output so the
// shell/node side can compare against independent oracles.
//
//   probe trace FILE        parse_trace under a poisoning allocator
//   probe json  CASES       one hex-encoded document per line -> canonical form
//   probe int   CASES       "<type> <hex text>" per line -> checked conversion

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import q "../../../../quint-odin"

// Allocator that never reuses memory: a free fills the block with 0xDD and
// keeps it mapped. Anything still pointing into freed memory therefore reads
// 0xDD deterministically instead of "probably still the old bytes".
Poison :: struct {
    backing: mem.Allocator,
    sizes:   map[rawptr]int,
}

poison_proc :: proc(
    data: rawptr, mode: mem.Allocator_Mode, size, alignment: int,
    old_memory: rawptr, old_size: int, loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
    p := cast(^Poison)data
    retire :: proc(p: ^Poison, ptr: rawptr) {
        if ptr == nil { return }
        if n, ok := p.sizes[ptr]; ok {
            mem.set(ptr, 0xDD, n)
            delete_key(&p.sizes, ptr)
        }
    }
    switch mode {
    case .Alloc, .Alloc_Non_Zeroed:
        res, err := p.backing.procedure(p.backing.data, .Alloc, size, alignment, nil, 0, loc)
        if err == nil && res != nil { p.sizes[raw_data(res)] = size }
        return res, err
    case .Free:
        retire(p, old_memory)
        return nil, nil
    case .Resize, .Resize_Non_Zeroed:
        res, err := p.backing.procedure(p.backing.data, .Alloc, size, alignment, nil, 0, loc)
        if err != nil { return nil, err }
        if old_memory != nil {
            n := p.sizes[old_memory] or_else old_size
            mem.copy(raw_data(res), old_memory, min(n, size))
            retire(p, old_memory)
        }
        if res != nil { p.sizes[raw_data(res)] = size }
        return res, nil
    case .Free_All:
        return nil, .Mode_Not_Implemented
    case .Query_Features:
        set := (^mem.Allocator_Mode_Set)(old_memory)
        if set != nil { set^ = {.Alloc, .Alloc_Non_Zeroed, .Free, .Resize, .Resize_Non_Zeroed, .Query_Features} }
        return nil, nil
    case .Query_Info:
        return nil, .Mode_Not_Implemented
    }
    return nil, .Mode_Not_Implemented
}

hex :: proc(b: []byte) -> string {
    digits := "0123456789abcdef"
    sb := strings.builder_make()
    for c in b {
        strings.write_byte(&sb, digits[c >> 4])
        strings.write_byte(&sb, digits[c & 15])
    }
    return strings.to_string(sb)
}

unhex :: proc(s: string) -> ([]byte, bool) {
    if len(s) % 2 != 0 { return nil, false }
    out := make([]byte, len(s) / 2)
    nib :: proc(c: byte) -> (byte, bool) {
        switch c {
        case '0' ..= '9': return c - '0', true
        case 'a' ..= 'f': return c - 'a' + 10, true
        }
        return 0, false
    }
    for i in 0 ..< len(out) {
        hi, ok1 := nib(s[2 * i])
        lo, ok2 := nib(s[2 * i + 1])
        if !ok1 || !ok2 { return nil, false }
        out[i] = hi << 4 | lo
    }
    return out, true
}

cmd_trace :: proc(path: string) -> int {
    data, rerr := os.read_entire_file(path, context.allocator)
    if rerr != nil {
        fmt.eprintln("probe: cannot read", path)
        return 2
    }
    poison := Poison{backing = context.allocator}
    alloc := mem.Allocator{procedure = poison_proc, data = &poison}
    tr: q.Trace
    err := q.parse_trace(&tr, data, alloc)
    if f, failed := err.?; failed {
        // The fault is read after parse_trace returned, exactly like
        // replay_file / error_string do in production.
        fmt.printfln("REJECT kind=%v detail=%s", f.kind, hex(transmute([]byte)f.detail))
        return 0
    }
    records := 0
    for s in tr.states {
        if _, ok := s.(q.Record); ok { records += 1 }
    }
    loop := "none"
    if n, ok := tr.loop.?; ok { loop = fmt.tprintf("%d", n) }
    fmt.printfln("ACCEPT states=%d records=%d vars=%d loop=%s", len(tr.states), records, len(tr.vars), loop)
    return 0
}

canon :: proc(sb: ^strings.Builder, v: q.Json_Value) {
    switch x in v {
    case q.Json_Null: strings.write_string(sb, "n")
    case bool: strings.write_string(sb, "t" if x else "f")
    case q.Json_Int:
        strings.write_string(sb, "i")
        strings.write_string(sb, string(x))
    case string:
        strings.write_string(sb, "s")
        strings.write_string(sb, hex(transmute([]byte)x))
    case q.Json_Array:
        strings.write_string(sb, "[")
        for item, i in x {
            if i > 0 { strings.write_string(sb, ",") }
            canon(sb, item)
        }
        strings.write_string(sb, "]")
    case q.Json_Object:
        strings.write_string(sb, "{")
        for m, i in x {
            if i > 0 { strings.write_string(sb, ",") }
            strings.write_string(sb, hex(transmute([]byte)m.key))
            strings.write_string(sb, ":")
            canon(sb, m.value)
        }
        strings.write_string(sb, "}")
    case:
        strings.write_string(sb, "?")
    }
}

cmd_json :: proc(path: string) -> int {
    data, rerr := os.read_entire_file(path, context.allocator)
    if rerr != nil { return 2 }
    text := string(data)
    for line in strings.split_lines_iterator(&text) {
        if len(line) == 0 { continue }
        doc, ok := unhex(line[1:])
        if !ok || line[0] != ':' {
            fmt.println("X bad-hex")
            continue
        }
        arena: mem.Dynamic_Arena
        mem.dynamic_arena_init(&arena)
        root, err := q.json_parse(doc, mem.dynamic_arena_allocator(&arena))
        if f, failed := err.?; failed {
            fmt.printfln("R %v", f.kind)
        } else {
            sb := strings.builder_make()
            canon(&sb, root)
            fmt.printfln("A %s", strings.to_string(sb))
        }
        mem.dynamic_arena_destroy(&arena)
        free_all(context.temp_allocator)
    }
    return 0
}

conv :: proc(b: q.Big_Int, $T: typeid) -> string {
    n, ok := q.big_to_int(b, T)
    if !ok { return "fail" }
    return fmt.tprintf("ok %d", n)
}

cmd_int :: proc(path: string) -> int {
    data, rerr := os.read_entire_file(path, context.allocator)
    if rerr != nil { return 2 }
    text := string(data)
    for line in strings.split_lines_iterator(&text) {
        if len(line) == 0 { continue }
        sp := strings.index_byte(line, ' ')
        if sp < 0 {
            fmt.println("X bad-line")
            continue
        }
        raw, ok := unhex(line[sp + 1:])
        if !ok {
            fmt.println("X bad-hex")
            continue
        }
        b := q.Big_Int(string(raw))
        res := "X bad-type"
        switch line[:sp] {
        case "valid": res = "ok 1" if q.big_int_valid(string(raw)) else "fail"
        case "i8": res = conv(b, i8)
        case "i16": res = conv(b, i16)
        case "i32": res = conv(b, i32)
        case "i64": res = conv(b, i64)
        case "u8": res = conv(b, u8)
        case "u16": res = conv(b, u16)
        case "u32": res = conv(b, u32)
        case "u64": res = conv(b, u64)
        case "int": res = conv(b, int)
        case "uint": res = conv(b, uint)
        case "i128":
            n, good := q.big_to_i128(b)
            res = fmt.tprintf("ok %d", n) if good else "fail"
        }
        fmt.println(res)
        free_all(context.temp_allocator)
    }
    return 0
}

main :: proc() {
    if len(os.args) != 3 {
        fmt.eprintln("usage: probe trace|json|int FILE")
        os.exit(2)
    }
    code := 2
    switch os.args[1] {
    case "trace": code = cmd_trace(os.args[2])
    case "json": code = cmd_json(os.args[2])
    case "int": code = cmd_int(os.args[2])
    }
    os.exit(code)
}
