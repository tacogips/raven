package ir

import "core:fmt"
import "base:runtime"
import "core:odin/ast"

@(private)
resolve_results :: proc(c: ^Ctx, pd: ^Proc_Decl, list: ^ast.Field_List) -> bool {
    if len(list.list) == 0 do return true
    fields: [dynamic]Field_Decl
    names: [dynamic]string
    for field in list.list {
        if field.flags != {} || field.default_value != nil || field.type == nil {
            diag_node(c, .E_UNSUPPORTED_SYNTAX, field, "unsupported result qualifier, initializer or inferred type")
            return false
        }
        t, ok := resolve_type(c, field.type, .Result)
        if !ok do return false
        for i in 0 ..< max(1, len(field.names)) {
            name := ""
            span := node_span(c, field)
            if len(field.names) != 0 {
                nm := field.names[i]
                id, ident := nm.derived_expr.(^ast.Ident)
                if !ident || is_reserved_name(id.name) {
                    diag_node(c, .E_UNSUPPORTED_SYNTAX, nm, "unsupported result name")
                    return false
                }
                name = intern(c, id.name)
                span = node_span(c, nm)
            }
            key := intern(c, fmt.tprintf("r%d", len(fields)))
            if _, err := append(&fields, Field_Decl{key, t, span}); err != nil {
                c.m.rejected = true
                return false
            }
            if _, err := append(&names, name); err != nil {
                c.m.rejected = true
                return false
            }
        }
    }
    pd.has_result = true
    if len(fields) == 1 {
        pd.result = fields[0].type
        if names[0] != "" do pd.result_names = names[:]
        return !c.m.refused
    }
    name := intern(c, fmt.tprintf("RavenResults_%s", pd.name))
    if name in c.by_name || find_struct(c.m, name) != nil {
        diag_node(c, .E_DUPLICATE_DECL, list, "result record '%s' collides with another declaration", name)
        return false
    }
    if _, err := append(&c.m.structs, Struct_Decl{name = name, span = node_span(c, list), fields = fields[:]}); err != nil {
        c.m.rejected = true
        return false
    }
    pd.result_names = names[:]
    pd.result = Type{kind = .Struct, name = name}
    return !c.m.refused
}

@(private)
init_named_results :: proc(c: ^Ctx, pd: ^Proc_Decl, at: ^ast.Node, out: ^[dynamic]^Stmt) -> bool {
    if len(pd.result_names) == 0 do return true
    ids, err := make([]int, len(pd.result_names), context.temp_allocator)
    if err != nil {
        c.m.rejected = true
        return false
    }
    fields: []Field_Decl
    if len(ids) > 1 do fields = find_struct(c.m, pd.result.name).fields
    for name, i in pd.result_names {
        ids[i] = -1
        if name == "" || name == "_" do continue
        t := fields[i].type if fields != nil else pd.result
        init := zero_value(c, t, pd.span)
        if is_invalid(init) do return false
        id, ok := declare_local(c, at, name, t)
        if !ok || !push_stmt(c, out, pd.span, Local_Decl{id, init}) do return false
        ids[i] = id
    }
    c.fn.result_ids = ids
    return true
}

@(private)
lower_result_list :: proc(c: ^Ctx, n: ^ast.Return_Stmt, pd: ^Proc_Decl, out: ^[dynamic]^Stmt, span: Source_Span) {
    count := len(pd.result_names)
    types, err := make([]Type, count, context.temp_allocator)
    if err != nil {
        c.m.rejected = true
        return
    }
    fields: []Field_Decl
    if count > 1 do fields = find_struct(c.m, pd.result.name).fields
    for &t, i in types do t = fields[i].type if fields != nil else pd.result
    values: []^Expr
    if len(n.results) == 0 {
        var_err: runtime.Allocator_Error
        values, var_err = make([]^Expr, count, context.temp_allocator)
        if var_err != nil {
            c.m.rejected = true
            return
        }
        for id, i in c.fn.result_ids {
            if id < 0 {
                diag(c, .E_ARITY, span, "bare return requires a name for every result")
                return
            }
            values[i] = new_expr(c, span, types[i], Local_Ref{id, pd.result_names[i]})
        }
    } else {
        values = lower_tuple_values(c, n.results, types, out, span)
        if values == nil do return
    }
    if count == 1 {
        push_stmt(c, out, span, Return_Stmt{values[0]})
        return
    }
    pack, pack_err := make([]Field_Init, count)
    if pack_err != nil {
        c.m.rejected = true
        return
    }
    for field, i in fields do pack[i] = Field_Init{field.name, values[i]}
    push_stmt(c, out, span, Return_Stmt{new_expr(c, span, pd.result, Struct_Lit{fields = pack})})
}

