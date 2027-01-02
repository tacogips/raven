package ir

import "core:odin/ast"

@(private)
Ptr_Frame :: struct {
    active: bool,
    // lifetime: all statements and types refer to module storage; AST entries live through lowering.
    targets: [8]Ptr_Target,
    target_count: int,
    calls: [4]^Entry,
    depth, call_count: int,
    // lifetime: out borrows the current statement builder while its expression is lowered.
    out: ^[dynamic]^Stmt,
    top: ^ast.Expr,
    deferred: bool,
    released, may_reuse_address: bool,
    releases: [dynamic]Ptr_Release,
    heap_init: [dynamic]^Stmt,
    effects: int,
}

@(private = "file")
Ptr_Origin :: enum u8 { Ordinary, External, Stack, Heap, Legacy_Nil, Handle, Record }

@(private = "file")
Ptr_Name :: struct { name: string, origin: Ptr_Origin }

@(private = "file")
Ptr_Scan :: struct {
    c: ^Ctx,
    entry: ^Entry,
    names: [dynamic]Ptr_Name,
    select_helpers, changed: bool,
}

@(private = "file")
ptr_scan_name :: proc(s: ^Ptr_Scan, name: string) -> (Ptr_Origin, bool) {
    for i := len(s.names) - 1; i >= 0; i -= 1 {
        if s.names[i].name == name {
            return s.names[i].origin, true
        }
    }
    return .Ordinary, false
}

@(private = "file")
ptr_scan_type :: proc(s: ^Ptr_Scan, e: ^ast.Expr) -> Ptr_Origin {
    if e == nil { return .Ordinary }
    #partial switch n in ast.unparen_expr(e).derived_expr {
    case ^ast.Pointer_Type:
        return .Handle
    case ^ast.Ident:
        if _, shadowed := ptr_scan_name(s, n.name); shadowed { return .Ordinary }
        if entry := s.c.by_name[n.name]; entry != nil {
            if entry.kind == .Struct && ptr_contains(s.c, Type{kind = .Struct, name = entry.name}) ||
               entry.kind == .Alias && ptr_contains(s.c, entry.type) {
                return .Record
            }
        }
    }
    return .Ordinary
}

@(private = "file")
ptr_scan_scalar :: proc(s: ^Ptr_Scan, e: ^ast.Expr) -> bool {
    name, direct := ast.unparen_expr(e).derived_expr.(^ast.Ident)
    if !direct || name.name in s.c.by_name { return false }
    if _, shadowed := ptr_scan_name(s, name.name); shadowed { return false }
    _, fixed := int_kind_from_name(name.name)
    return fixed || name.name == "bool"
}

@(private = "file")
ptr_scan_expr :: proc(s: ^Ptr_Scan, e: ^ast.Expr) -> Ptr_Origin {
    if e == nil { return .Ordinary }
    #partial switch n in ast.unparen_expr(e).derived_expr {
    case ^ast.Ident:
        origin, _ := ptr_scan_name(s, n.name)
        return origin
    case ^ast.Comp_Lit:
        return ptr_scan_type(s, n.type)
    case ^ast.Selector_Expr:
        origin := ptr_scan_expr(s, n.expr)
        return .Handle if origin == .Record || origin == .Handle else .Ordinary
    case ^ast.Deref_Expr:
        return .Record if ptr_scan_expr(s, n.expr) == .Handle else .Ordinary
    case ^ast.Unary_Expr:
        if n.op.kind == .And {
            if id, named := ast.unparen_expr(n.expr).derived_expr.(^ast.Ident); named {
                if origin, bound := ptr_scan_name(s, id.name); bound && origin != .External {
                    return .Stack
                }
            }
        }
    case ^ast.Call_Expr:
        if id, direct := ast.unparen_expr(n.expr).derived_expr.(^ast.Ident); direct && id.name == "new" {
            if _, bound := ptr_scan_name(s, id.name); !bound && id.name not_in s.c.by_name && len(n.args) == 1 {
                if ptr_scan_scalar(s, n.args[0]) { return .Heap }
                if _, named := ast.unparen_expr(n.args[0]).derived_expr.(^ast.Ident); named { return .Handle }
                return .Heap
            }
        }
    }
    return .Ordinary
}

