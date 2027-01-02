package ir

import "core:odin/ast"

@(private)
ptr_active :: proc(c: ^Ctx) -> bool {
    return c.fn != nil && c.fn.pointer.active
}

@(private)
ptr_operand :: proc(c: ^Ctx, e: ^ast.Expr, hint: Type, out: ^[dynamic]^Stmt, entire: bool) -> ^Expr {
    prior_out, prior_top := c.fn.pointer.out, c.fn.pointer.top
    c.fn.pointer.out = out
    c.fn.pointer.top = ast.unparen_expr(e) if entire else nil
    defer {
        c.fn.pointer.out = prior_out
        c.fn.pointer.top = prior_top
    }
    return lower_expr(c, e, hint)
}

@(private)
ptr_reject_prelude :: proc(c: ^Ctx, before: int, sp: Source_Span) -> bool {
    if before == c.fn.pointer.effects { return false }
    diag(c, .E_UNSUPPORTED_SYNTAX, sp, "this operand cannot contain a guarded shared pointer access")
    return true
}

@(private)
ptr_total :: proc(e: ^Expr) -> bool {
    #partial switch n in e.node {
    case Struct_Lit:
        for f in n.fields {
            if !ptr_total(f.value) { return false }
        }
        return true
    case Field_Read:
        return ptr_total(n.base)
    case Binary:
        if n.guards != {} || n.mode == .Checked && (n.op == .Add || n.op == .Sub || n.op == .Mul) {
            return false
        }
        return ptr_total(n.left) && ptr_total(n.right)
    case Unary:
        return (n.op != .Neg || n.mode == .Wrap) && ptr_total(n.operand)
    case Cast:
        return ptr_total(n.operand)
    }
    return mem_total(e)
}

@(private)
ptr_expr_type :: proc(c: ^Ctx, e: ^ast.Expr) -> Type {
    #partial switch n in ast.unparen_expr(e).derived_expr {
    case ^ast.Ident:
        if id, found := lookup_local(c.fn, n.name); found && id >= 0 {
            return c.m.procs[c.fn.pi].locals[id].type
        }
        if is_state_ident(c, e) {
            return Type{kind = .Struct, name = c.m.procs[c.fn.pi].state_type}
        }
    case ^ast.Deref_Expr:
        if is_state_ident(c, n.expr) { return ptr_expr_type(c, n.expr) }
        return ptr_pointee(c, ptr_expr_type(c, n.expr))
    case ^ast.Selector_Expr:
        base := ptr_expr_type(c, n.expr)
        if elem := ptr_pointee(c, base); elem.kind != .Invalid { base = elem }
        if base.kind == .Struct {
            sd := find_struct(c.m, base.name) // lifetime: module owns the reserved structure table
            if sd != nil {
                if idx := struct_field_index(sd, n.field.name); idx >= 0 { return sd.fields[idx].type }
            }
        }
    }
    return {}
}

@(private = "file")
ptr_add_target :: proc(c: ^Ctx, local, alive: int, pointee: Type, sp: Source_Span) -> bool {
    fn := c.fn // lifetime: the module owns the root's lowering frame
    if fn.pointer.target_count == len(fn.pointer.targets) || local < 0 || i128(local) >= i128(max(u32)) {
        diag(c, .E_HEAP_ALLOC, sp, "a shared pointer root permits at most %d storage targets", len(fn.pointer.targets))
        return false
    }
    fn.pointer.targets[fn.pointer.target_count] = {pointee, local, alive}
    fn.pointer.target_count += 1
    c.m.procs[fn.pi].has_memory = true
    return true
}

@(private)
ptr_address :: proc(c: ^Ctx, operand: ^ast.Expr, sp: Source_Span) -> ^Expr {
    if !ptr_active(c) { return nil }
    id, ident := ast.unparen_expr(operand).derived_expr.(^ast.Ident)
    if !ident {
        diag(c, .E_RAW_POINTER, sp, "a shared pointer cannot take an interior address")
        return invalid_expr(c, sp)
    }
    root_local, found := c.fn.scopes[0][id.name]
    local, bound := lookup_local(c.fn, id.name)
    if c.fn.pointer.depth != 0 || !found || !bound || local != root_local || local < 0 {
        diag(c, .E_BORROW_ESCAPE, sp, "a shared pointer can only take the address of a root-scope local")
        return invalid_expr(c, sp)
    }
    l := c.m.procs[c.fn.pi].locals[local]
    if l.is_param || c.fn.ptrs[local] || collection_owner_kind(collection_layout(c, l.type).kind) {
        diag(c, .E_BORROW_ESCAPE, sp, "shared pointers cannot address parameter or borrowed storage")
        return invalid_expr(c, sp)
    }
    if !ptr_record_storage(c, l.type) {
        diag(c, .E_RAW_POINTER, sp, "a shared pointer requires a whole scalar or supported record local")
        return invalid_expr(c, sp)
    }
    handle := ptr_handle_type(c, l.type, sp)
    if handle.kind == .Invalid { return invalid_expr(c, sp) }
    for target in c.fn.pointer.targets[:c.fn.pointer.target_count] {
        if target.local == local { return ptr_handle(c, sp, handle, local) }
    }
    if !ptr_add_target(c, local, -1, l.type, sp) { return invalid_expr(c, sp) }
    return ptr_handle(c, sp, handle, local)
}

