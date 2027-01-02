package ir

import "core:odin/ast"

@(private)
schedule_fields :: [8]string{"x", "a", "l0", "l1", "m0", "m1", "ok0", "ok1"}

@(private = "file")
parse_thread_name :: proc(name: string) -> (tid, pc: u8, op: Thread_Op, mutex: u8) {
    if len(name) < 6 || name[0] != 't' || name[1] < '0' || name[1] > '1' ||
       name[2] != '_' || name[3] < '0' || name[3] > '7' || name[4] != '_' {
        return
    }
    tid, pc = name[1] - '0', name[3] - '0'
    switch name[5:] {
    case "lock0", "lock1":
        op, mutex = .Lock, name[len(name)-1] - '0'
    case "unlock0", "unlock1":
        op, mutex = .Unlock, name[len(name)-1] - '0'
    case "read": op = .Read
    case "write_add": op = .Write_Add
    case "atomic_load": op = .Atomic_Load
    case "atomic_store": op = .Atomic_Store
    case "atomic_add": op = .Atomic_Add
    case "atomic_compare_exchange": op = .Atomic_Compare_Exchange
    case "idle": op = .Idle
    }
    return
}

// Check the syntax before the ordinary lowering can rewrite assignments or erase statements.
// lifetime: the syntax arena owns source nodes and entries through lowering.
@(private = "file")
thread_expr_syntax :: proc(e: ^ast.Expr, state: string, allow_binary: bool) -> bool {
    expr := ast.unparen_expr(e)
    #partial switch n in expr.derived_expr {
    case ^ast.Selector_Expr:
        root, ok := ast.unparen_expr(n.expr).derived_expr.(^ast.Ident)
        return ok && root.name == state && n.op.kind == .Period
    case ^ast.Basic_Lit:
        return n.tok.kind == .Integer
    case ^ast.Binary_Expr:
        return allow_binary && (n.op.kind == .Add || n.op.kind == .Cmp_Eq) &&
            thread_expr_syntax(n.left, state, false) && thread_expr_syntax(n.right, state, false)
    }
    return false
}

@(private = "file")
thread_stmt_syntax :: proc(stmt: ^ast.Stmt, state: string, allow_if: bool) -> bool {
    #partial switch n in stmt.derived_stmt {
    case ^ast.Assign_Stmt:
        return n.op.kind == .Eq && len(n.lhs) == 1 && len(n.rhs) == 1 &&
            thread_expr_syntax(n.lhs[0], state, false) && thread_expr_syntax(n.rhs[0], state, true)
    case ^ast.If_Stmt:
        if !allow_if || n.label != nil || n.init != nil || n.else_stmt != nil ||
           !thread_expr_syntax(n.cond, state, false) {
            return false
        }
        block, ok := n.body.derived_stmt.(^ast.Block_Stmt)
        return ok && block.label == nil && !block.uses_do && len(block.stmts) == 1 &&
            thread_stmt_syntax(block.stmts[0], state, false)
    }
    return false
}

@(private = "file")
thread_struct_syntax :: proc(n: ^ast.Struct_Type) -> bool {
    if n.fields == nil || n.poly_params != nil || n.align != nil || n.min_field_align != nil || n.max_field_align != nil ||
       len(n.where_clauses) != 0 || n.is_packed || n.is_raw_union ||
       n.is_no_copy || n.is_all_or_none || n.is_simple {
        return false
    }
    for f in n.fields.list {
        if f.type == nil {
            return false
        }
        t, ok := f.type.derived_expr.(^ast.Ident)
        if !ok || (t.name != "u8" && t.name != "bool") || f.default_value != nil ||
           f.flags != {} || f.tag.text != "" {
            return false
        }
    }
    return true
}

