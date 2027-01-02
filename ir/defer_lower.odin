package ir

import "core:odin/ast"

@(private)
Cleanup_Scope :: struct {
    deferred: [dynamic][]^Stmt,
    loop: bool,
    owners: u8,
}

@(private)
lower_defer :: proc(c: ^Ctx, n: ^ast.Defer_Stmt, sp: Source_Span) {
    c.m.procs[c.fn.pi].has_cleanup = true
    was_deferred := c.fn.pointer.deferred
    c.fn.pointer.deferred = true
    defer c.fn.pointer.deferred = was_deferred
    body: [dynamic]^Stmt
    if block, ok := n.stmt.derived_stmt.(^ast.Block_Stmt); ok {
        for s in block.stmts {
            lower_cleanup_stmt(c, s, &body)
        }
    } else {
        lower_cleanup_stmt(c, n.stmt, &body)
    }
    if _, err := append(&c.fn.cleanup[len(c.fn.cleanup)-1].deferred, body[:]); err != nil {
        c.m.rejected = true
    }
}

@(private = "file")
lower_cleanup_stmt :: proc(c: ^Ctx, s: ^ast.Stmt, out: ^[dynamic]^Stmt) {
    sp := node_span(c, s)
    #partial switch n in s.derived_stmt {
    case ^ast.Empty_Stmt:
        return
    case ^ast.Assign_Stmt:
        if len(n.lhs) == 1 && len(n.rhs) == 1 {
            lower_assign(c, n, out, sp)
            return
        }
    case ^ast.Expr_Stmt:
        if ptr_active(c) && ptr_release(c, n.expr, out, sp) { return }
        if lower_mem_call(c, n.expr, out, sp) {
            return
        }
        if ce, entry, ok := update_call_of(c, n.expr); ok {
            callee := c.m.procs[entry.proc_index]
            if callee.kind == .State_Update && !callee.has_result {
                lower_update_call(c, ce, entry, -1, out)
                return
            }
        }
    }
    diag(c, .E_DEFER, sp, "cleanup requires a simple assignment, void state update, release, or resize")
}

@(private)
emit_cleanup :: proc(c: ^Ctx, out: ^[dynamic]^Stmt, through: int) {
    for i := len(c.fn.cleanup)-1; i >= through; i -= 1 {
        emit_scope_cleanup(c, out, i)
    }
}

@(private = "file")
emit_scope_cleanup :: proc(c: ^Ctx, out: ^[dynamic]^Stmt, depth: int) {
    list := c.fn.cleanup[depth].deferred
    for i := len(list)-1; i >= 0; i -= 1 {
        copy_cleanup(c, out, list[i])
    }
    mem_leak_checks(c, out, c.fn.cleanup[depth].owners)
}

@(private = "file")
copy_cleanup :: proc(c: ^Ctx, out: ^[dynamic]^Stmt, body: []^Stmt) {
    for s in body {
        node := s.node
        if branch, ok := node.(If_Stmt); ok {
            yes, no: [dynamic]^Stmt
            copy_cleanup(c, &yes, branch.then_body)
            copy_cleanup(c, &no, branch.else_body)
            node = If_Stmt{branch.cond, yes[:], no[:]}
        }
        if !push_stmt(c, out, s.span, node) {
            return
        }
    }
}

@(private)
finish_scope :: proc(c: ^Ctx, out: ^[dynamic]^Stmt) {
    if c.advanced && !cleanup_sequence_exits(out[:]) {
        emit_scope_cleanup(c, out, len(c.fn.cleanup)-1)
    }
}

@(private = "file")
cleanup_sequence_exits :: proc(body: []^Stmt) -> bool {
    for s in body {
        #partial switch n in s.node {
        case Return_Stmt, Break_Stmt, Continue_Stmt:
            return true
        case Block:
            if cleanup_sequence_exits(n.body) { return true }
        case If_Stmt:
            if cleanup_sequence_exits(n.then_body) && cleanup_sequence_exits(n.else_body) { return true }
        case Switch_Stmt:
            all_exit := len(n.cases) > 0
            for arm in n.cases {
                all_exit = all_exit && cleanup_sequence_exits(arm.body)
            }
            if all_exit { return true }
        }
    }
    return false
}

@(private)
emit_loop_cleanup :: proc(c: ^Ctx, out: ^[dynamic]^Stmt) {
    for i := len(c.fn.cleanup)-1; i >= 0; i -= 1 {
        if c.fn.cleanup[i].loop {
            emit_cleanup(c, out, i)
            return
        }
    }
}

@(private)
cleanup_return :: proc(c: ^Ctx, out: ^[dynamic]^Stmt, sp: Source_Span, value: ^Expr, saved := false) {
    active := false
    for scope in c.fn.cleanup {
        active ||= len(scope.deferred) != 0 || scope.owners != 0
    }
    ret := value
    if active {
        if value != nil && !saved {
            ret = hidden_value(c, out, sp, value)
        }
        emit_cleanup(c, out, 0)
    }
    push_stmt(c, out, sp, Return_Stmt{ret})
}

@(private)
hidden_value :: proc(c: ^Ctx, out: ^[dynamic]^Stmt, sp: Source_Span, value: ^Expr) -> ^Expr {
    pd := &c.m.procs[c.fn.pi] // lifetime: module owns the reserved procedure table
    id := len(pd.locals)
    if _, err := append(&pd.locals, Local{id, "_ret", value.type, false, false}); err != nil {
        return refused_expr(c, sp)
    }
    if !push_stmt(c, out, sp, Local_Decl{id, value}) {
        return refused_expr(c, sp)
    }
    return new_expr(c, sp, value.type, Local_Ref{id, "_ret"})
}

@(private)
check_cleanup_effects :: proc(c: ^Ctx) {
    changed := true
    for changed {
        changed = false
        for &p in c.m.procs {
            if p.calls_cleanup_effect {
                continue
            }
            effect := p.has_memory || p.has_cleanup
            for call in p.callees {
                callee := find_proc(c.m, call.callee) // lifetime: module owns the procedure table
                if callee != nil && callee.calls_cleanup_effect {
                    effect = true
                    break
                }
            }
            p.calls_cleanup_effect = effect
            changed ||= effect
        }
    }
    for &p in c.m.procs {
        if p.has_cleanup && len(p.borrows) != 0 {
            diag(c, .E_DEFER, p.borrows[0].span, "scoped address borrows cannot be combined with defer")
        }
        if p.calls_cleanup_effect {
            for mode in p.param_modes {
                if mode == .Mut_Slice {
                    diag(c, .E_BORROW_ESCAPE, p.span, "procedures that use or call cleanup or owned memory cannot mutate a slice parameter")
                    break
                }
            }
        }
    }
}
