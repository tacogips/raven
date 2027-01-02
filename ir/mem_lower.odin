package ir

import "core:odin/ast"

@(private)
mem_builtin :: proc(c: ^Ctx, e: ^ast.Expr) -> (call: ^ast.Call_Expr, name: string) {
    if e == nil || !c.advanced || c.fn == nil {
        return
    }
    ce, ok := ast.unparen_expr(e).derived_expr.(^ast.Call_Expr)
    if !ok || ce.ellipsis.text != "" {
        return
    }
    id, direct := ast.unparen_expr(ce.expr).derived_expr.(^ast.Ident)
    if !direct || id.name in c.by_name {
        return
    }
    if _, shadow := lookup_local(c.fn, id.name); shadow {
        return
    }
    return ce, id.name
}

@(private)
mem_owner_id :: proc(fn: ^Fn, id: int) -> (owner: Mem_Owner, ok: bool) {
    for slot in fn.owners[:fn.owner_count] {
        if slot.storage == id {
            return slot, true
        }
    }
    return
}

@(private = "file")
mem_owner_expr :: proc(c: ^Ctx, e: ^ast.Expr) -> (owner: Mem_Owner, ok: bool) {
    if c.fn != nil && e != nil {
        if id, ident := ast.unparen_expr(e).derived_expr.(^ast.Ident); ident {
            if local, found := lookup_local(c.fn, id.name); found {
                return mem_owner_id(c.fn, local)
            }
        }
    }
    return
}

@(private = "file")
mem_elem :: proc(c: ^Ctx, e: ^ast.Expr) -> Type {
    if e != nil {
        if id, ok := ast.unparen_expr(e).derived_expr.(^ast.Ident); ok && id.name not_in c.by_name {
            if _, shadow := lookup_local(c.fn, id.name); !shadow {
                if id.name == "bool" {
                    return type_bool()
                }
                if k, fixed := int_kind_from_name(id.name); fixed {
                    return type_int(k)
                }
            }
        }
    }
    return {}
}

@(private = "file")
mem_container :: proc(e: ^ast.Expr) -> (elem: ^ast.Expr, kind: Mem_Kind) {
    #partial switch n in ast.unparen_expr(e).derived_expr {
    case ^ast.Array_Type:
        if n.len == nil && n.tag == nil {
            return n.elem, .Slice
        }
    case ^ast.Dynamic_Array_Type:
        if n.tag == nil {
            return n.elem, .Dynamic
        }
    }
    return
}

@(private)
mem_u32 :: proc(c: ^Ctx, sp: Source_Span, v: i128) -> ^Expr {
    return new_expr(c, sp, type_int(.U32), Int_Lit{v})
}

@(private)
mem_bool :: proc(c: ^Ctx, sp: Source_Span, v: bool) -> ^Expr {
    return new_expr(c, sp, type_bool(), Bool_Lit{v})
}

@(private)
mem_ref :: proc(c: ^Ctx, sp: Source_Span, id: int) -> ^Expr {
    local := c.m.procs[c.fn.pi].locals[id]
    return new_expr(c, sp, local.type, Local_Ref{id, local.name})
}

@(private)
mem_bin :: proc(c: ^Ctx, sp: Source_Span, op: Binary_Op, a, b: ^Expr) -> ^Expr {
    return new_expr(c, sp, type_bool(), Binary{op = op, left = a, right = b})
}

@(private)
mem_check :: proc(c: ^Ctx, out: ^[dynamic]^Stmt, sp: Source_Span, owner: Mem_Owner, condition: ^Expr,
                  fault: Fault_Kind, obligation: Obligation_Kind) -> bool {
    return push_stmt(c, out, sp, Memory_Check{condition, fault, obligation, owner.storage})
}

// Restrict separately evaluated operands to total expressions with no calls or storage accesses.
@(private)
mem_total :: proc(e: ^Expr) -> bool {
    #partial switch n in e.node {
    case Int_Lit, Bool_Lit, Local_Ref, State_Read, Const_Ref, Enum_Lit:
        return true
    case Cast:
        return mem_total(n.operand)
    case Field_Read:
        return mem_total(n.base)
    case Unary:
        return (n.op != .Neg || n.mode == .Wrap) && mem_total(n.operand)
    case Binary:
        return n.guards == {} && mem_total(n.left) && mem_total(n.right)
    }
    return false
}

