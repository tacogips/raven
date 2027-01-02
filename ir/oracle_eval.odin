package ir

@(private)
oracle_value_valid :: proc(m: ^Module, t: Type, value: Value) -> bool {
    if value.kind != t.kind do return false
    #partial switch t.kind {
    case .Bool, .Int, .Enum:
        if len(value.fields) != 0 || len(value.elems) != 0 do return false
        if t.kind == .Bool do return value.i == 0 || value.i == 1
        if t.kind == .Int do return in_range(t.int_kind, value.i)
        ed := find_enum(m, t.name) // lifetime: module owns enum metadata
        if ed == nil do return false
        for member in ed.members {
            if value.i == member.value do return true
        }
        return false
    case .Array:
        if len(value.fields) != 0 || len(value.elems) != t.array_len || value.i != 0 do return false
        for element in value.elems {
            if !oracle_value_valid(m, t.elem^, element) do return false
        }
        return true
    case .Struct:
        sd := find_struct(m, t.name) // lifetime: module owns field metadata
        if sd == nil || len(value.elems) != 0 || len(value.fields) != len(sd.fields) || value.i != 0 do return false
        for field, index in sd.fields {
            if !oracle_value_valid(m, field.type, value.fields[index]) do return false
        }
        return true
    case:
        return false
    }
}

@(private)
oracle_args_valid :: proc(m: ^Module, pd: ^Proc_Decl, args: []Value) -> bool {
    for index in pd.param_count - pd.oracle_arity ..< pd.param_count {
        if !oracle_value_valid(m, pd.locals[index].type, args[index]) do return false
    }
    return true
}
