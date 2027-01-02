package ir

import "core:fmt"
import "core:odin/ast"

@(private)
lower_collection_union :: proc(c: ^Ctx, entry: ^Entry) -> bool {
    source := ast.unparen_expr(entry.vd.values[0]).derived_expr.(^ast.Union_Type)
    if source.poly_params != nil || source.align != nil || len(source.where_clauses) != 0 ||
       (source.kind != .Normal && source.kind != .no_nil) || len(source.variants) < 1 || len(source.variants) > 8 {
        diag_node(c, .E_UNION, source, "a local union needs 1 to 8 scalar alternatives and no layout directives except #no_nil")
        return false
    }
    sp := node_span(c, source)
    fields, err := make([]Field_Decl, len(source.variants) + 1, c.m.alloc)
    if err != nil {
        c.m.refused = true
        return false
    }
    fields[0] = {"tag", type_int(.U8), sp}
    for variant, i in source.variants {
        t, ok := resolve_type(c, variant, .Elem)
        if !ok {
            return false
        }
        if !collection_scalar(t) {
            diag_node(c, .E_UNION, variant, "union alternatives must be bool or fixed-width integers")
            return false
        }
        for j in 1 ..< i + 1 {
            if types_equal(fields[j].type, t) {
                diag_node(c, .E_UNION, variant, "duplicate union alternative")
                return false
            }
        }
        fields[i + 1] = {intern(c, fmt.tprintf("slot%d", i + 1)), t, node_span(c, variant)}
    }
    entry.type = collection_register(c, Collection_Layout{
        kind = .Union, type = Type{kind = .Struct, name = entry.name},
        count = len(source.variants), nilable = source.kind == .Normal,
    }, fields, sp)
    return entry.type.kind != .Invalid
}

@(private)
collection_nil :: proc(e: ^ast.Expr) -> bool {
    if id, ok := ast.unparen_expr(e).derived_expr.(^ast.Ident); ok {
        return id.name == "nil"
    }
    return false
}

@(private)
collection_union_slot :: proc(c: ^Ctx, t, payload: Type) -> int {
    // lifetime: the module owns the declaration and its fields.
    sd := find_struct(c.m, t.name)
    for i in 1 ..< len(sd.fields) {
        if types_equal(sd.fields[i].type, payload) {
            return i
        }
    }
    return -1
}

@(private)
collection_union_value :: proc(c: ^Ctx, t: Type, value: ^Expr, sp: Source_Span) -> ^Expr {
    if value != nil {
        if is_invalid(value) || types_equal(t, value.type) {
            return value
        }
    }
    tag := 0
    if value != nil {
        tag = collection_union_slot(c, t, value.type)
        if tag < 0 {
            diag(c, .E_UNION, value.span, "union assignment requires an exact member type or the same union")
            return invalid_expr(c, sp)
        }
    } else if !collection_layout(c, t).nilable {
        diag(c, .E_UNION, sp, "#no_nil union requires an explicit member initializer")
        return invalid_expr(c, sp)
    }
    // lifetime: the module owns the field table, including across expression allocations.
    fields := find_struct(c.m, t.name).fields
    values, err := make([]Field_Init, len(fields), c.m.alloc)
    if err != nil {
        return refused_expr(c, sp)
    }
    values[0] = {fields[0].name, collection_int(c, .U8, i128(tag), sp)}
    for i in 1 ..< len(fields) {
        values[i] = {fields[i].name, value if i == tag else zero_value(c, fields[i].type, sp)}
    }
    return new_expr(c, sp, t, Struct_Lit{fields = values})
}

@(private)
collection_union_rhs :: proc(c: ^Ctx, target: Type, source: ^ast.Expr, out: ^[dynamic]^Stmt, sp: Source_Span, initializer := false) -> ^Expr {
    if collection_layout(c, target).kind != .Union {
        return collection_operand(c, source, target, out, initializer)
    }
    if source == nil || collection_nil(source) {
        return collection_union_value(c, target, nil, sp)
    }
    return collection_union_value(c, target, collection_operand(c, source, {}, out, initializer), sp)
}

@(private)
collection_assertion :: proc(c: ^Ctx, n: ^ast.Type_Assertion, out: ^[dynamic]^Stmt) -> (value, present: ^Expr) {
    sp := node_span(c, n)
    subject := lower_expr(c, n.expr, {})
    if is_invalid(subject) {
        return subject, subject
    }
    layout := collection_layout(c, subject.type)
    short := collection_is_short_assertion(n)
    if layout.kind != .Union || (short && layout.count != 1) {
        diag(c, .E_UNION, sp, "an assertion needs a local tagged union and an exact member type")
        bad := invalid_expr(c, sp)
        return bad, bad
    }
    slot := 1
    if !short {
        t, ok := resolve_type(c, n.type, .Elem)
        if !ok {
            bad := invalid_expr(c, sp)
            return bad, bad
        }
        slot = collection_union_slot(c, subject.type, t)
        if slot < 0 {
            diag_node(c, .E_UNION, n.type, "assertion type is not a member of %s", subject.type.name)
            bad := invalid_expr(c, sp)
            return bad, bad
        }
    }
    subject = collection_tmp(c, out, subject, sp)
    if is_invalid(subject) {
        return subject, subject
    }
    tag := collection_field(c, subject, 0, sp)
    present = build_binary(c, .Eq, tag, collection_int(c, .U8, i128(slot), sp), sp, {})
    return collection_field(c, subject, slot, sp), present
}