@(private = "file")
ptr_scan_bind :: proc(s: ^Ptr_Scan, name: ^ast.Expr, origin: Ptr_Origin) {
    if id, named := name.derived_expr.(^ast.Ident); named {
        if _, err := append(&s.names, Ptr_Name{id.name, origin}); err != nil {
            s.c.m.refused = true
        }
    }
}

@(private = "file")
ptr_scan_visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
    s := cast(^Ptr_Scan)v.data // lifetime: the synchronous AST walk borrows the scan on its caller's stack
    if node == nil || s.c.m.refused { return nil }
    #partial switch n in node.derived {
    case ^ast.Block_Stmt:
        count := len(s.names)
        for stmt in n.stmts { ast.walk(v, stmt) }
        resize(&s.names, count)
        return nil
    case ^ast.Value_Decl:
        origin := ptr_scan_type(s, n.type)
        if len(n.values) == 1 {
            value := n.values[0]
            value_origin := ptr_scan_expr(s, value)
            if origin == .Ordinary { origin = value_origin }
            if origin == .Handle && n.type != nil {
                pointer, is_pointer := ast.unparen_expr(n.type).derived_expr.(^ast.Pointer_Type)
                if is_pointer && pointer.tag == nil && ptr_nil_syntax(value) && ptr_scan_scalar(s, pointer.elem) {
                    // Phase 3 already supports an explicitly nil scalar owner. Keep
                    // that lowering when the program only dereferences or frees it.
                    origin = .Legacy_Nil
                }
                if address, unary := ast.unparen_expr(value).derived_expr.(^ast.Unary_Expr);
                   unary && address.op.kind == .And && value_origin == .Ordinary {
                    // Explicitly typed borrows of state fields and indices keep the old path.
                    origin = .Ordinary
                }
            }
        }
        if origin == .Handle || origin == .Record {
            s.entry.ptr_shared = true
        }
        for val in n.values {
            // Inferring an owner or a legacy scoped borrow alone does not select shared lowering.
            if _, ident := ast.unparen_expr(val).derived_expr.(^ast.Ident); ident && !ptr_nil_syntax(val) &&
               (origin == .Heap || origin == .Stack || origin == .Legacy_Nil) {
                s.entry.ptr_shared = true
            }
            ptr_scan_operand(v, val)
        }
        for name in n.names { ptr_scan_bind(s, name, origin) }
        return nil
    case ^ast.Assign_Stmt:
        for lhs in n.lhs { ptr_scan_operand(v, lhs) }
        for rhs in n.rhs { ptr_scan_operand(v, rhs) }
        return nil
    case ^ast.Return_Stmt:
        for rhs in n.results { ptr_scan_operand(v, rhs) }
        return nil
    case ^ast.Proc_Lit:
        return nil
    case ^ast.Deref_Expr:
        origin := ptr_scan_expr(s, n.expr)
        if origin == .Heap || origin == .Legacy_Nil { s.entry.ptr_shared = true }
    case ^ast.Selector_Expr:
        if ptr_scan_expr(s, n.expr) == .Stack { return nil }
        ast.walk(v, n.expr)
        return nil
    case ^ast.Field_Value:
        ast.walk(v, n.value)
        return nil
    case ^ast.Ident:
        origin, _ := ptr_scan_name(s, n.name)
        if origin == .Heap || origin == .Legacy_Nil || origin == .Stack || origin == .Handle || origin == .Record {
            s.entry.ptr_shared = true
        }
    case ^ast.Call_Expr:
        if id, direct := ast.unparen_expr(n.expr).derived_expr.(^ast.Ident); direct {
            _, bound := ptr_scan_name(s, id.name)
            if !bound {
                if id.name == "free" && id.name not_in s.c.by_name && len(n.args) == 1 {
                    if ptr_nil_syntax(n.args[0]) { return nil }
                    if arg, named := ast.unparen_expr(n.args[0]).derived_expr.(^ast.Ident); named {
                        if origin, _ := ptr_scan_name(s, arg.name); origin == .Heap || origin == .Legacy_Nil { return nil }
                    }
                }
                ptr_scan_callee(s, s.c.by_name[id.name], n)
            }
        }
    }
    return v
}

