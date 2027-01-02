package ir

import "core:odin/ast"

@(private)
fmt_observation :: proc(name: string) -> (observation, formatted: bool) {
    switch name {
    case "print", "println", "eprint", "eprintln": return true, false
    case "printf", "printfln", "eprintf", "eprintfln": return true, true
    }
    return false, false
}

@(private)
lower_fmt_stmt :: proc(c: ^Ctx, expr: ^ast.Expr, out: ^[dynamic]^Stmt, sp: Source_Span) -> bool {
    call, library, name := oracle_call(c, expr)
    if library != .Fmt do return false
    observation, formatted := fmt_observation(name)
    if !observation || !oracle_positional(call) {
        oracle_unsupported(c, call, library, name)
        return true
    }
    if formatted {
        if len(call.args) == 0 {
            diag(c, .E_UNSUPPORTED_SYNTAX, sp, "fmt.%s requires a literal format string", name)
            return true
        }
        literal, is_literal := ast.unparen_expr(call.args[0]).derived_expr.(^ast.Basic_Lit)
        if !is_literal || literal.tok.kind != .String {
            diag_node(c, .E_UNSUPPORTED_SYNTAX, call.args[0], "fmt.%s requires a literal format string", name)
            return true
        }
    }
    for arg in call.args {
        value := oracle_argument(c, arg)
        if is_invalid(value) do return true
        if !oracle_type(c, value.type, true, false) {
            diag_node(c, .E_UNSUPPORTED_SYNTAX, arg, "fmt.%s cannot observe %s", name, type_string(value.type))
            return true
        }
        if is_invalid(hidden_value(c, out, value.span, value)) do return true
    }
    oracle_site(c, sp, .Fmt_No_State_Write, type_bool())
    return true
}

@(private)
lower_fmt_decl :: proc(c: ^Ctx, decl: ^ast.Value_Decl, out: ^[dynamic]^Stmt, sp: Source_Span) -> bool {
    if len(decl.values) != 1 do return false
    call, library, name := oracle_call(c, decl.values[0])
    if library != .Fmt do return false
    if name != "tprintf" || !oracle_plain_decl(decl, 1) ||
       len(call.args) != 1 || !oracle_positional(call) || c.oracle_body == nil || ptr_active(c) {
        oracle_unsupported(c, call, library, name)
        return true
    }
    text, literal, valid := collection_text(c, call.args[0])
    if !literal {
        oracle_unsupported(c, call, library, name)
        return true
    }
    if !valid do return true
    for byte in transmute([]u8)text {
        if byte < ' ' || byte > '~' || byte == '%' {
            diag(c, .E_UNSUPPORTED_SYNTAX, sp, "fmt.tprintf requires printable ASCII without percent directives")
            return true
        }
    }
    value := collection_bytes_literal(c, text, sp)
    if is_invalid(value) do return true
    id := decl.names[0]
    local_name := oracle_ident(id)
    if local_name == "" || local_name == "_" {
        diag_node(c, .E_UNSUPPORTED_SYNTAX, id, "fmt.tprintf requires a named temporary")
        return true
    }
    scan := Fmt_Temp_Use{c, id, local_name, true}
    visitor := ast.Visitor{fmt_visit_temp, &scan}
    ast.walk(&visitor, c.oracle_body)
    if !scan.valid do return true
    if slot, ok := declare_local(c, id, intern(c, local_name), value.type); ok {
        push_stmt(c, out, sp, Local_Decl{slot, value})
    }
    oracle_site(c, sp, .Fmt_No_State_Write, type_bool())
    oracle_site(c, sp, .Fmt_Temp_Valid, type_bool())
    return true
}

@(private)
Fmt_Temp_Use :: struct {
    // lifetime: the synchronous scan borrows the frontend and syntax arena.
    c: ^Ctx,
    declared: ^ast.Expr,
    name: string,
    valid: bool,
}

@(private)
fmt_visit_temp :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
    scan := cast(^Fmt_Temp_Use)v.data // lifetime: synchronous use scan owns visitor data
    if node == nil || !scan.valid do return nil
    #partial switch n in node.derived {
    case ^ast.Binary_Expr:
        if n.op.kind == .Cmp_Eq || n.op.kind == .Not_Eq {
            if oracle_ident(n.left) != scan.name do ast.walk(v, n.left)
            if oracle_ident(n.right) != scan.name do ast.walk(v, n.right)
            return nil
        }
    case ^ast.Call_Expr:
        library, name := oracle_selector(scan.c, n.expr)
        observation, _ := fmt_observation(name)
        if (library == .Fmt && observation || len(n.args) == 1 && oracle_builtin_name(scan.c, n.expr, "len")) &&
           oracle_positional(n) {
            ast.walk(v, n.expr)
            for arg in n.args {
                if oracle_ident(arg) != scan.name do ast.walk(v, arg)
            }
            return nil
        }
    case ^ast.Selector_Expr:
        ast.walk(v, n.expr)
        return nil
    case ^ast.Implicit_Selector_Expr:
        return nil
    case ^ast.Field_Value:
        ast.walk(v, n.value)
        return nil
    case ^ast.Ident:
        if n.name == scan.name && node != (^ast.Node)(scan.declared) {
            diag_node(scan.c, .E_BORROW_ESCAPE, n, "fmt.tprintf storage may only be compared, measured or printed locally")
            scan.valid = false
            return nil
        }
    }
    return v
}
