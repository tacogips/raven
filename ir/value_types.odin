package ir

import "core:odin/ast"

@(private)
word_type :: proc(c: ^Ctx, name: string, span: Source_Span) -> Type {
    when size_of(int) != 8 || (ODIN_OS != .Darwin && ODIN_OS != .Linux && ODIN_OS != .FreeBSD &&
                               ODIN_OS != .OpenBSD && ODIN_OS != .NetBSD) {
        diag(c, .E_PLATFORM_INT, span, "platform integers require a supported LP64 target")
        return {}
    } else {
        c.m.word_bits = 64
        if name == "int" do return Type{kind = .Int, int_kind = .I64, nominal = "int"}
        return Type{kind = .Int, int_kind = .U64, nominal = "uint"}
    }
}

@(private)
declaration_type :: proc(e: ^Entry) -> ^ast.Expr {
    // lifetime: the source AST owns both the declaration and its underlying expression.
    value := ast.unparen_expr(e.vd.values[0])
    if distinct_type, distinct_ok := value.derived_expr.(^ast.Distinct_Type); distinct_ok {
        return ast.unparen_expr(distinct_type.type)
    }
    return value
}

@(private)
lower_distinct :: proc(c: ^Ctx, e: ^Entry) -> bool {
    if e.vd.type != nil {
        diag_node(c, .E_UNSUPPORTED_TYPE, e.vd, "a distinct declaration cannot have a type annotation")
        return false
    }
    base := declaration_type(e)
    #partial switch _ in base.derived_expr {
    case ^ast.Struct_Type:
        if !lower_struct(c, e) do return false
        e.type = Type{kind = .Struct, name = e.name, nominal = e.name}
    case ^ast.Enum_Type:
        if !lower_enum(c, e) do return false
        e.type = Type{kind = .Enum, name = e.name, nominal = e.name}
    case:
        t, ok := resolve_type(c, base, .Local)
        if !ok do return false
        if t.kind != .Bool && t.kind != .Int && t.kind != .Enum && t.kind != .Struct {
            diag_node(c, .E_UNSUPPORTED_TYPE, base, "distinct types require a bool, integer, enum or value struct")
            return false
        }
        t.nominal = e.name
        e.type = t
    }
    return true
}

@(private)
representation_equal :: proc(a, b: Type) -> bool {
    left, right := a, b
    left.nominal, right.nominal = "", ""
    return types_equal(left, right)
}

@(private)
is_value_type_name :: proc(c: ^Ctx, name: string) -> bool {
    if name == "int" || name == "uint" || name == "uintptr" || name == "bool" do return true
    if entry, found := c.by_name[name]; found {
        if entry.kind == .Unknown do classify_unknown(c, entry)
        return entry.kind == .Alias || entry.kind == .Distinct || entry.kind == .Struct || entry.kind == .Enum
    }
    return false
}

@(private)
lower_value_cast :: proc(c: ^Ctx, target: Type, operand: ^Expr, span: Source_Span) -> ^Expr {
    if types_equal(target, operand.type) do return operand
    if (target.kind == .Bool || target.kind == .Enum || target.kind == .Struct) &&
       representation_equal(target, operand.type) {
        return new_expr(c, span, target, Cast{operand})
    }
    if target.kind == .Enum && (operand.type.kind == .Int || is_untyped(operand)) && is_const_expr(operand) {
        value, ok := const_int_value(c, operand)
        if !ok do return invalid_expr(c, span)
        if decl := find_enum(c.m, target.name); decl != nil {
            for member in decl.members {
                if member.value == value {
                    return new_expr(c, span, target, Enum_Lit{target.name, member.name, value})
                }
            }
        }
    }
    diag(c, .E_TYPE_MISMATCH, span, "cannot convert %s to %s", type_string(operand.type), type_string(target))
    return invalid_expr(c, span)
}

@(private)
state_value_type :: proc(p: ^Proc_Decl) -> Type {
    return Type{kind = .Struct, name = p.state_type, nominal = p.state_nominal}
}