@(private)
lower_collection_switch :: proc(c: ^Ctx, n: ^ast.Type_Switch_Stmt, out: ^[dynamic]^Stmt, sp: Source_Span) {
    if n.tag == nil || n.label != nil || n.partial {
        diag(c, .E_UNION, sp, "a type switch needs an unlabelled, exhaustive union binding")
        return
    }
    tag, tag_ok := n.tag.derived_stmt.(^ast.Assign_Stmt)
    body, body_ok := n.body.derived_stmt.(^ast.Block_Stmt)
    if !tag_ok || !body_ok || len(tag.lhs) != 1 || len(tag.rhs) != 1 || tag.op.kind != .In {
        diag(c, .E_UNION, sp, "type switch syntax must be switch v in u")
        return
    }
    ident, named := tag.lhs[0].derived_expr.(^ast.Ident)
    if !named {
        diag(c, .E_UNION, sp, "type switch needs a single binding")
        return
    }
    subject := lower_expr(c, tag.rhs[0], {})
    if is_invalid(subject) {
        return
    }
    layout := collection_layout(c, subject.type)
    if layout.kind != .Union {
        diag(c, .E_UNION, sp, "type switch requires a tagged union")
        return
    }
    subject = collection_tmp(c, out, subject, sp)
    if is_invalid(subject) {
        return
    }
    cases, err := make([]Switch_Case, len(body.stmts), c.m.alloc)
    if err != nil {
        c.m.refused = true
        return
    }
    seen: [9]bool
    default_seen := false
    for stmt, i in body.stmts {
        clause, ok := stmt.derived_stmt.(^ast.Case_Clause)
        if !ok || len(clause.list) > 1 {
            diag_node(c, .E_UNION, stmt, "type switch supports one alternative per case")
            return
        }
        slot := -1
        case_span := node_span(c, clause)
        if len(clause.list) == 0 {
            if default_seen {
                diag(c, .E_SWITCH_DUPLICATE, case_span, "duplicate default case")
                return
            }
            default_seen = true
        } else {
            if collection_nil(clause.list[0]) {
                if !layout.nilable {
                    diag(c, .E_UNION, case_span, "#no_nil union has no nil case")
                    return
                }
                slot = 0
            } else {
                t, found := resolve_type(c, clause.list[0], .Elem)
                if !found {
                    return
                }
                slot = collection_union_slot(c, subject.type, t)
                if slot < 0 {
                    diag(c, .E_UNION, case_span, "case type is not an alternative of %s", subject.type.name)
                    return
                }
            }
            if seen[slot] {
                diag(c, .E_SWITCH_DUPLICATE, case_span, "duplicate union case")
                return
            }
            seen[slot] = true
        }
        if !push_scope(c) {
            return
        }
        arm: [dynamic]^Stmt
        if ident.name != "_" {
            if slot > 0 {
                init := collection_field(c, subject, slot, case_span)
                if id, declared := declare_local(c, tag.lhs[0], intern(c, ident.name), init.type); declared {
                    push_stmt(c, &arm, case_span, Local_Decl{id, init})
                    collection_protect(c, id, .Union)
                }
            } else {
                // lifetime: the procedure owns the scope table; no IR local exists for this binding.
                scope := &c.fn.scopes[len(c.fn.scopes) - 1]
                name := intern(c, ident.name)
                scope[name] = COLLECTION_HIDDEN_BINDING
                if name not_in scope {
                    c.m.refused = true
                }
            }
        }
        if !push_breakable(c, false) {
            pop_scope(c)
            return
        }
        lower_stmts(c, clause.body, &arm)
        pop(&c.fn.breakables)
        pop_scope(c)
        cases[i] = Switch_Case{span = case_span, is_default = slot < 0, body = arm[:]}
        if slot >= 0 {
            vals, alloc_err := make([]i128, 1, c.m.alloc)
            if alloc_err != nil {
                c.m.refused = true
                return
            }
            vals[0] = i128(slot)
            cases[i].values = vals
        }
    }
    if !default_seen {
        for i in (0 if layout.nilable else 1) ..= layout.count {
            if !seen[i] {
                diag(c, .E_SWITCH_NON_EXHAUSTIVE, sp, "type switch must cover every union tag or have a default")
                return
            }
        }
        cases[len(cases) - 1].is_default = true
        cases[len(cases) - 1].values = nil
    }
    push_stmt(c, out, sp, Switch_Stmt{collection_field(c, subject, 0, sp), cases})
}
