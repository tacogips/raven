package ir

import "core:odin/ast"

@(private)
Ptr_Release :: struct {
    handle: ^Expr, // lifetime: module owns the evaluated handle local reference
    pointee: Type,
    // lifetime: module owns this one-statement body shared by cleanup copies.
    patch: ^Stmt,
    span: Source_Span,
}

@(private = "file")
ptr_id :: proc(target: Ptr_Target) -> i128 {
    return i128(target.local) + 1
}

@(private)
ptr_handle :: proc(c: ^Ctx, sp: Source_Span, t: Type, local: int) -> ^Expr {
    fields, err := make([]Field_Init, 2, c.m.alloc)
    if err != nil { return refused_expr(c, sp) }
    fields[0] = {"alloc_id", mem_u32(c, sp, i128(local) + 1)}
    fields[1] = {"offset", mem_u32(c, sp, 0)}
    return new_expr(c, sp, t, Struct_Lit{fields = fields})
}

@(private = "file")
ptr_words :: proc(c: ^Ctx, h: ^Expr, sp: Source_Span) -> (id, offset: ^Expr) {
    return new_expr(c, sp, type_int(.U32), Field_Read{h, "alloc_id"}),
           new_expr(c, sp, type_int(.U32), Field_Read{h, "offset"})
}

@(private = "file")
ptr_literal_nil :: proc(h: ^Expr) -> bool {
    literal, ok := h.node.(Struct_Lit)
    if !ok || len(literal.fields) != 2 { return false }
    id, constant := literal.fields[0].value.node.(Int_Lit)
    return constant && id.value == 0
}

@(private)
ptr_compare :: proc(c: ^Ctx, op: Binary_Op, a, b: ^Expr, sp: Source_Span) -> ^Expr {
    if op != .Eq && op != .Ne {
        diag(c, .E_RAW_POINTER, sp, "shared pointers only support equality and inequality")
        return invalid_expr(c, sp)
    }
    if !types_equal(a.type, b.type) {
        diag(c, .E_TYPE_MISMATCH, sp, "comparison needs matching pointer types")
        return invalid_expr(c, sp)
    }
    if c.fn.pointer.may_reuse_address && !ptr_literal_nil(a) && !ptr_literal_nil(b) {
        // A native allocator may give a new object the address of a
        // released one. The handle identity does not recycle that address.
        diag(c, .E_BORROW_ESCAPE, sp, "pointer identity after possible allocator address reuse is outside the verified fragment")
        return invalid_expr(c, sp)
    }
    aid, ao := ptr_words(c, a, sp)
    bid, bo := ptr_words(c, b, sp)
    return mem_bin(c, sp, .And if op == .Eq else .Or, mem_bin(c, sp, op, aid, bid), mem_bin(c, sp, op, ao, bo))
}

@(private = "file")
ptr_check :: proc(c: ^Ctx, out: ^[dynamic]^Stmt, h, test: ^Expr, sp: Source_Span, f: Fault_Kind, obligation: Obligation_Kind) {
    if !is_invalid(h) && !is_invalid(test) {
        c.m.procs[c.fn.pi].has_memory = true
        push_stmt(c, out, sp, Memory_Check{test, f, obligation, h.node.(Local_Ref).id})
    }
}

@(private = "file")
ptr_match :: proc(c: ^Ctx, id: ^Expr, target: Ptr_Target, sp: Source_Span) -> ^Expr {
    return mem_bin(c, sp, .Eq, id, mem_u32(c, sp, ptr_id(target)))
}

@(private = "file")
ptr_bounds :: proc(c: ^Ctx, out: ^[dynamic]^Stmt, h: ^Expr, sp: Source_Span, release: bool) -> ^Expr {
    id, offset := ptr_words(c, h, sp)
    zero := mem_u32(c, sp, 0)
    is_nil := mem_bin(c, sp, .Eq, id, zero)
    if !release {
        ptr_check(c, out, h, mem_bin(c, sp, .Ne, id, zero), sp, .Null_Deref, .Non_Null)
    }
    matches := is_nil if release else mem_bool(c, sp, false)
    pointee := ptr_pointee(c, h.type)
    for target in c.fn.pointer.targets[:c.fn.pointer.target_count] {
        if types_equal(pointee, target.pointee) {
            matches = mem_bin(c, sp, .Or, matches, ptr_match(c, id, target, sp))
        }
    }
    valid := mem_bin(c, sp, .And, mem_bin(c, sp, .Eq, offset, zero), matches)
    ptr_check(c, out, h, valid, sp, .Index_OOB, .Index_In_Bounds)
    return id
}