@(private = "file")
mem_size :: proc(c: ^Ctx, e: ^ast.Expr, sp: Source_Span) -> ^Expr {
    size := lower_expr(c, e, Type{})
    if is_invalid(size) {
        return size
    }
    if is_untyped(size) && 0 <= untyped_value(size) && untyped_value(size) <= i128(max(u32)) {
        return coerce(c, size, type_int(.U32))
    }
    if size.type.kind == .Int && mem_size_kind(size.type.int_kind) && mem_total(size) {
        if size.type.int_kind == .U32 {
            return size
        }
        return new_expr(c, sp, type_int(.U32), Cast{size})
    }
    diag(c, .E_HEAP_ALLOC, sp, "size must be a nonnegative literal or a total u8, u16 or u32 expression")
    return invalid_expr(c, sp)
}

@(private)
lower_mem_decl :: proc(c: ^Ctx, n: ^ast.Value_Decl, name: string, out: ^[dynamic]^Stmt, sp: Source_Span) -> bool {
    if !c.advanced || len(n.values) != 1 {
        return false
    }
    ce, builtin := mem_builtin(c, n.values[0])
    kind: Mem_Kind
    elem: ^ast.Expr
    nil_pointer := false
    cells := 1
    size: ^Expr
    switch builtin {
    case "new":
        if len(ce.args) == 1 {
            elem = ce.args[0]
            size = mem_u32(c, sp, 1)
        }
    case "make":
        if len(ce.args) == 2 {
            elem, kind = mem_container(ce.args[0])
            cells = MEM_CELLS
            if elem != nil {
                size = mem_size(c, ce.args[1], sp)
            }
        }
    case:
        if n.type == nil {
            return false
        }
        pointer, is_pointer := ast.unparen_expr(n.type).derived_expr.(^ast.Pointer_Type)
        id, ident := ast.unparen_expr(n.values[0]).derived_expr.(^ast.Ident)
        if !is_pointer || pointer.tag != nil || !ident || id.name != "nil" {
            return false
        }
        elem = pointer.elem
        size = mem_u32(c, sp, 0)
        nil_pointer = true
    }
    scalar := mem_elem(c, elem)
    if scalar.kind == .Invalid || size == nil || (n.type != nil && !nil_pointer) {
        diag(c, .E_HEAP_ALLOC, sp, "use an inferred owner from new(T) or make([]T or [dynamic]T, size), or a typed nil pointer, with a builtin scalar T and the default allocator")
        return true
    }
    if is_invalid(size) {
        return true
    }
    if c.fn.owner_count == len(c.fn.owners) {
        diag(c, .E_HEAP_ALLOC, sp, "a procedure may declare at most %d owners", len(c.fn.owners))
        return true
    }
    storage, array_ok := type_array(scalar, cells, c.m.alloc)
    if !array_ok {
        c.m.rejected = true
        return true
    }
    // The size resolves before the owner name enters scope.
    size = hidden_value(c, out, sp, size)
    local, declared := declare_local(c, n.names[0], name, storage)
    if !declared || is_invalid(size) {
        return true
    }
    owner := Mem_Owner{kind = kind, storage = local, nil_pointer = nil_pointer, span = sp}
    if !nil_pointer && !mem_check(c, out, sp, owner, mem_bin(c, sp, .Le, size, mem_u32(c, sp, i128(cells))),
                                  .Capacity_Exceeded, .Within_Capacity) {
        return true
    }
    alive := hidden_value(c, out, sp, mem_bool(c, sp, !nil_pointer))
    length := hidden_value(c, out, sp, size)
    capacity := hidden_value(c, out, sp, size)
    if is_invalid(alive) || is_invalid(length) || is_invalid(capacity) ||
       !push_stmt(c, out, sp, Local_Decl{local, zero_value(c, storage, sp)}) {
        return true
    }
    owner.alive = alive.node.(Local_Ref).id
    owner.length = length.node.(Local_Ref).id
    owner.capacity = capacity.node.(Local_Ref).id
    mem_register_owner(c, owner)
    return true
}

@(private)
mem_register_owner :: proc(c: ^Ctx, owner: Mem_Owner) {
    index := c.fn.owner_count
    c.fn.owners[index] = owner
    c.fn.owner_count += 1
    c.fn.cleanup[len(c.fn.cleanup)-1].owners |= 1 << u32(index)
    c.m.procs[c.fn.pi].has_memory = true
}

