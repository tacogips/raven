package ir

import "core:fmt"
import "core:odin/ast"

// Bound the size of the expanded scalar tree before allocating IR nodes.
// An empty aggregate costs one identity leaf.
@(private = "file")
VALUE_EQ_LIMIT :: 4096

@(private = "file")
Equality_Size :: enum { Fits, Unsupported, Too_Large }

@(private = "file")
equality_size :: proc(c: ^Ctx, t: Type, budget: int) -> (int, Equality_Size) {
    if collection_layout(c, t).kind != .None do return 0, .Unsupported
    size := 1
    #partial switch t.kind {
    case .Bool, .Int, .Enum:
    case .Array:
        if t.elem == nil || t.array_len < 1 do return 0, .Unsupported
        each, status := equality_size(c, t.elem^, budget / t.array_len)
        if status != .Fits do return 0, status
        size = t.array_len * each
    case .Struct:
        sd := find_struct(c.m, t.name)
        if sd == nil do return 0, .Unsupported
        size = 0
        for field in sd.fields {
            count, status := equality_size(c, field.type, budget - size)
            if status != .Fits do return 0, status
            size += count
        }
        size = max(size, 1)
    case:
        return 0, .Unsupported
    }
    if size > budget do return 0, .Too_Large
    return size, .Fits
}

@(private = "file")
equality_join :: proc(c: ^Ctx, op: Binary_Op, left, right: ^Expr, sp: Source_Span) -> ^Expr {
    return new_expr(c, sp, type_bool(), Binary{op = .And if op == .Eq else .Or, left = left, right = right})
}

@(private = "file")
equality_tree :: proc(c: ^Ctx, op: Binary_Op, left, right: ^Expr, sp: Source_Span) -> ^Expr {
    if c.m.refused do return invalid_expr(c, sp)
    t := left.type
    #partial switch t.kind {
    case .Struct:
        // lifetime: lowering does not grow the module's struct array while projecting fields.
        sd := find_struct(c.m, t.name)
        return equality_range(c, op, left, right, sd.fields, 0, len(sd.fields), sp)
    case .Array:
        return equality_range(c, op, left, right, nil, 0, t.array_len, sp)
    case:
        return new_expr(c, sp, type_bool(), Binary{op = op, left = left, right = right})
    }
}

@(private = "file")
equality_range :: proc(c: ^Ctx, op: Binary_Op, left, right: ^Expr, fields: []Field_Decl, start, end: int, sp: Source_Span) -> ^Expr {
    count := end - start
    if c.m.refused do return invalid_expr(c, sp)
    if count == 0 do return new_expr(c, sp, type_bool(), Bool_Lit{op == .Eq})
    if count > 1 {
        mid := start + count / 2
        a := equality_range(c, op, left, right, fields, start, mid, sp)
        b := equality_range(c, op, left, right, fields, mid, end, sp)
        return equality_join(c, op, a, b, sp)
    }
    a, b: ^Expr
    if left.type.kind == .Struct {
        field := fields[start]
        a = new_expr(c, sp, field.type, Field_Read{left, field.name})
        b = new_expr(c, sp, field.type, Field_Read{right, field.name})
    } else {
        idx := new_expr(c, sp, type_int(.U32), Int_Lit{i128(start)})
        a = new_expr(c, sp, left.type.elem^, Index_Read{left, idx, {.Index_Bounds}})
        b = new_expr(c, sp, right.type.elem^, Index_Read{right, idx, {.Index_Bounds}})
    }
    return equality_tree(c, op, a, b, sp)
}

// Whole stored collections are normally refused before expression typing.
@(private)
is_bounded_equality_operand :: proc(c: ^Ctx, operand: ^ast.Expr) -> bool {
    if c.fn == nil do return false
    id, named := ast.unparen_expr(operand).derived_expr.(^ast.Ident)
    if !named do return false
    local, found := lookup_local(c.fn, id.name)
    if !found || local < 0 do return false
    layout := collection_layout(c, c.m.procs[c.fn.pi].locals[local].type)
    return layout.kind != .None && layout.kind != .Bytes
}