@(private = "file")
is_blank :: proc(e: ^ast.Expr) -> bool {
    id, ok := ast.unparen_expr(e).derived_expr.(^ast.Ident)
    return ok && id.name == "_"
}

@(private)
lower_grouped_decl :: proc(c: ^Ctx, n: ^ast.Value_Decl, out: ^[dynamic]^Stmt, span: Source_Span) {
    c.m.value_extensions = true
    count := len(n.names)
    types, err := make([]Type, count, context.temp_allocator)
    if err != nil {
        c.m.rejected = true
        return
    }
    if n.type != nil {
        t, ok := resolve_type(c, n.type, .Local)
        if !ok do return
        for &slot in types do slot = t
    }
    values: []^Expr
    if len(n.values) != 0 {
        values = lower_tuple_values(c, n.values, types, out, span)
        if values == nil do return
    }
    for name, i in n.names {
        id, ident := name.derived_expr.(^ast.Ident)
        if !ident {
            diag_node(c, .E_UNSUPPORTED_SYNTAX, name, "unsupported local name")
            return
        }
        if id.name == "_" do continue
        v := values[i] if values != nil else zero_value(c, types[i], span)
        if is_invalid(v) do return
        local, ok := declare_local(c, name, intern(c, id.name), v.type)
        if !ok || !push_stmt(c, out, span, Local_Decl{local, v}) do return
    }
}

@(private)
lower_tuple_assign :: proc(c: ^Ctx, n: ^ast.Assign_Stmt, out: ^[dynamic]^Stmt, span: Source_Span) {
    if n.op.kind != .Eq {
        diag(c, .E_UNSUPPORTED_SYNTAX, span, "only plain parallel assignment is supported")
        return
    }
    places, place_err := make([]Place, len(n.lhs), context.temp_allocator)
    types, type_err := make([]Type, len(n.lhs), context.temp_allocator)
    if place_err != nil || type_err != nil {
        c.m.rejected = true
        return
    }
    for lhs, i in n.lhs {
        if is_blank(lhs) {
            diag_node(c, .E_UNSUPPORTED_SYNTAX, lhs, "discarding a value with `_` in a parallel assignment is not supported")
            return
        }
        if _, is_ptr := ptr_local_ident(c, lhs); is_ptr {
            diag_node(c, .E_BORROW_REBIND, lhs, "a pointer cannot be reassigned")
            return
        }
        p, ok := lower_place(c, lhs)
        if !ok do return
        if p.type.kind == .Slice {
            diag_node(c, .E_SLICE, lhs, "a slice variable cannot be reassigned")
            return
        }
        for j in 0 ..< i {
            if !tuple_places_compatible(c, p, places[j], len(n.rhs) == len(n.lhs)) {
                diag_node(c, .E_ALIAS_OVERLAP, lhs, "parallel assignment targets may overlap")
                return
            }
        }
        places[i], types[i] = p, p.type
    }
    for &place in places {
        if !freeze_place_indexes(c, &place, out, span) do return
    }
    values := lower_tuple_values(c, n.rhs, types, out, span)
    if values == nil do return
    for place, i in places {
        if !push_stmt(c, out, span, Assign{place, values[i]}) do return
    }
}