@(private)
mem_leak_checks :: proc(c: ^Ctx, out: ^[dynamic]^Stmt, owners: u8) {
    for owner, i in c.fn.owners[:c.fn.owner_count] {
        if owners & (1 << u32(i)) == 0 {
            continue
        }
        sp := owner.span
        dead := new_expr(c, sp, type_bool(), Unary{op = .Not, operand = mem_ref(c, sp, owner.alive)})
        empty := mem_bin(c, sp, .Eq, mem_ref(c, sp, owner.capacity), mem_u32(c, sp, 0))
        mem_check(c, out, sp, owner, mem_bin(c, sp, .Or, dead, empty), .Memory_Leak, .No_Leak)
    }
}

@(private)
mem_access :: proc(c: ^Ctx, e: ^ast.Expr, out: ^[dynamic]^Stmt) -> (place: Place, matched, ok: bool) {
    x := ast.unparen_expr(e)
    owner: Mem_Owner
    index_expr: ^ast.Expr
    sp := node_span(c, x)
    found: bool
    #partial switch n in x.derived_expr {
    case ^ast.Deref_Expr:
        owner, found = mem_owner_expr(c, n.expr)
        if !found || owner.kind != .Pointer {
            return {}, false, false
        }
    case ^ast.Index_Expr:
        owner, found = mem_owner_expr(c, n.expr)
        if !found || owner.kind == .Pointer {
            return {}, false, false
        }
        index_expr = n.index
    case:
        return {}, false, false
    }
    index := mem_u32(c, sp, 0)
    if index_expr != nil {
        index = lower_expr(c, index_expr, Type{})
        if is_untyped(index) {
            index = coerce(c, index, type_int(.I64))
        }
        if !is_invalid(index) && index.type.kind != .Int {
            diag(c, .E_TYPE_MISMATCH, index.span, "an owned index must be a fixed-width integer")
            return {}, true, false
        }
        if is_invalid(index) {
            return {}, true, false
        }
        if !mem_total(index) {
            diag(c, .E_HEAP_ALLOC, sp, "an owned index must be a total scalar expression")
            return {}, true, false
        }
        index = hidden_value(c, out, sp, index)
    }
    if is_invalid(index) {
        return {}, true, false
    }
    if owner.nil_pointer {
        mem_check(c, out, sp, owner, mem_bool(c, sp, false), .Null_Deref, .Non_Null)
    } else {
        mem_check(c, out, sp, owner, mem_ref(c, sp, owner.alive), .Use_After_Free, .Live_Access)
    }
    if index_expr != nil {
        wide := type_int(.U64)
        unsigned := new_expr(c, sp, wide, Cast{index})
        limit := new_expr(c, sp, wide, Cast{mem_ref(c, sp, owner.length)})
        within := mem_bin(c, sp, .Lt, unsigned, limit)
        mem_check(c, out, sp, owner, within, .Index_OOB, .Index_In_Bounds)
    }
    return mem_cell(c, owner, sp, index)
}

@(private = "file")
mem_cell :: proc(c: ^Ctx, owner: Mem_Owner, sp: Source_Span, index: ^Expr) -> (place: Place, matched, ok: bool) {
    path, err := make([]Place_Step, 1, c.m.alloc)
    if err != nil {
        c.m.rejected = true
        return {}, true, false
    }
    path[0] = Place_Step{kind = .Index, index = index, guards = {.Index_Bounds}, span = sp}
    elem := c.m.procs[c.fn.pi].locals[owner.storage].type.elem^
    return Place{root = .Local, local = owner.storage, path = path, type = elem}, true, true
}

@(private)
lower_mem_write :: proc(c: ^Ctx, n: ^ast.Assign_Stmt, out: ^[dynamic]^Stmt, sp: Source_Span) -> bool {
    if !c.advanced {
        return false
    }
    place, matched, ok := mem_access(c, n.lhs[0], out)
    if !matched || !ok {
        return matched
    }
    if n.op.kind != .Eq {
        diag(c, .E_HEAP_ALLOC, sp, "an owned write must use simple assignment")
        return true
    }
    from, direct, read_ok := mem_access(c, n.rhs[0], out)
    value: ^Expr
    if direct {
        if !read_ok {
            return true
        }
        value = place_read(c, from, node_span(c, n.rhs[0]))
    } else {
        value = lower_expr(c, n.rhs[0], place.type)
        if !is_invalid(value) && !mem_total(value) {
            diag(c, .E_HEAP_ALLOC, sp, "an owned write requires a total scalar value or a direct owned read")
            return true
        }
    }
    value = coerce(c, value, place.type)
    if !is_invalid(value) {
        push_stmt(c, out, sp, Assign{place, value})
    }
    return true
}