@(private)
check_thread_sources :: proc(c: ^Ctx) {
    if !c.has_threads || !module_ok(c.m) {
        return
    }
    for e in c.entries {
        if c.has_import || c.m.linked {
            diag_node(c, .E_UNSUPPORTED_SYNTAX, e.vd, "raven_thread packages cannot import other packages")
            return
        }
        if e.kind == .Struct && e.name == "State" && !e.thread {
            n := ast.unparen_expr(e.vd.values[0]).derived_expr.(^ast.Struct_Type)
            if !thread_struct_syntax(n) {
                diag_node(c, .E_UNSUPPORTED_SYNTAX, e.vd, "raven_thread State must use plain u8 and bool fields")
            }
            continue
        }
        if e.kind != .Proc || !e.thread {
            diag_node(c, .E_UNSUPPORTED_SYNTAX, e.vd, "raven_thread packages contain only State and marked worker steps")
            continue
        }
        _, _, op, _ := parse_thread_name(e.name)
        if op == .Invalid {
            diag_node(c, .E_UNSUPPORTED_SYNTAX, e.vd, "invalid raven_thread name: expected tI_P_OP with worker 0..1 and PC 0..7")
            continue
        }
        p := ast.unparen_expr(e.vd.values[0]).derived_expr.(^ast.Proc_Lit)
        if p.body == nil || p.type.params == nil || len(p.type.params.list) != 1 {
            diag_node(c, .E_UNSUPPORTED_SYNTAX, e.vd, "raven_thread requires exactly one ^State parameter and a body")
            continue
        }
        param := p.type.params.list[0]
        if len(param.names) != 1 || param.flags != {} || param.default_value != nil {
            diag_node(c, .E_UNSUPPORTED_SYNTAX, e.vd, "raven_thread requires one plain named ^State parameter")
            continue
        }
        id, named := param.names[0].derived_expr.(^ast.Ident)
        body, block := p.body.derived_stmt.(^ast.Block_Stmt)
        if !named || !block || body.label != nil || body.uses_do {
            diag_node(c, .E_UNSUPPORTED_SYNTAX, e.vd, "raven_thread requires an unlabelled block and a named State parameter")
            continue
        }
        for stmt in body.stmts {
            if !thread_stmt_syntax(stmt, id.name, op == .Atomic_Compare_Exchange) {
                diag_node(c, .E_UNSUPPORTED_SYNTAX, stmt, "unsupported statement in raven_thread worker %s", e.name)
            }
        }
    }
}

@(private = "file")
thread_read :: proc(e: ^Expr, field: string) -> bool {
    r, ok := e.node.(Field_Read)
    if !ok || r.field != field {
        return false
    }
    _, is_state := r.base.node.(State_Read)
    return is_state
}

// lifetime: the module arena owns the returned expression for as long as the statement.
@(private = "file")
thread_assign :: proc(stmt: ^Stmt, field: string) -> ^Expr {
    a, ok := stmt.node.(Assign)
    if !ok || a.target.root != .State || len(a.target.path) != 1 ||
       a.target.path[0].kind != .Field || a.target.path[0].field != field {
        return nil
    }
    return a.value
}

@(private = "file")
thread_u8_literal :: proc(e: ^Expr, expected: i128 = -1) -> bool {
    if e == nil || !types_equal(e.type, type_int(.U8)) {
        return false
    }
    n, ok := e.node.(Int_Lit)
    return ok && n.value >= 0 && n.value <= 255 && (expected < 0 || n.value == expected)
}

@(private = "file")
thread_copy :: proc(stmt: ^Stmt, dest, source: string) -> bool {
    e := thread_assign(stmt, dest)
    return e != nil && thread_read(e, source)
}

@(private = "file")
thread_binary :: proc(stmt: ^Stmt, dest, source: string, op: Binary_Op) -> bool {
    e := thread_assign(stmt, dest)
    if e == nil {
        return false
    }
    n, ok := e.node.(Binary)
    return ok && n.op == op && (op != .Add || n.mode == .Wrap) &&
        thread_read(n.left, source) && thread_u8_literal(n.right)
}

