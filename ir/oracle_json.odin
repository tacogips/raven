package ir

import "core:odin/ast"

@(private)
Json_Operation :: enum { Unmarshal, Parse, Marshal }

@(private)
Json_Site :: struct {
    operation: Json_Operation,
    // lifetime: the syntax arena owns these exact declaration and use sites.
    decl, projection: ^ast.Value_Decl,
    call: ^ast.Call_Expr,
    cleanup: ^ast.Stmt,
    target, status, handle: string,
    handle_projection: ^ast.Expr,
    ready: bool,
}

@(private)
oracle_ident :: proc(e: ^ast.Expr) -> string {
    if e != nil {
        if id, ok := ast.unparen_expr(e).derived_expr.(^ast.Ident); ok do return id.name
    }
    return ""
}

@(private)
oracle_plain_decl :: proc(decl: ^ast.Value_Decl, names: int) -> bool {
    return decl.is_mutable && !decl.is_using && len(decl.attributes) == 0 &&
           decl.type == nil && len(decl.names) == names && len(decl.values) == 1
}

@(private)
json_operation :: proc(name: string) -> (Json_Operation, bool) {
    switch name {
    case "unmarshal": return .Unmarshal, true
    case "parse": return .Parse, true
    case "marshal": return .Marshal, true
    }
    return {}, false
}

@(private)
json_signature :: proc(c: ^Ctx, entry: ^Entry, pd: ^Proc_Decl, pl: ^ast.Proc_Lit) -> bool {
    if c.active_file == nil || len(c.active_file.oracle_aliases) == 0 || pl.body == nil do return true
    block, ok := pl.body.derived_stmt.(^ast.Block_Stmt)
    if !ok do return true
    // Earlier outer declarations and signature names shadow the file's import.
    names := make(map[string]^ast.Value_Decl, c.entries.allocator)
    for name, library in c.active_file.oracle_aliases {
        if library != .Json do continue
        if name == pd.state_name do return true
        for local in pd.locals {
            if local.name == name do names[name] = nil
        }
        for result in pd.result_names {
            if result == name do names[name] = nil
        }
        if c.m.refused do return false
    }
    for stmt, i in block.stmts {
        decl, value_decl := stmt.derived_stmt.(^ast.Value_Decl)
        if !value_decl do continue
        if len(decl.values) == 1 {
            call, library, name := oracle_call(c, decl.values[0])
            if library == .Json {
                sel := ast.unparen_expr(call.expr).derived_expr.(^ast.Selector_Expr)
                operation, supported := json_operation(name)
                if supported && oracle_ident(sel.expr) not_in names {
                    if entry.ptr_helper || entry.ptr_shared {
                        diag_node(c, .E_BORROW_ESCAPE, call, "json.%s cannot use shared pointer lowering", name)
                        return false
                    }
                    if entry.json_site != nil || pl.type.generic || entry.thread ||
                       c.subst != nil || len(entry.defaults) != 0 || len(entry.using_params) != 0 ||
                       c.active_file.pkg.index != 0 {
                        oracle_unsupported(c, call, .Json, name)
                        return false
                    }
                    if !json_prepare(c, entry, pd, block, i, decl, call, operation, names) do return false
                }
            }
        }
        for name in decl.names {
            id := oracle_ident(name)
            if id != "" {
                names[id] = decl
                if names[id] != decl {
                    c.m.refused = true
                    return false
                }
            }
        }
    }
    return entry.json_site == nil || json_check_uses(c, entry.json_site, block)
}