@(private)
mem_query :: proc(c: ^Ctx, operand: ^ast.Expr, target: Type, sp: Source_Span) -> (^Expr, bool) {
    call, builtin := mem_builtin(c, operand)
    if (builtin != "len" && builtin != "cap") || len(call.args) != 1 {
        return nil, false
    }
    owner, found := mem_owner_expr(c, call.args[0])
    if !found {
        return nil, false
    }
    if target.int_kind != .U32 || owner.kind == .Pointer || (builtin == "cap" && owner.kind != .Dynamic) {
        diag(c, .E_HEAP_ALLOC, sp, "query an owned container with u32(len(owner)) or a dynamic owner with u32(cap(owner))")
        return invalid_expr(c, sp), true
    }
    return mem_ref(c, sp, owner.length if builtin == "len" else owner.capacity), true
}

@(private)
lower_mem_call :: proc(c: ^Ctx, e: ^ast.Expr, out: ^[dynamic]^Stmt, sp: Source_Span) -> bool {
    call, builtin := mem_builtin(c, e)
    switch builtin {
    case "free", "delete":
        if len(call.args) == 1 {
            if builtin == "free" && ptr_nil_syntax(call.args[0]) { return true }
            owner, found := mem_owner_expr(c, call.args[0])
            if found && ((owner.kind == .Pointer) == (builtin == "free")) {
                alive := mem_ref(c, sp, owner.alive)
                empty := mem_bin(c, sp, .Eq, mem_ref(c, sp, owner.capacity), mem_u32(c, sp, 0))
                mem_check(c, out, sp, owner, mem_bin(c, sp, .Or, alive, empty), .Double_Free, .Live_Release)
                if !owner.nil_pointer {
                    // Empty release has no backing allocation and keeps the descriptor usable.
                    mem_assign(c, out, sp, owner.alive, empty)
                }
                return true
            }
        }
        diag(c, .E_HEAP_ALLOC, sp, "release requires one matching owned local and the default allocator")
        return true
    case "resize":
        if len(call.args) == 2 {
            if address, ok := ast.unparen_expr(call.args[0]).derived_expr.(^ast.Unary_Expr); ok && address.op.kind == .And {
                owner, found := mem_owner_expr(c, address.expr)
                if found && owner.kind == .Dynamic {
                    lower_mem_resize(c, owner, call.args[1], out, sp)
                    return true
                }
            }
        }
        diag(c, .E_HEAP_ALLOC, sp, "resize requires the address of a dynamic owner and one size")
        return true
    }
    return false
}

@(private)
mem_assign :: proc(c: ^Ctx, out: ^[dynamic]^Stmt, sp: Source_Span, id: int, value: ^Expr) {
    push_stmt(c, out, sp, Assign{Place{root = .Local, local = id, type = value.type}, value})
}

@(private = "file")
lower_mem_resize :: proc(c: ^Ctx, owner: Mem_Owner, operand: ^ast.Expr, out: ^[dynamic]^Stmt, sp: Source_Span) {
    size := mem_size(c, operand, sp)
    if is_invalid(size) {
        return
    }
    size = hidden_value(c, out, sp, size)
    mem_check(c, out, sp, owner, mem_ref(c, sp, owner.alive), .Use_After_Free, .Live_Access)
    mem_check(c, out, sp, owner, mem_bin(c, sp, .Le, size, mem_u32(c, sp, MEM_CELLS)), .Capacity_Exceeded, .Within_Capacity)
    length := mem_ref(c, sp, owner.length)
    for i in 0..<MEM_CELLS {
        index := mem_u32(c, sp, i128(i))
        from_end := mem_bin(c, sp, .Le, length, index)
        before_new_end := mem_bin(c, sp, .Lt, index, size)
        condition := mem_bin(c, sp, .And, from_end, before_new_end)
        p, _, ok := mem_cell(c, owner, sp, index)
        if !ok {
            return
        }
        body: [dynamic]^Stmt
        if !push_stmt(c, &body, sp, Assign{p, zero_value(c, p.type, sp)}) ||
           !push_stmt(c, out, sp, If_Stmt{condition, body[:], nil}) {
            return
        }
    }
    cap_update: [dynamic]^Stmt
    mem_assign(c, &cap_update, sp, owner.capacity, size)
    grow := mem_bin(c, sp, .Lt, mem_ref(c, sp, owner.capacity), size)
    push_stmt(c, out, sp, If_Stmt{grow, cap_update[:], nil})
    mem_assign(c, out, sp, owner.length, size)
}

@(private = "file")
mem_size_kind :: proc(kind: Int_Kind) -> bool {
    return kind == .U8 || kind == .U16 || kind == .U32
}