@(private = "file")
ptr_scan_operand :: proc(v: ^ast.Visitor, e: ^ast.Expr) {
    // Direct scalar reads and writes already have Phase 3 lowering.
    if d, direct := ast.unparen_expr(e).derived_expr.(^ast.Deref_Expr); direct {
        if _, named := ast.unparen_expr(d.expr).derived_expr.(^ast.Ident); named { return }
    }
    ast.walk(v, e)
}

@(private = "file")
ptr_scan_callee :: proc(s: ^Ptr_Scan, callee: ^Entry, call: ^ast.Call_Expr) {
    if callee == nil || callee.kind != .Proc || callee.ptr_helper { return }
    literal := ast.unparen_expr(callee.vd.values[0]).derived_expr.(^ast.Proc_Lit)
    if literal.type.params == nil { return }
    idx := 0
    for param in literal.type.params.list {
        pointer := false
        if param.type != nil { _, pointer = param.type.derived_expr.(^ast.Pointer_Type) }
        for _ in param.names {
            if idx >= len(call.args) { return }
            if pointer {
                origin := ptr_scan_expr(s, call.args[idx])
                actual := call.args[idx]
                needs_handle := ptr_nil_syntax(actual) || origin == .Handle || origin == .Heap || origin == .Legacy_Nil || origin == .Record
                if needs_handle { s.entry.ptr_shared = true }
                if s.select_helpers && (needs_handle || (s.entry.ptr_shared || s.entry.ptr_helper) && origin == .Stack) {
                    callee.ptr_helper = true
                    s.changed = true
                    return
                }
            }
            idx += 1
        }
    }
}

@(private)
ptr_classify :: proc(c: ^Ctx) {
    if c.m.linked { return }
    changed := true
    select_helpers := false
    for changed && !c.m.refused {
        changed = !select_helpers
        for entry in c.entries {
            if entry.kind != .Proc { continue }
            scope := activate_package_file(c, entry.file)
            literal := ast.unparen_expr(entry.vd.values[0]).derived_expr.(^ast.Proc_Lit)
            scan := Ptr_Scan{c = c, entry = entry, select_helpers = select_helpers}
            scan.names.allocator = context.temp_allocator
            if literal.type.params != nil {
                for param in literal.type.params.list {
                    origin := .Handle if entry.ptr_helper && ptr_scan_type(&scan, param.type) == .Handle else Ptr_Origin.External
                    for name in param.names { ptr_scan_bind(&scan, name, origin) }
                }
            }
            visitor := ast.Visitor{ptr_scan_visit, &scan} // lifetime: walk returns before scan leaves scope
            ast.walk(&visitor, literal.body)
            changed ||= scan.changed
            restore_package_scope(c, scope)
        }
        select_helpers = true
    }
}

@(private)
ptr_add_helper_param :: proc(c: ^Ctx, pd: ^Proc_Decl, name: string, t: Type, at: ^ast.Expr) -> bool {
    for local in pd.locals {
        if local.name == name && name != "_" {
            diag_node(c, .E_DUPLICATE_DECL, at, "duplicate parameter '%s'", name)
            return false
        }
    }
    return t.kind != .Invalid && add_param(c, pd, name, t, .Value)
}