@(private = "file")
ptr_guard_live :: proc(c: ^Ctx, out: ^[dynamic]^Stmt, h, id: ^Expr, sp: Source_Span, release: bool) {
    check := mem_bin(c, sp, .Eq, id, mem_u32(c, sp, 0)) if release else mem_bool(c, sp, false)
    pointee := ptr_pointee(c, h.type)
    for target in c.fn.pointer.targets[:c.fn.pointer.target_count] {
        if !types_equal(pointee, target.pointee) { continue }
        live := mem_bool(c, sp, true) if target.alive < 0 else mem_ref(c, sp, target.alive)
        check = mem_bin(c, sp, .Or, check, mem_bin(c, sp, .And, ptr_match(c, id, target, sp), live))
    }
    ptr_check(c, out, h, check, sp, .Double_Free if release else .Use_After_Free, .Live_Release if release else .Live_Access)
}

@(private)
ptr_read :: proc(c: ^Ctx, h: ^Expr, sp: Source_Span) -> ^Expr {
    if c.fn.pointer.deferred {
        diag(c, .E_DEFER, sp, "deferred shared pointer cleanup only supports releasing a bound handle")
        return invalid_expr(c, sp)
    }
    out := c.fn.pointer.out // lifetime: the enclosing operand lowerer owns the statement builder
    if out == nil {
        diag(c, .E_UNSUPPORTED_SYNTAX, sp, "a shared pointer access needs a statement evaluation position")
        return invalid_expr(c, sp)
    }
    t := ptr_pointee(c, h.type)
    h0 := hidden_value(c, out, sp, h)
    if is_invalid(h0) { return h0 }
    id := ptr_bounds(c, out, h0, sp, false)
    ptr_guard_live(c, out, h0, id, sp, false)
    value := hidden_value(c, out, sp, zero_value(c, t, sp))
    if is_invalid(value) { return value }
    for target in c.fn.pointer.targets[:c.fn.pointer.target_count] {
        if !types_equal(t, target.pointee) { continue }
        body: [dynamic]^Stmt
        mem_assign(c, &body, sp, value.node.(Local_Ref).id, mem_ref(c, sp, target.local))
        push_stmt(c, out, sp, If_Stmt{ptr_match(c, id, target, sp), body[:], nil})
    }
    c.fn.pointer.effects += 1
    return value
}

@(private = "file")
ptr_path_type :: proc(c: ^Ctx, t: Type, path: []Place_Step) -> Type {
    current := t
    for step in path {
        if current.kind != .Struct || ptr_pointee(c, current).kind != .Invalid {
            return {}
        }
        sd := find_struct(c.m, current.name) // lifetime: module owns the reserved structure table
        if sd == nil { return {} }
        idx := struct_field_index(sd, step.field)
        if idx < 0 { return {} }
        current = sd.fields[idx].type
    }
    return current
}

// Find the closest pointer hop of an lvalue. Earlier hops are read exactly once
// by the expression lowerer. Only by-value fields may follow this last hop.
@(private = "file")
ptr_write_base :: proc(c: ^Ctx, e: ^ast.Expr, path: ^[dynamic]Place_Step) -> ^ast.Expr {
    #partial switch n in ast.unparen_expr(e).derived_expr {
    case ^ast.Deref_Expr:
        if ptr_pointee(c, ptr_expr_type(c, n.expr)).kind != .Invalid { return n.expr }
    case ^ast.Selector_Expr:
        if n.op.kind != .Period { return nil }
        operand := n.expr
        if ptr_pointee(c, ptr_expr_type(c, operand)).kind == .Invalid {
            operand = ptr_write_base(c, n.expr, path)
        }
        if operand != nil {
            unshadowed_package_alias(c, n) // records a proven local shadow for the import audit
            if _, err := append(path, Place_Step{kind = .Field, field = intern(c, n.field.name), span = node_span(c, n)}); err != nil {
                c.m.refused = true
                return nil
            }
        }
        return operand
    }
    return nil
}

