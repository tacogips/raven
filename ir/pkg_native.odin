package ir

import "core:fmt"
import "core:strings"

@(private)
odin_named_type :: proc(m: ^Module, name: string) -> string {
    if origin, found := m.origins[name]; found && origin.index > 0 {
        return fmt.tprintf("d%d.%s", origin.index, origin.source_name)
    }
    return fmt.tprintf("p.%s", name)
}

// Normalization is lexical. The driver is responsible for importing the same
// root package as the worker, using the relative path supplied by the caller.
@(private)
native_local_path :: proc(base, dependency: string) -> (string, bool) {
    collection := ""
    relative_base := base
    if strings.contains(base, ":") {
        valid: bool
        collection, relative_base, valid = contract_path_parts(base)
        if !valid do return "", false
    }
    parts: [dynamic]string
    for path in ([2]string{relative_base, dependency}) {
        if path == "" {
            if len(parts) == 0 && base == "" {
                return "", false
            }
            continue
        }
        rest := path
        for {
            part, tail, more := split_component(rest, '/')
            if !package_component(part) || (ODIN_OS == .Windows && part != ".." && part != "." && strings.has_suffix(part, ".")) {
                return "", false
            }
            if part == ".." && len(parts) > 0 && parts[len(parts) - 1] != ".." {
                pop(&parts)
            } else if part != "." {
                if len(parts) == max(int) || reserve(&parts, len(parts) + 1) != nil {
                    return "", false
                }
                if n, err := append(&parts, part); err != nil || n != 1 {
                    return "", false
                }
            }
            if !more {
                break
            }
            rest = tail
        }
    }
    if collection != "" && len(parts) > 0 && parts[0] == ".." do return "", false
    if len(parts) == 0 {
        if collection == "" do return ".", true
        label, err := strings.concatenate({collection, ":."})
        return label, err == nil
    }
    length := len(parts) - 1
    for part in parts {
        if len(part) > max(int) - length {
            return "", false
        }
        length += len(part)
    }
    joined, err := strings.join(parts[:], "/")
    if err != nil do return "", false
    if collection != "" {
        joined, err = strings.concatenate({collection, ":", joined})
    }
    return joined, err == nil
}

@(private)
native_register_type :: proc(n: ^Vec_Native, m: ^Module, t: Type) -> bool {
    if origin, found := m.origins[t.nominal]; found {
        if !origin.visible || (origin.index > 0 && !native_register_import(n, origin)) do return false
    }
    #partial switch t.kind {
    case .Array, .Slice:
        return native_register_type(n, m, t.elem^)
    case .Struct, .Enum:
        origin, found := m.origins[t.name]
        if !found || !origin.visible {
            return false // a driver cannot construct the input with an inaccessible type
        }
        if origin.index > 0 && !native_register_import(n, origin) {
            return false
        }
        if t.kind == .Struct {
            sd := find_struct(m, t.name)
            for f in sd.fields {
                if !native_register_type(n, m, f.type) {
                    return false
                }
            }
        }
    }
    return true
}

@(private = "file")
native_register_import :: proc(n: ^Vec_Native, origin: Package_Origin) -> bool {
    for dep in n.dep_imports {
        if dep.index == origin.index {
            return true
        }
    }
    path, ok := origin.directory, true
    if !strings.contains(path, ":") {
        path, ok = native_local_path(n.import_path, path)
    }
    if !ok {
        return false
    }
    start := len(n.dep_paths.buf)
    if len(path) > max(int) - start || len(n.dep_imports) == max(int) ||
       reserve(&n.dep_paths.buf, start + len(path)) != nil ||
       reserve(&n.dep_imports, len(n.dep_imports) + 1) != nil {
        return false
    }
    if count, err := strings.write_string(&n.dep_paths, path); err != nil || count != len(path) {
        return false
    }
    count, err := append(&n.dep_imports, Native_Import{origin.index, start, start + len(path)})
    return err == nil && count == 1
}