@(private)
lower_value_equality :: proc(c: ^Ctx, op: Binary_Op, left, right: ^Expr, sp: Source_Span) -> ^Expr {
    t := left.type
    _, status := equality_size(c, t, VALUE_EQ_LIMIT)
    switch status {
    case .Unsupported:
        diag(c, .E_TYPE_MISMATCH, sp, "%s contains a type that does not support value equality", type_string(t))
        return invalid_expr(c, sp)
    case .Too_Large:
        diag(c, .E_UNSUPPORTED_SYNTAX, sp, "value equality exceeds the %d-leaf expansion limit", VALUE_EQ_LIMIT)
        return invalid_expr(c, sp)
    case .Fits:
    }
    c.m.value_extensions = true
    if _, l := left.node.(Local_Ref); l {
        if _, r := right.node.(Local_Ref); r do return equality_tree(c, op, left, right, sp)
    }

    // A pure by-value call evaluates both operands at this expression site.
    // lifetime: all stored nodes and helper data are owned by the module arena.
    name := intern(c, fmt.aprintf("RvnValueEq%d", len(c.equality_helpers), allocator = c.m.alloc))
    helper := Proc_Decl{name = name, span = sp, kind = .Pure, mode = mode_now(c),
        param_count = 2, has_result = true, result = type_bool(), valid = true}
    if n, err := append(&helper.locals, Local{0, "lhs", t, true, false}, Local{1, "rhs", t, true, false}); n != 2 || err != nil {
        c.m.refused = true
        return invalid_expr(c, sp)
    }
    if n, err := append(&helper.param_modes, Param_Mode.Value, Param_Mode.Value); n != 2 || err != nil {
        c.m.refused = true
        return invalid_expr(c, sp)
    }
    lhs := new_expr(c, sp, t, Local_Ref{0, "lhs"})
    rhs := new_expr(c, sp, t, Local_Ref{1, "rhs"})
    tree := equality_tree(c, op, lhs, rhs, sp)
    body: [dynamic]^Stmt
    if c.m.refused || !push_stmt(c, &body, sp, Return_Stmt{tree}) {
        c.m.refused = true
        return invalid_expr(c, sp)
    }
    helper.body = body[:]
    if n, err := append(&c.equality_helpers, helper); n != 1 || err != nil {
        c.m.refused = true
        return invalid_expr(c, sp)
    }
    args, err := make([]^Expr, 2, c.m.alloc)
    if err != nil {
        c.m.refused = true
        return invalid_expr(c, sp)
    }
    args[0], args[1] = left, right
    record_callee(c, name, sp)
    return new_expr(c, sp, type_bool(), Call{name, args})
}

@(private)
lower_switch_init :: proc(c: ^Ctx, n: ^ast.Switch_Stmt, out: ^[dynamic]^Stmt, sp: Source_Span) {
    local, ok := n.init.derived_stmt.(^ast.Value_Decl)
    if !ok || !local.is_mutable || len(local.names) != 1 || len(local.values) != 1 {
        diag_node(c, .E_UNSUPPORTED_SYNTAX, n.init, "switch initializer must bind one initialized local")
        return
    }
    c.m.value_extensions = true
    if !push_scope(c) do return
    defer pop_scope(c)
    // lifetime: the module arena owns nested statements, and this call owns the AST copy.
    nested: [dynamic]^Stmt
    lower_local_decl(c, local, &nested, node_span(c, local))
    subject := n^
    subject.init = nil
    lower_switch(c, &subject, &nested, sp)
    finish_scope(c, &nested)
    push_stmt(c, out, sp, Block{nested[:]})
}

@(private = "file")
Guarded_Case :: struct {
    span: Source_Span,
    cond: ^Expr,
    body: []^Stmt,
}

@(private)
lower_tagless_switch :: proc(c: ^Ctx, n: ^ast.Switch_Stmt, out: ^[dynamic]^Stmt, sp: Source_Span) {
    c.m.value_extensions = true
    body, ok := n.body.derived_stmt.(^ast.Block_Stmt)
    if !ok {
        diag(c, .E_UNSUPPORTED_SYNTAX, sp, "unsupported switch body")
        return
    }
    // lifetime: the module arena owns the conditions and statement arrays.
    cases: [dynamic]Guarded_Case
    fallback: []^Stmt
    has_default := false
    for st in body.stmts {
        clause, found := st.derived_stmt.(^ast.Case_Clause)
        if !found {
            diag_node(c, .E_UNSUPPORTED_SYNTAX, st, "unexpected statement in switch body")
            return
        }
        cond: ^Expr
        for test in clause.list {
            value := lower_expr(c, test, type_bool())
            if is_invalid(value) do return
            if value.type.kind != .Bool {
                diag(c, .E_TYPE_MISMATCH, value.span, "tagless switch case requires bool")
                return
            }
            cond = value if cond == nil else new_expr(c, value.span, type_bool(), Binary{op = .Or, left = cond, right = value})
        }
        lowered: [dynamic]^Stmt
        if !lower_breakable(c, clause.body, &lowered, false) do return
        if cond == nil {
            if has_default {
                diag_node(c, .E_SWITCH_DUPLICATE, clause, "duplicate default case")
                return
            }
            fallback, has_default = lowered[:], true
        } else if count, err := append(&cases, Guarded_Case{node_span(c, clause), cond, lowered[:]}); count != 1 || err != nil {
            c.m.refused = true
            return
        }
    }
    for i := len(cases); i > 0; i -= 1 {
        arm := cases[i - 1]
        branch: [dynamic]^Stmt
        if !push_stmt(c, &branch, arm.span, If_Stmt{arm.cond, arm.body, fallback}) do return
        fallback = branch[:]
    }
    push_stmt(c, out, sp, Block{fallback})
}
