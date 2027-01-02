package ir

import "core:odin/ast"

@(private)
lower_if :: proc(c: ^Ctx, n: ^ast.If_Stmt, out: ^[dynamic]^Stmt, sp: Source_Span) {
    // lifetime: nested and out borrow storage owned by the module arena.
    if n.label != nil || (n.init != nil && !c.advanced) {
        diag(c, .E_UNSUPPORTED_SYNTAX, sp, "if with an init statement or label is not supported")
        return
    }
    if n.init == nil {
        lower_if_body(c, n, out, sp)
        return
    }
    c.m.value_extensions = true
    if !push_scope(c) do return
    defer pop_scope(c)
    nested: [dynamic]^Stmt
    lower_stmt(c, n.init, &nested)
    lower_if_body(c, n, &nested, sp)
    push_stmt(c, out, sp, Block{nested[:]})
}

@(private = "file")
lower_if_body :: proc(c: ^Ctx, n: ^ast.If_Stmt, out: ^[dynamic]^Stmt, sp: Source_Span) {
    if c.advanced && lower_if_stateful_cond(c, n, out, sp) do return
    cond := ptr_operand(c, n.cond, type_bool(), out, false) if ptr_active(c) else lower_expr(c, n.cond, type_bool())
    if !is_invalid(cond) && cond.type.kind != .Bool {
        diag(c, .E_TYPE_MISMATCH, cond.span, "an `if` condition must be bool, found %s", type_string(cond.type))
    }
    then_body := lower_scoped(c, n.body)
    else_body: []^Stmt
    if n.else_stmt != nil do else_body = lower_scoped(c, n.else_stmt)
    if !is_invalid(cond) do push_stmt(c, out, sp, If_Stmt{cond, then_body, else_body})
}

@(private)
lower_select :: proc(c: ^Ctx, n: ^ast.Ternary_If_Expr, hint: Type, sp: Source_Span) -> ^Expr {
    cond := lower_expr(c, n.cond, type_bool())
    yes := lower_expr(c, n.x, hint)
    no := lower_expr(c, n.y, typed_or(yes.type, hint))
    if is_invalid(cond) || is_invalid(yes) || is_invalid(no) do return invalid_expr(c, sp)
    if cond.type.kind != .Bool {
        diag(c, .E_TYPE_MISMATCH, cond.span, "a conditional expression needs a bool test")
        return invalid_expr(c, sp)
    }
    t := typed_or(yes.type, typed_or(no.type, hint))
    if t.kind == .Invalid do t = word_type(c, "int", sp)
    if t.kind == .Slice {
        diag(c, .E_SLICE, sp, "a conditional expression cannot select a borrowed slice")
        return invalid_expr(c, sp)
    }
    yes, no = coerce(c, yes, t), coerce(c, no, t)
    if is_invalid(yes) || is_invalid(no) do return invalid_expr(c, sp)
    return new_expr(c, sp, t, Select_Expr{cond, yes, no})
}