@(private)
ptr_write :: proc(c: ^Ctx, n: ^ast.Assign_Stmt, out: ^[dynamic]^Stmt, sp: Source_Span) -> bool {
    path: [dynamic]Place_Step
    operand := ptr_write_base(c, n.lhs[0], &path)
    if operand == nil { return false }
    if c.fn.pointer.deferred {
        diag(c, .E_DEFER, sp, "deferred shared pointer cleanup cannot write through a handle")
        return true
    }
    if n.op.kind != .Eq {
        diag(c, .E_UNSUPPORTED_SYNTAX, sp, "use simple assignment through a shared pointer")
        return true
    }
    h := ptr_operand(c, operand, {}, out, false)
    if is_invalid(h) { return true }
    pointee := ptr_pointee(c, h.type)
    t := ptr_path_type(c, pointee, path[:])
    if t.kind == .Invalid {
        diag(c, .E_UNKNOWN_FIELD, sp, "unknown field in a shared pointer write")
        return true
    }
    h0 := hidden_value(c, out, sp, h)
    if is_invalid(h0) { return true }
    id := ptr_bounds(c, out, h0, node_span(c, n.lhs[0]), false)
    ptr_guard_live(c, out, h0, id, node_span(c, n.lhs[0]), false)
    effects := c.fn.pointer.effects
    v := coerce(c, ptr_operand(c, n.rhs[0], t, out, false), t)
    if is_invalid(v) { return true }
    if effects != c.fn.pointer.effects || !ptr_total(v) {
        diag(c, .E_UNSUPPORTED_SYNTAX, sp, "a guarded write requires a total right-hand side")
        return true
    }
    for target in c.fn.pointer.targets[:c.fn.pointer.target_count] {
        if !types_equal(pointee, target.pointee) { continue }
        place := Place{root = .Local, local = target.local, type = t, path = path[:]}
        body: [dynamic]^Stmt
        push_stmt(c, &body, sp, Assign{place, v})
        push_stmt(c, out, sp, If_Stmt{ptr_match(c, id, target, sp), body[:], nil})
    }
    return true
}

@(private)
ptr_release :: proc(c: ^Ctx, e: ^ast.Expr, out: ^[dynamic]^Stmt, sp: Source_Span) -> bool {
    call, builtin := mem_builtin(c, e)
    if builtin != "free" { return false }
    if len(call.args) != 1 {
        diag(c, .E_HEAP_ALLOC, sp, "release requires one shared pointer and the default allocator")
        return true
    }
    operand := call.args[0]
    if ptr_nil_syntax(operand) { return true }
    if c.fn.pointer.deferred {
        if _, ident := ast.unparen_expr(operand).derived_expr.(^ast.Ident); !ident {
            diag(c, .E_DEFER, sp, "deferred shared release requires a bound local")
            return true
        }
    }
    h := ptr_operand(c, operand, {}, out, false)
    if is_invalid(h) { return true }
    t := ptr_pointee(c, h.type)
    if t.kind == .Invalid {
        diag(c, .E_HEAP_ALLOC, sp, "release requires a shared pointer")
        return true
    }
    h0 := hidden_value(c, out, sp, h)
    if is_invalid(h0) { return true }
    // Copies of cleanup statements preserve Block bodies. Install dispatch into the
    // shared child after all allocation sites and stack address-takings are known.
    body: [dynamic]^Stmt
    if !push_stmt(c, &body, sp, Block{}) || !push_stmt(c, out, sp, Block{body[:]}) { return true }
    // Only a root defer is guaranteed to run after the last allocation site.
    c.fn.pointer.released ||= !c.fn.pointer.deferred || len(c.fn.scopes) > 1
    if _, err := append(&c.fn.pointer.releases, Ptr_Release{h0, t, body[0], sp}); err != nil {
        c.m.refused = true
    }
    return true
}

@(private)
ptr_finish_releases :: proc(c: ^Ctx) {
    for release in c.fn.pointer.releases {
        body: [dynamic]^Stmt
        for target in c.fn.pointer.targets[:c.fn.pointer.target_count] {
            if types_equal(release.pointee, target.pointee) && target.alive < 0 {
                diag(c, .E_BORROW_ESCAPE, release.span, "this pointer type may designate stack storage")
                break
            }
        }
        h, sp := release.handle, release.span
        id := ptr_bounds(c, &body, h, sp, true)
        ptr_guard_live(c, &body, h, id, sp, true)
        for target in c.fn.pointer.targets[:c.fn.pointer.target_count] {
            if !types_equal(release.pointee, target.pointee) || target.alive < 0 { continue }
            clear: [dynamic]^Stmt
            mem_assign(c, &clear, sp, target.alive, mem_bool(c, sp, false))
            push_stmt(c, &body, sp, If_Stmt{ptr_match(c, id, target, sp), clear[:], nil})
        }
        release.patch.node = Block{body[:]}
    }
}