@(private = "file")
tuple_places_compatible :: proc(c: ^Ctx, a, b: Place, separate_values: bool) -> bool {
    if a.root != b.root || a.local != b.local do return true
    // The borrow checker still checks live aliases. State fields cannot contain
    // slices, so their element stores can use the same ordering as local arrays.
    ordered_elements := false
    if separate_values && len(a.path) > 0 && len(a.path) == len(b.path) &&
       a.path[len(a.path) - 1].kind == .Index && b.path[len(b.path) - 1].kind == .Index {
        if a.root == .State {
            ordered_elements = true
        } else {
            local := c.m.procs[c.fn.pi].locals[a.local]
            ordered_elements = local.type.kind == .Array && !local.is_param && !c.fn.ptrs[a.local]
        }
    }
    dynamic_index := false
    for i in 0 ..< min(len(a.path), len(b.path)) {
        l, r := a.path[i], b.path[i]
        if l.kind != r.kind do return false
        if l.kind == .Field {
            if l.field != r.field do return true
        } else {
            if !is_const_expr(l.index) || !is_const_expr(r.index) {
                if !ordered_elements do return false
                dynamic_index = true
                continue
            }
            lv, lf := eval_const_expr(c.m, l.index, context.temp_allocator)
            rv, rf := eval_const_expr(c.m, r.index, context.temp_allocator)
            if lf.kind != .None || rf.kind != .None do return false
            if lv.i != rv.i do return true
        }
    }
    return dynamic_index
}

@(private = "file")
lower_tuple_values :: proc(c: ^Ctx, args: []^ast.Expr, types: []Type, out: ^[dynamic]^Stmt, span: Source_Span) -> []^Expr {
    values, err := make([]^Expr, len(types), context.temp_allocator)
    if err != nil {
        c.m.rejected = true
        return nil
    }
    if len(args) == 1 && len(types) > 1 {
        result := lower_unpack(c, args[0], len(types), out, span)
        if is_invalid(result) do return nil
        pack := find_struct(c.m, result.type.name)
        for field, i in pack.fields do values[i] = new_expr(c, span, field.type, Field_Read{result, field.name})
    } else if len(args) == len(types) {
        for arg, i in args do values[i] = lower_expr(c, arg, types[i])
    } else {
        diag(c, .E_ARITY, span, "expected %d values, found %d", len(types), len(args))
        return nil
    }
    valid := true
    for &value, i in values {
        if types[i].kind != .Invalid {
            value = coerce(c, value, types[i])
        } else if is_untyped(value) {
            value = coerce(c, value, word_type(c, "int", value.span))
        }
        if is_invalid(value) {
            valid = false
            continue
        }
        if value.type.kind == .Slice {
            diag(c, .E_SLICE, value.span, "parallel assignment cannot capture a slice view")
            valid = false
        }
    }
    if !valid do return nil
    for &value in values {
        // Parallel assignment gives the synthetic bindings the enclosing
        // statement's span. The RHS expressions retain their own spans.
        id, ok := declare_temp(c, out, span, "_par", value.type, value)
        if !ok do return nil
        value = new_expr(c, span, value.type, Local_Ref{id, "_par"})
        if is_invalid(value) do return nil
    }
    return values
}

@(private = "file")
lower_unpack :: proc(c: ^Ctx, source: ^ast.Expr, count: int, out: ^[dynamic]^Stmt, span: Source_Span) -> ^Expr {
    call := ast.unparen_expr(source)
    if ce, entry, update := update_call_of(c, call); update {
        pd := &c.m.procs[entry.proc_index]
        if len(pd.result_names) != count {
            diag(c, .E_ARITY, span, "expected a call returning %d values", count)
            return invalid_expr(c, span)
        }
        prep, ok := lower_update_args(c, ce, entry)
        if !ok do return invalid_expr(c, span)
        caller := &c.m.procs[c.fn.pi]
        id := len(caller.locals)
        if _, err := append(&caller.locals, Local{id, "_results", pd.result, false, false}); err != nil {
            return refused_expr(c, span)
        }
        if !emit_update_call(c, ce, entry, prep, id, out) do return invalid_expr(c, span)
        return new_expr(c, span, pd.result, Local_Ref{id, "_results"})
    }
    saved := c.result_call
    c.result_call = call
    defer c.result_call = saved
    value := lower_expr(c, call, Type{})
    if is_invalid(value) do return value
    if callee, ok := value.node.(Call); ok {
        pd := find_proc(c.m, callee.callee)
        if len(pd.result_names) == count do return capture_value(c, value, out, "_results")
    }
    diag(c, .E_ARITY, span, "expected a call returning %d values", count)
    return invalid_expr(c, span)
}

@(private)
capture_value :: proc(c: ^Ctx, value: ^Expr, out: ^[dynamic]^Stmt, name: string) -> ^Expr {
    id, ok := declare_temp(c, out, value.span, name, value.type, value)
    if !ok do return refused_expr(c, value.span)
    return new_expr(c, value.span, value.type, Local_Ref{id, name})
}
