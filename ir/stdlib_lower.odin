package ir

import "core:odin/ast"

@(private)
Stdlib_Call :: struct {
    // lifetime: the syntax arena owns the import placeholder and call AST.
    pkg: ^Package_Node,
    node: ^ast.Call_Expr,
    member: string,
    span: Source_Span,
}

@(private)
stdlib_call_error :: proc(c: ^Ctx, call: Stdlib_Call, reason: string) -> ^Expr {
    diag(c, .E_UNKNOWN_CALL, call.span, "%s.%s: %s", call.pkg.name, call.member, reason)
    return invalid_expr(c, call.span)
}

@(private)
lower_stdlib_call :: proc(c: ^Ctx, pkg: ^Package_Node, selector: ^ast.Selector_Expr, ce: ^ast.Call_Expr, sp: Source_Span) -> ^Expr {
    call := Stdlib_Call{pkg, ce, selector.field.name, sp}
    member := stdlib_member(pkg.stdlib, call.member)
    if member == .Invalid do return stdlib_call_error(c, call, "member is outside the curated standard library")
    arity := 1 if member == .Count_Ones || member == .Byte_Swap || member == .Rune_Count else 2
    if len(ce.args) != arity || ce.ellipsis.text != "" {
        return stdlib_call_error(c, call, "expected direct positional operands")
    }
    for arg in ce.args {
        if _, named := ast.unparen_expr(arg).derived_expr.(^ast.Field_Value); named {
            return stdlib_call_error(c, call, "named operands are unsupported")
        }
    }

    result: ^Expr // lifetime: the module arena owns the lowered expression.
    switch member {
    case .Invalid: return invalid_expr(c, sp)
    case .Align_Int, .Align_Uint: result = lower_stdlib_alignment(c, call, member == .Align_Int)
    case .Floor_Div, .Floor_Mod: result = lower_stdlib_division(c, call, member == .Floor_Div)
    case .Count_Ones, .Byte_Swap: result = lower_stdlib_bits(c, call, member == .Count_Ones)
    case .Contains, .Equal: result = lower_stdlib_slice(c, call, member == .Contains)
    case .Has_Prefix, .Has_Suffix: result = lower_stdlib_affix(c, call, member == .Has_Prefix)
    case .Rune_Count: result = lower_stdlib_runes(c, call)
    }
    if !is_invalid(result) && module_ok(c.m) {
        record_stdlib_selector(c, selector)
        pkg.stdlib_used = true
        c.m.value_extensions = true
    }
    return result
}

@(private)
stdlib_local :: proc(c: ^Ctx, call: Stdlib_Call, operand: ^ast.Expr) -> ^Expr {
    if id, named := ast.unparen_expr(operand).derived_expr.(^ast.Ident); named && c.fn != nil {
        if _, found := lookup_local(c.fn, id.name); found do return lower_expr(c, operand, {})
    }
    return stdlib_call_error(c, call, "expected a local variable operand")
}

@(private = "file")
lower_stdlib_alignment :: proc(c: ^Ctx, call: Stdlib_Call, signed: bool) -> ^Expr {
    t := word_type(c, "int" if signed else "uint", call.span)
    if t.kind == .Invalid do return invalid_expr(c, call.span)
    value := stdlib_local(c, call, call.node.args[0])
    if is_invalid(value) do return value
    if !types_equal(value.type, t) {
        return stdlib_call_error(c, call, "expected the matching platform integer type")
    }
    operand := ast.unparen_expr(call.node.args[1])
    alignment, literal := collection_literal_int(operand)
    if !literal || alignment < 1 || alignment > 4096 || (alignment & (alignment - 1)) != 0 {
        return stdlib_call_error(c, call, "alignment must be a positive decimal power-of-two literal through 4096")
    }
    for b in operand.derived_expr.(^ast.Basic_Lit).tok.text {
        if b != '_' && (b < '0' || b > '9') {
            return stdlib_call_error(c, call, "alignment must be written as a decimal literal")
        }
    }
    mask := new_expr(c, call.span, t, Int_Lit{alignment - 1})
    if is_invalid(mask) do return mask
    // The library uses unsigned wrapping addition even in a checked caller.
    rounded := new_expr(c, call.span, t, Binary{op = .Add, left = value, right = mask, mode = .Wrap})
    return build_binary(c, .Bit_And_Not, rounded, mask, call.span, {})
}

@(private = "file")
lower_stdlib_division :: proc(c: ^Ctx, call: Stdlib_Call, quotient: bool) -> ^Expr {
    left := stdlib_local(c, call, call.node.args[0])
    if is_invalid(left) do return left
    right := stdlib_local(c, call, call.node.args[1])
    if is_invalid(right) do return right
    t := left.type
    if t.kind != .Int || t.nominal != "" || !types_equal(t, right.type) ||
       (t.int_kind != .U8 && t.int_kind != .U16 && t.int_kind != .U32) {
        return stdlib_call_error(c, call, "expected two operands of the same u8, u16 or u32 type")
    }
    return build_binary(c, .Div if quotient else .Rem, left, right, call.span, {})
}

@(private = "file")
lower_stdlib_bits :: proc(c: ^Ctx, call: Stdlib_Call, count: bool) -> ^Expr {
    value := stdlib_local(c, call, call.node.args[0])
    if is_invalid(value) do return value
    t := type_int(.U8 if count else .U16)
    if !types_equal(value.type, t) {
        return stdlib_call_error(c, call, "expected u8 for count_ones or u16 for byte_swap")
    }
    sp := call.span
    if count {
        one := collection_int(c, .U8, 1, sp)
        total := build_binary(c, .Bit_And, value, one, sp, {})
        for bit in 1 ..< 8 {
            shifted := build_binary(c, .Shr, value, collection_int(c, .U8, i128(bit), sp), sp, {})
            masked := build_binary(c, .Bit_And, shifted, one, sp, {})
            total = build_binary(c, .Add, total, masked, sp, {})
        }
        return total
    }
    eight := collection_int(c, .U16, 8, sp)
    byte_mask := collection_int(c, .U16, 255, sp)
    low := build_binary(c, .Bit_And, value, byte_mask, sp, {})
    high := build_binary(c, .Shl, low, eight, sp, {})
    return build_binary(c, .Bit_Or, high, build_binary(c, .Shr, value, eight, sp, {}), sp, {})
}