@(private)
ptr_call_expr :: proc(c: ^Ctx, e: ^ast.Expr, out: ^[dynamic]^Stmt, discard: bool) -> ^Expr {
    ce, is_call := ast.unparen_expr(e).derived_expr.(^ast.Call_Expr)
    if !is_call { return nil }
    id, direct := ast.unparen_expr(ce.expr).derived_expr.(^ast.Ident)
    if !direct { return nil }
    callee := c.by_name[id.name] // lifetime: the syntax arena owns the declaration table
    if callee == nil || !callee.ptr_helper { return nil }
    sp := node_span(c, e)
    if c.fn == nil || !ptr_active(c) || out == nil {
        diag(c, .E_BORROW_ESCAPE, sp, "a shared pointer helper cannot be called with exclusive borrows or as a subexpression")
        return invalid_expr(c, sp)
    }
    fn := c.fn // lifetime: module owns the root's lowering frame
    if fn.pointer.depth == len(fn.pointer.calls) || fn.pointer.call_count == 8 {
        diag(c, .E_UNSUPPORTED_SYNTAX, sp, "shared pointer helper expansion exceeds four levels or eight sites")
        return invalid_expr(c, sp)
    }
    for entry in fn.pointer.calls[:fn.pointer.depth] {
        if callee == entry {
            diag(c, .E_UNSUPPORTED_SYNTAX, sp, "a shared pointer helper cannot be recursive")
            return invalid_expr(c, sp)
        }
    }
    if _, shadowed := lookup_local(fn, id.name); shadowed || callee.failed || callee.ptr_signature == nil {
        diag(c, .E_UNKNOWN_CALL, sp, "a shared pointer helper must name a checked direct procedure")
        return invalid_expr(c, sp)
    }
    signature := callee.ptr_signature // lifetime: frontend scratch owns the signature
    if len(ce.args) != signature.param_count || ce.ellipsis.text != "" || !discard && !signature.has_result {
        diag(c, .E_ARITY, sp, "shared helper argument count or result use does not match its signature")
        return invalid_expr(c, sp)
    }
    locals, err := make([]int, len(ce.args), context.temp_allocator)
    if err != nil { return refused_expr(c, sp) }
    guarded_arg := false
    for arg, i in ce.args {
        effects := fn.pointer.effects
        t := signature.locals[i].type
        v := coerce(c, ptr_operand(c, arg, t, out, false), t)
        if is_invalid(v) { return v }
        guarded := effects != fn.pointer.effects
        if guarded && guarded_arg || !ptr_total(v) {
            diag(c, .E_UNSUPPORTED_SYNTAX, v.span, "shared helpers allow one guarded argument and otherwise total operands")
            return invalid_expr(c, sp)
        }
        guarded_arg ||= guarded
        saved := hidden_value(c, out, v.span, v)
        if is_invalid(saved) { return saved }
        locals[i] = saved.node.(Local_Ref).id
    }

    literal := ast.unparen_expr(callee.vd.values[0]).derived_expr.(^ast.Proc_Lit)
    body, is_block := literal.body.derived_stmt.(^ast.Block_Stmt)
    if !is_block {
        diag(c, .E_UNSUPPORTED_SYNTAX, sp, "shared pointer helper needs a block body")
        return invalid_expr(c, sp)
    }
    scope := activate_package_file(c, callee.file)
    prior_scopes, prior_mode, prior_state := fn.scopes, fn.mode, fn.state_name
    fn.scopes, fn.mode, fn.state_name = nil, signature.mode, ""
    fn.pointer.calls[fn.pointer.depth] = callee
    fn.pointer.depth += 1
    fn.pointer.call_count += 1
    defer {
        fn.scopes, fn.mode, fn.state_name = prior_scopes, prior_mode, prior_state
        fn.pointer.depth -= 1
        restore_package_scope(c, scope)
    }
    if !push_scope(c) { return refused_expr(c, sp) }
    defer pop_scope(c)
    for param, i in signature.locals {
        if param.name == "_" { continue }
        fn.scopes[0][param.name] = locals[i]
        if param.name not_in fn.scopes[0] { return refused_expr(c, sp) }
    }
    c.m.procs[fn.pi].has_memory = true
    fn.pointer.effects += 1
    for stmt, i in body.stmts {
        if ret, returned := stmt.derived_stmt.(^ast.Return_Stmt); returned && i == len(body.stmts) - 1 {
            if signature.has_result && len(ret.results) == 1 {
                value := coerce(c, ptr_operand(c, ret.results[0], signature.result, out, true), signature.result)
                if is_invalid(value) { return value }
                return hidden_value(c, out, value.span, value)
            }
            if !signature.has_result && len(ret.results) == 0 { return mem_bool(c, sp, true) }
            diag_node(c, .E_ARITY, ret, "shared helper return does not match its signature")
            return invalid_expr(c, sp)
        }
        lower_stmt(c, stmt, out)
    }
    if signature.has_result {
        diag_node(c, .E_MISSING_RETURN, literal, "shared pointer helper needs one terminal return")
        return invalid_expr(c, sp)
    }
    return mem_bool(c, sp, true)
}