@(private)
json_prepare :: proc(c: ^Ctx, entry: ^Entry, pd: ^Proc_Decl, block: ^ast.Block_Stmt, i: int,
                     decl: ^ast.Value_Decl, call: ^ast.Call_Expr, op: Json_Operation,
                     earlier: map[string]^ast.Value_Decl) -> bool {
    unmarshal := op == .Unmarshal
    if !oracle_plain_decl(decl, 1 if unmarshal else 2) ||
       !oracle_positional(call) || len(call.args) != (2 if unmarshal else 1) {
        diag_node(c, .E_UNSUPPORTED_SYNTAX, call, "JSON oracle requires a direct declaration and positional arguments without options")
        return false
    }
    // lifetime: the syntax arena owns the site and the AST references it contains.
    site, err := new(Json_Site, c.entries.allocator)
    if err != nil {
        c.m.refused = true
        return false
    }
    site.operation, site.decl, site.call = op, decl, call
    site.status = oracle_ident(decl.names[len(decl.names)-1])
    if !unmarshal do site.handle = oracle_ident(decl.names[0])
    if !json_fresh_name(c, pd, earlier, site.status) ||
       (!unmarshal && (!json_fresh_name(c, pd, earlier, site.handle) || site.status == site.handle)) {
        diag_node(c, .E_UNSUPPORTED_SYNTAX, decl, "JSON results require fresh unshadowed identifiers")
        return false
    }

    decoded: Type
    if unmarshal {
        address, addressed := ast.unparen_expr(call.args[1]).derived_expr.(^ast.Unary_Expr)
        if addressed && address.op.kind == .And do site.target = oracle_ident(address.expr)
        prior := earlier[site.target]
        if site.target == "" || prior == nil || prior.type == nil || !prior.is_mutable ||
           prior.is_using || len(prior.attributes) != 0 || len(prior.names) != 1 {
            diag_node(c, .E_BORROW_ESCAPE, call.args[1], "json.unmarshal needs the address of an earlier explicit private local")
            return false
        }
        valid: bool
        decoded, valid = resolve_type(c, prior.type, .Decl)
        if !valid do return false
        if !oracle_type(c, decoded, false, true) {
            diag_node(c, .E_BORROW_ESCAPE, prior.type, "json.unmarshal requires fixed value storage with zero-valid enums")
            return false
        }
    } else {
        if i+1 >= len(block.stmts) || !json_find_cleanup(c, site, block.stmts[i+1]) {
            diag_node(c, .E_DEFER, decl, "JSON opaque result requires its immediate matching defer")
            return false
        }
        for stmt in block.stmts[i+2:] {
            if projection, ok := stmt.derived_stmt.(^ast.Value_Decl); ok && json_find_projection(c, site, projection) {
                break
            }
        }
    }
    if !add_param(c, pd, "rvnFailed", type_bool(), .Value) do return false
    switch op {
    case .Unmarshal:
        if !add_param(c, pd, "rvnDecoded", decoded, .Value) do return false
    case .Parse:
        if !add_param(c, pd, "rvnIsBool", type_bool(), .Value) ||
           !add_param(c, pd, "rvnBool", type_bool(), .Value) {
            return false
        }
    case .Marshal:
        if !add_param(c, pd, "rvnSize", type_int(.U64), .Value) do return false
    }
    pd.oracle_arity = len(pd.locals) - pd.param_count
    pd.param_count = len(pd.locals)
    entry.json_site = site
    return true
}

@(private)
json_fresh_name :: proc(c: ^Ctx, pd: ^Proc_Decl, earlier: map[string]^ast.Value_Decl, name: string) -> bool {
    if name == "" || name == "_" || graph_reserved(c, name) || name in earlier || name in c.by_name ||
       name in c.active_file.oracle_aliases || name in c.active_file.imports || name == c.spec_name ||
       name == pd.state_name {
        return false
    }
    for local in pd.locals {
        if local.name == name do return false
    }
    for result in pd.result_names {
        if result == name do return false
    }
    return true
}

