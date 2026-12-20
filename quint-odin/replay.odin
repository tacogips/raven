package quint_odin

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:mem"
import "core:strings"
import "core:strconv"

@(private = "file")
read_trace_bytes :: os.read_entire_file

Row :: json.Object
Model :: struct($State: typeid) {
    actions: map[string]proc(state: ^State, row: Row) -> bool,
    matches: proc(state: ^State, row: Row) -> bool,
    selector: string,
}

// Decode ITF integers without passing through floating point.
integer :: proc(v: json.Value) -> (i64, bool) {
    if n, ok := v.(i64); ok { return n, true }
    obj, valid := v.(Row)
    if !valid || len(obj) != 1 { return 0, false }
    s, ok := obj["#bigint"].(string)
    if !ok || len(s) == 0 { return 0, false }
    n, parsed := strconv.parse_i64(s, 10)
    return n, parsed && fmt.tprintf("%d", n) == s
}

@(private = "file")
legacy_object_get :: proc(o: Json_Object, key: string) -> (Json_Value, bool) {
    for m in o { if m.key == key { return m.value, true } }
    return nil, false
}

@(private = "file")
legacy_numbers_valid :: proc(v: Json_Value) -> bool {
    #partial switch x in v {
    case Json_Int:
        text := string(x)
        if strings.contains_any(text, ".eE") { return true }
        _, ok := to_i64(Big_Int(text))
        return ok
    case Json_Array:
        for item in x { if !legacy_numbers_valid(item) { return false } }
    case Json_Object:
        for member in x { if !legacy_numbers_valid(member.value) { return false } }
    }
    return true
}

@(private = "file")
Legacy_Trace_Validation :: enum { Valid, Invalid, Missing_States }

@(private = "file")
validate_legacy_trace :: proc(root: Json_Value) -> Legacy_Trace_Validation {
    obj, ok := root.(Json_Object)
    if !ok { return .Invalid }
    for m in obj {
        switch m.key {
        case "#meta", "vars", "states", "loop":
        case: return .Invalid
        }
    }
    raw, found := legacy_object_get(obj, "states")
    if !found { return .Missing_States }
    rows, is_array := raw.(Json_Array)
    if !is_array { return .Invalid }
    if len(rows) == 0 { return .Missing_States }
    for row in rows { if _, valid := row.(Json_Object); !valid { return .Invalid } }
    if v, present := legacy_object_get(obj, "vars"); present {
        vars, valid := v.(Json_Array)
        if !valid { return .Invalid }
        for item, i in vars {
            name, is_string := item.(string)
            if !is_string { return .Invalid }
            for previous in vars[:i] { if prev, yes := previous.(string); yes && prev == name { return .Invalid } }
        }
        for row in rows {
            fields := row.(Json_Object)
            for item in vars {
                name := item.(string)
                if name == "#meta" { return .Invalid }
                if _, exists := legacy_object_get(fields, name); !exists { return .Invalid }
            }
            for field in fields {
                if field.key == "#meta" { continue }
                known := false
                for item in vars { if item.(string) == field.key { known = true; break } }
                if !known { return .Invalid }
            }
        }
    }
    if v, present := legacy_object_get(obj, "loop"); present {
        number, valid := v.(Json_Int)
        if !valid { return .Invalid }
        n, fits := to_int(Big_Int(number))
        if !fits || n < 0 || n >= len(rows) { return .Invalid }
    }
    if !legacy_numbers_valid(root) { return .Invalid }
    return .Valid
}

@(private = "file")
legacy_convert :: proc(v: Json_Value, allocator: mem.Allocator) -> (json.Value, bool) {
    switch x in v {
    case Json_Null: return json.Null(nil), true
    case bool: return x, true
    case string: return x, true
    case Json_Int:
        text := string(x)
        if strings.contains_any(text, ".eE") {
            n, _ := strconv.parse_f64(text)
            return n, true
        }
        n, ok := to_i64(Big_Int(text))
        return n, ok
    case Json_Array:
        a: json.Array
        a.allocator = allocator
        if reserve(&a, len(x)) != nil { return nil, false }
        for item in x {
            value, ok := legacy_convert(item, allocator)
            if !ok { return nil, false }
            if _, err := append(&a, value); err != nil { return nil, false }
        }
        return a, true
    case Json_Object:
        o := make(json.Object, allocator=allocator)
        for member in x {
            value, ok := legacy_convert(member.value, allocator)
            if !ok { return nil, false }
            _, slot, inserted, insert_err := map_entry(&o, member.key)
            if insert_err != nil || !inserted { return nil, false }
            slot^ = value
        }
        return o, true
    }
    return nil, false
}

replay :: proc(model: Model($State), state: ^State, path: string) -> bool {
    bytes, err := read_trace_bytes(path, context.allocator)
    if err != nil {
        fmt.eprintln(path, err)
        return false
    }
    defer delete(bytes)
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena, context.allocator, context.allocator)
    defer mem.dynamic_arena_destroy(&arena)
    strict_root, strict_err := json_parse_legacy(bytes, mem.dynamic_arena_allocator(&arena))
    if strict_err != nil { fmt.eprintln(path, strict_err); return false }
    validation := validate_legacy_trace(strict_root)
    if validation != .Valid {
        if validation == .Missing_States { fmt.eprintln(path, "missing states")
        } else { fmt.eprintln(path, "invalid trace") }
        return false
    }
    row_arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&row_arena, context.allocator, context.allocator)
    defer mem.dynamic_arena_destroy(&row_arena)
    root, converted := legacy_convert(strict_root, mem.dynamic_arena_allocator(&row_arena))
    if !converted { fmt.eprintln(path, "cannot prepare trace"); return false }
    obj, valid := root.(Row)
    if !valid { return false }
    rows, ok := obj["states"].(json.Array)
    if !ok || len(rows) == 0 || model.matches == nil {
        fmt.eprintln(path, "missing states or comparator")
        return false
    }
    // Validate row selectors before invoking callbacks; handlers may change during replay.
    for item, index in rows {
        row, is_row := item.(Row)
        if !is_row { fmt.eprintln(path, "invalid row"); return false }
        name, named := row[model.selector].(string)
        if !named || (index == 0) != (name == "init") {
            fmt.eprintln(path, "invalid row selector", index)
            return false
        }
    }
    for item, index in rows {
        row := item.(Row)
        name := row[model.selector].(string)
        dispatch := model.actions[name]
        if dispatch == nil || !dispatch(state, row) || !model.matches(state, row) {
            fmt.eprintln(path, "step", index, "action", name, "expected", row)
            return false
        }
    }
    return true
}