@(private = "file")
thread_body_matches :: proc(p: ^Proc_Decl, step: Thread_Step, tid: u8) -> bool {
    fields := schedule_fields
    local, success := fields[2+tid], fields[6+tid]
    mutex := fields[4+step.mutex]
    b := p.body
    switch step.op {
    case .Invalid: return false
    case .Idle: return len(b) == 0
    case .Lock, .Unlock:
        return len(b) == 1 && thread_u8_literal(thread_assign(b[0], mutex), i128(tid+1) if step.op == .Lock else 0)
    case .Read: return len(b) == 1 && thread_copy(b[0], local, "x")
    case .Write_Add:
        return p.mode == .Wrap && len(b) == 1 && thread_binary(b[0], "x", local, .Add)
    case .Atomic_Load: return len(b) == 1 && thread_copy(b[0], local, "a")
    case .Atomic_Store: return len(b) == 1 && thread_u8_literal(thread_assign(b[0], "a"))
    case .Atomic_Add:
        return p.mode == .Wrap && len(b) == 2 && thread_copy(b[0], local, "a") && thread_binary(b[1], "a", "a", .Add)
    case .Atomic_Compare_Exchange:
        if len(b) != 3 || !thread_copy(b[0], local, "a") || !thread_binary(b[1], success, local, .Eq) {
            return false
        }
        branch, ok := b[2].node.(If_Stmt)
        return ok && thread_read(branch.cond, success) && len(branch.else_body) == 0 &&
            len(branch.then_body) == 1 && thread_u8_literal(thread_assign(branch.then_body[0], "a"))
    }
    return false
}

@(private)
lower_schedule :: proc(c: ^Ctx) {
    if !c.has_threads || !module_ok(c.m) {
        return
    }
    m := c.m
    // lifetime: the module arena owns the lowered declarations.
    first: Source_Span
    if len(m.procs) != 0 {
        first = m.procs[0].span
    }
    if len(m.structs) != 1 || m.structs[0].name != "State" || len(m.structs[0].fields) != len(schedule_fields) {
        diag(c, .E_UNSUPPORTED_SYNTAX, first, "raven_thread requires State with fields x, a, l0, l1, m0, m1, ok0, ok1")
        return
    }
    fields := schedule_fields
    for f, i in m.structs[0].fields {
        wanted := type_int(.U8) if i < 6 else type_bool()
        if f.name != fields[i] || !types_equal(f.type, wanted) {
            diag(c, .E_UNSUPPORTED_SYNTAX, f.span, "raven_thread State field %d must be %s: %s", i, fields[i], type_string(wanted))
            return
        }
    }
    schedule: Schedule
    for &p, index in m.procs {
        tid, pc, op, mutex := parse_thread_name(p.name)
        step := Thread_Step{index, op, mutex}
        if p.kind != .State_Update || p.state_type != "State" || len(p.locals) != 0 || p.has_result ||
           len(p.callees) != 0 || len(p.borrows) != 0 || !thread_body_matches(&p, step, tid) {
            diag(c, .E_UNSUPPORTED_SYNTAX, p.span, "raven_thread worker %s does not match the signature or body of %v", p.name, op)
            return
        }
        if schedule.steps[tid][pc].op != .Invalid {
            diag(c, .E_UNSUPPORTED_SYNTAX, p.span, "raven_thread worker %d has duplicate PC %d", tid, pc)
            return
        }
        schedule.steps[tid][pc] = step
        schedule.count[tid] = max(schedule.count[tid], pc+1)
    }
    for count, tid in schedule.count {
        if count == 0 {
            diag(c, .E_UNSUPPORTED_SYNTAX, first, "raven_thread worker %d has no steps", tid)
            return
        }
        held: [2]bool
        for pc in 0..<count {
            step := schedule.steps[tid][pc]
            if step.op == .Invalid {
                diag(c, .E_UNSUPPORTED_SYNTAX, first, "raven_thread worker %d is missing PC %d", tid, pc)
                return
            }
            p := m.procs[step.proc_index]
            if step.op == .Lock || step.op == .Unlock {
                acquire := step.op == .Lock
                if held[step.mutex] == acquire {
                    diag(c, .E_UNSUPPORTED_SYNTAX, p.span, "raven_thread worker %d: %s", tid,
                        "double lock" if acquire else "unlock without ownership")
                    return
                }
                held[step.mutex] = acquire
            }
        }
        if held[0] || held[1] {
            last := schedule.steps[tid][count-1]
            diag(c, .E_UNSUPPORTED_SYNTAX, m.procs[last.proc_index].span, "raven_thread worker %d exits holding a mutex", tid)
            return
        }
    }
    schedule.present = true
    m.schedule = schedule
}