@(private)
ptr_new :: proc(c: ^Ctx, e: ^ast.Expr, sp: Source_Span) -> ^Expr {
    if !ptr_active(c) { return nil }
    ce, builtin := mem_builtin(c, e)
    if builtin != "new" { return nil }
    fn := c.fn // lifetime: module owns the lowering frame
    if fn.pointer.top != e || fn.pointer.out == nil || len(fn.scopes) != 1 || fn.pointer.depth != 0 ||
       fn.pointer.deferred || len(ce.args) != 1 {
        diag(c, .E_HEAP_ALLOC, sp, "shared new requires a root-scope initializer or assignment and the default allocator")
        return invalid_expr(c, sp)
    }
    if fn.pointer.target_count == len(fn.pointer.targets) {
        diag(c, .E_HEAP_ALLOC, sp, "too many shared pointer storage targets")
        return invalid_expr(c, sp)
    }
    if elem, named := ast.unparen_expr(ce.args[0]).derived_expr.(^ast.Ident); named {
        if _, shadowed := lookup_local(fn, elem.name); shadowed {
            diag(c, .E_RAW_POINTER, sp, "the new argument must name a pointee type")
            return invalid_expr(c, sp)
        }
    }
    t, ok := ptr_type_syntax(c, ce.args[0])
    if !ok { return invalid_expr(c, sp) }
    if !ptr_record_storage(c, t) {
        diag(c, .E_RAW_POINTER, sp, "unsupported shared allocation layout")
        return invalid_expr(c, sp)
    }
    handle := ptr_handle_type(c, t, sp)
    if handle.kind == .Invalid { return invalid_expr(c, sp) }
    // Declare backing locals in the prologue so every deferred release can
    // select a slot allocated later in the source. A site becomes live at new.
    init := &fn.pointer.heap_init // lifetime: the lowering frame owns the prologue builder
    storage := hidden_value(c, init, sp, zero_value(c, t, sp))
    alive := hidden_value(c, init, sp, mem_bool(c, sp, false))
    one := hidden_value(c, init, sp, mem_u32(c, sp, 1))
    if is_invalid(storage) || is_invalid(alive) || is_invalid(one) { return invalid_expr(c, sp) }
    slot, flag, extent := storage.node.(Local_Ref).id, alive.node.(Local_Ref).id, one.node.(Local_Ref).id
    if !ptr_add_target(c, slot, flag, t, sp) { return invalid_expr(c, sp) }
    owner := Mem_Owner{kind = .Pointer, storage = slot, alive = flag, length = extent, capacity = extent, span = sp}
    mem_register_owner(c, owner)
    fn.pointer.may_reuse_address ||= fn.pointer.released
    out := fn.pointer.out // lifetime: enclosing statement owns the builder
    mem_check(c, out, sp, owner, mem_bin(c, sp, .Le, one, mem_u32(c, sp, 1)), .Capacity_Exceeded, .Within_Capacity)
    mem_assign(c, out, sp, flag, mem_bool(c, sp, true))
    fn.pointer.effects += 1
    return ptr_handle(c, sp, handle, slot)
}

@(private)
ptr_finish_root :: proc(c: ^Ctx, body: [dynamic]^Stmt) -> []^Stmt {
    ptr_finish_releases(c)
    prologue := &c.fn.pointer.heap_init // lifetime: the lowering frame owns the prologue builder
    if len(prologue^) == 0 { return body[:] }
    if reserve(prologue, len(prologue^) + len(body)) != nil {
        c.m.refused = true
        return nil
    }
    if count, err := append(prologue, ..body[:]); err != nil || count != len(body) {
        c.m.refused = true
        return nil
    }
    return prologue^[:]
}