@(private)
json_find_cleanup :: proc(c: ^Ctx, site: ^Json_Site, stmt: ^ast.Stmt) -> bool {
    cleanup, deferred := stmt.derived_stmt.(^ast.Defer_Stmt)
    if !deferred do return false
    expr, expression := cleanup.stmt.derived_stmt.(^ast.Expr_Stmt)
    if !expression do return false
    call, library, name := oracle_call(c, expr.expr)
    if call == nil || len(call.args) != 1 || !oracle_positional(call) ||
       oracle_ident(call.args[0]) != site.handle {
        return false
    }
    if site.operation == .Parse {
        if library != .Json || name != "destroy_value" do return false
    } else if !oracle_builtin_name(c, call.expr, "delete") {
        return false
    }
    site.cleanup = stmt
    return true
}

@(private)
json_find_projection :: proc(c: ^Ctx, site: ^Json_Site, decl: ^ast.Value_Decl) -> bool {
    source: ^ast.Expr
    if site.operation == .Parse {
        if !oracle_plain_decl(decl, 2) do return false
        assertion, ok := ast.unparen_expr(decl.values[0]).derived_expr.(^ast.Type_Assertion)
        if !ok do return false
        library, name := oracle_selector(c, assertion.type)
        if library != .Json || name != "Boolean" do return false
        source = assertion.expr
    } else {
        if !oracle_plain_decl(decl, 1) do return false
        cast_call, cast_ok := ast.unparen_expr(decl.values[0]).derived_expr.(^ast.Call_Expr)
        if !cast_ok || !oracle_positional(cast_call) || len(cast_call.args) != 1 ||
           !oracle_builtin_name(c, cast_call.expr, "u64") {
            return false
        }
        length, length_ok := ast.unparen_expr(cast_call.args[0]).derived_expr.(^ast.Call_Expr)
        if !length_ok || !oracle_positional(length) || len(length.args) != 1 ||
           !oracle_builtin_name(c, length.expr, "len") {
            return false
        }
        source = length.args[0]
    }
    if oracle_ident(source) != site.handle do return false
    site.projection = decl
    site.handle_projection = ast.unparen_expr(source)
    return true
}

@(private)
json_nil_comparison :: proc(binary: ^ast.Binary_Expr, name: string) -> bool {
    if name == "" || (binary.op.kind != .Cmp_Eq && binary.op.kind != .Not_Eq) do return false
    left, right := oracle_ident(binary.left), oracle_ident(binary.right)
    return (left == name && right == "nil") || (right == name && left == "nil")
}

@(private)
Json_Use_Scan :: struct {
    // lifetime: preflight owns the scan and borrows the frontend and site.
    c: ^Ctx,
    site: ^Json_Site,
    valid: bool,
}

@(private)
json_check_uses :: proc(c: ^Ctx, site: ^Json_Site, block: ^ast.Block_Stmt) -> bool {
    scan := Json_Use_Scan{c, site, true}
    visitor := ast.Visitor{json_visit_use, &scan}
    ast.walk(&visitor, block)
    return scan.valid
}

@(private)
json_visit_use :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
    scan := cast(^Json_Use_Scan)v.data // lifetime: synchronous use scan owns visitor data
    if node == nil || !scan.valid do return nil
    site := scan.site
    #partial switch n in node.derived {
    case ^ast.Value_Decl:
        if n == site.decl {
            ast.walk(v, site.call.args[0])
            return nil
        }
    case ^ast.Binary_Expr:
        if json_nil_comparison(n, site.status) do return nil
    case ^ast.Unary_Expr:
        if n.op.kind == .And {
            diag_node(scan.c, .E_BORROW_ESCAPE, node, "only the designated unmarshal target address is allowed in a JSON oracle entry")
            scan.valid = false
            return nil
        }
    case ^ast.Selector_Expr:
        ast.walk(v, n.expr) // a field name does not name a local
        return nil
    case ^ast.Implicit_Selector_Expr:
        return nil
    case ^ast.Field_Value:
        ast.walk(v, n.value)
        return nil
    case ^ast.Defer_Stmt:
        if (^ast.Node)(site.cleanup) == node do return nil
        check := Json_Use_Scan{scan.c, site, true}
        cleanup_visitor := ast.Visitor{json_visit_cleanup, &check}
        ast.walk(&cleanup_visitor, n.stmt)
        if !check.valid {
            diag_node(scan.c, .E_DEFER, n, "JSON opaque result has a second or unsupported defer use")
            scan.valid = false
            return nil
        }
    case ^ast.Ident:
        if (^ast.Node)(site.handle_projection) != node &&
           (n.name == site.status || n.name == site.handle) {
            diag_node(scan.c, .E_BORROW_ESCAPE, n, "JSON status and opaque handles may only be used in their contract forms")
            scan.valid = false
            return nil
        }
    }
    return v
}

