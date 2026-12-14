package show

// Native side of the adversarial harness: prints call results in the format of the probe
// (tests/adversarial/advanced/probe), from runtime type information only.
//
//     if show.on("t1") { r := f(1, 2); show.out("t1", "ret", r) }
//
// Without a command line argument every label runs except `trap_*`; with one, only that label runs
// (the harness runs each `trap_*` label in its own process and expects a non-zero exit status).

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"

on :: proc(label: string) -> bool {
    if len(os.args) > 1 {
        return os.args[1] == label
    }
    return !strings.has_prefix(label, "trap_")
}

// A value the compiler cannot fold (keeps constant evaluation from rejecting a fixture).
dyn :: proc(x: $T) -> T {
    @(static) sink: int
    sink += len(os.args)
    return x
}

out :: proc(label: string, parts: ..any) {
    sb := strings.builder_make()
    strings.write_string(&sb, label)
    for i := 0; i + 1 < len(parts); i += 2 {
        fmt.sbprintf(&sb, " %v=", parts[i])
        write(&sb, parts[i + 1])
    }
    fmt.println(strings.to_string(sb))
}

write :: proc(sb: ^strings.Builder, v: any) {
    ti := runtime.type_info_base(type_info_of(v.id))
    #partial switch info in ti.variant {
    case runtime.Type_Info_Integer:
        fmt.sbprintf(sb, "%d", v)
    case runtime.Type_Info_Boolean:
        strings.write_string(sb, "true" if (^bool)(v.data)^ else "false")
    case runtime.Type_Info_Enum:
        write(sb, any{v.data, info.base.id})
    case runtime.Type_Info_Struct:
        strings.write_string(sb, "{")
        for i in 0 ..< int(info.field_count) {
            if i > 0 {
                strings.write_string(sb, ",")
            }
            write(sb, any{rawptr(uintptr(v.data) + info.offsets[i]), info.types[i].id})
        }
        strings.write_string(sb, "}")
    case runtime.Type_Info_Array:
        strings.write_string(sb, "[")
        for i in 0 ..< info.count {
            if i > 0 {
                strings.write_string(sb, ",")
            }
            write(sb, any{rawptr(uintptr(v.data) + uintptr(i * info.elem_size)), info.elem.id})
        }
        strings.write_string(sb, "]")
    case runtime.Type_Info_Slice:
        raw := (^runtime.Raw_Slice)(v.data)
        strings.write_string(sb, "[")
        for i in 0 ..< raw.len {
            if i > 0 {
                strings.write_string(sb, ",")
            }
            write(sb, any{rawptr(uintptr(raw.data) + uintptr(i * info.elem_size)), info.elem.id})
        }
        strings.write_string(sb, "]")
    case:
        strings.write_string(sb, "?")
    }
}