@(private)
json_visit_cleanup :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
    if node == nil do return nil
    scan := cast(^Json_Use_Scan)v.data // lifetime: synchronous use scan owns visitor data
    if id, ok := node.derived.(^ast.Ident); ok && id.name == scan.site.handle do scan.valid = false
    return v
}

@(private)
json_choice :: proc(c: ^Ctx, sp: Source_Span, offset: int) -> ^Expr {
    pd := &c.m.procs[c.fn.pi] // lifetime: module owns the reserved procedure table
    index := pd.param_count - pd.oracle_arity + offset
    local := pd.locals[index]
    return new_expr(c, sp, local.type, Local_Ref{index, local.name})
}

@(private)
json_status_comparison :: proc(c: ^Ctx, n: ^ast.Binary_Expr, sp: Source_Span) -> ^Expr {
    site := c.json_site
    if site == nil || c.fn == nil || c.const_ctx || c.when_ctx || !json_nil_comparison(n, site.status) do return nil
    if !site.ready {
        diag(c, .E_BORROW_ESCAPE, sp, "JSON error status is used before its declaration")
        return invalid_expr(c, sp)
    }
    failed := json_choice(c, sp, 0)
    return failed if n.op.kind == .Not_Eq else new_expr(c, sp, type_bool(), Unary{op = .Not, operand = failed})
}

@(private)
json_byte_input :: proc(c: ^Ctx, input: ^ast.Expr) -> bool {
    pd := &c.m.procs[c.fn.pi] // lifetime: module owns the reserved procedure table
    expr := ast.unparen_expr(input)
    if slice, ok := expr.derived_expr.(^ast.Slice_Expr); ok {
        if slice.low != nil || slice.high != nil do return false
        slot, found := lookup_local(c.fn, oracle_ident(slice.expr))
        if !found || slot < pd.param_count || slot == STATE_SLOT do return false
        t := pd.locals[slot].type
        return t.kind == .Array && types_equal(t.elem^, type_int(.U8))
    }
    slot, found := lookup_local(c.fn, oracle_ident(input))
    if !found || slot < 0 || slot >= pd.param_count do return false
    t := pd.locals[slot].type
    return t.kind == .Slice && types_equal(t.elem^, type_int(.U8))
}

@(private)
lower_json_decl :: proc(c: ^Ctx, decl: ^ast.Value_Decl, out: ^[dynamic]^Stmt, sp: Source_Span) -> bool {
    site := c.json_site
    if site != nil && site.projection == decl {
        lower_json_projection(c, site, decl, out, sp)
        return true
    }
    if len(decl.values) != 1 do return false
    call, library, name := oracle_call(c, decl.values[0])
    if library != .Json do return false
    if site == nil || site.decl != decl || site.call != call || len(c.fn.scopes) != 1 {
        oracle_unsupported(c, call, .Json, name)
        return true
    }
    if !json_input(c, site, call.args[0], out) do return true

    operation: Obligation_Kind
    predicate := type_bool()
    switch site.operation {
    case .Unmarshal:
        target, found := lookup_local(c.fn, site.target)
        value := json_choice(c, sp, 1)
        pd := &c.m.procs[c.fn.pi] // lifetime: module owns the reserved procedure table
        if !found || target < pd.param_count || !types_equal(pd.locals[target].type, value.type) {
            diag(c, .E_BORROW_ESCAPE, sp, "unmarshal target is not the designated private local")
            return true
        }
        push_stmt(c, out, sp, Assign{Place{root = .Local, local = target, type = value.type}, value})
        predicate = value.type
        operation = .Json_Unmarshal_Arbitrary_Post
    case .Parse:
        operation = .Json_Parse_Arbitrary_Value
    case .Marshal:
        operation = .Json_Marshal_Arbitrary_Bytes
    }
    oracle_site(c, sp, operation, predicate)
    oracle_site(c, sp, .Json_Arena_Reclaimed, type_bool())
    site.ready = true
    return true
}

@(private)
json_input :: proc(c: ^Ctx, site: ^Json_Site, input: ^ast.Expr, out: ^[dynamic]^Stmt) -> bool {
    if site.operation != .Marshal && json_byte_input(c, input) do return true
    if site.operation == .Unmarshal {
        diag_node(c, .E_BORROW_ESCAPE, input, "unmarshal data must be a read-only byte parameter or a whole local byte array view")
        return false
    }
    value := oracle_argument(c, input)
    if is_invalid(value) do return false
    if site.operation == .Parse && collection_layout(c, value.type).kind != .Bytes ||
       site.operation == .Marshal && !oracle_type(c, value.type, true, false) {
        diag_node(c, .E_UNSUPPORTED_SYNTAX, input, "unsupported JSON input type %s", type_string(value.type))
        return false
    }
    return !is_invalid(hidden_value(c, out, value.span, value))
}

@(private)
lower_json_cleanup :: proc(c: ^Ctx, stmt: ^ast.Stmt, sp: Source_Span) -> bool {
    site := c.json_site
    if site == nil || site.cleanup != stmt do return false
    if !site.ready || !json_find_cleanup(c, site, stmt) {
        diag(c, .E_DEFER, sp, "JSON cleanup must name the unshadowed release procedure")
        return true
    }
    oracle_site(c, sp, .Json_Opaque_Released, type_bool())
    return true
}

@(private)
lower_json_projection :: proc(c: ^Ctx, site: ^Json_Site, decl: ^ast.Value_Decl, out: ^[dynamic]^Stmt, sp: Source_Span) {
    if !site.ready || !json_find_projection(c, site, decl) {
        diag(c, .E_UNSUPPORTED_SYNTAX, sp, "JSON projection must use the unshadowed contract form")
        return
    }
    failed := json_choice(c, sp, 0)
    if site.operation == .Parse {
        success := new_expr(c, sp, type_bool(), Unary{op = .Not, operand = failed})
        matched := new_expr(c, sp, type_bool(), Binary{op = .And, left = success, right = json_choice(c, sp, 1)})
        value := new_expr(c, sp, type_bool(), Binary{op = .And, left = matched, right = json_choice(c, sp, 2)})
        json_bind_value(c, decl.names[0], out, sp, value)
        json_bind_value(c, decl.names[1], out, sp, matched)
    } else {
        t := type_int(.U64)
        zero := new_expr(c, sp, t, Int_Lit{0})
        value := new_expr(c, sp, t, Select_Expr{failed, zero, json_choice(c, sp, 1)})
        json_bind_value(c, decl.names[0], out, sp, value)
    }
}

@(private)
json_bind_value :: proc(c: ^Ctx, id: ^ast.Expr, out: ^[dynamic]^Stmt, sp: Source_Span, value: ^Expr) {
    name := oracle_ident(id)
    if name == "" || name == "_" {
        diag_node(c, .E_UNSUPPORTED_SYNTAX, id, "JSON projection requires an identifier")
        return
    }
    if slot, ok := declare_local(c, id, intern(c, name), value.type); ok {
        push_stmt(c, out, sp, Local_Decl{slot, value})
    }
}
