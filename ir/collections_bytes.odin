package ir

import "core:odin/ast"
import "core:strconv"
import "core:unicode/utf8"

@(private)
COLLECTION_STRING_LIMIT :: 32

@(private)
collection_string_type :: proc(c: ^Ctx, sp: Source_Span) -> Type {
    return collection_storage(c, .Bytes, COLLECTION_STRING_LIMIT, type_int(.U8), {}, sp)
}

@(private)
collection_bytes_literal :: proc(c: ^Ctx, text: string, sp: Source_Span) -> ^Expr {
    if len(text) > COLLECTION_STRING_LIMIT {
        diag(c, .E_STRING, sp, "string literal exceeds %d bytes", COLLECTION_STRING_LIMIT)
        return invalid_expr(c, sp)
    }
    t := collection_string_type(c, sp)
    if t.kind == .Invalid {
        return invalid_expr(c, sp)
    }
    array_type := find_struct(c.m, t.name).fields[1].type
    items, err := make([]^Expr, COLLECTION_STRING_LIMIT, c.m.alloc)
    fields, ferr := make([]Field_Init, 2, c.m.alloc)
    if err != nil || ferr != nil {
        return refused_expr(c, sp)
    }
    for i in 0 ..< len(items) {
        value := text[i] if i < len(text) else 0
        items[i] = collection_int(c, .U8, i128(value), sp)
    }
    fields[0] = {"n", collection_u32(c, len(text), sp)}
    fields[1] = {"items", new_expr(c, sp, array_type, Array_Lit{items})}
    return new_expr(c, sp, t, Struct_Lit{fields = fields})
}

// The decoded bytes borrow the syntax arena or live in the load scratch arena.
@(private)
collection_text :: proc(c: ^Ctx, e: ^ast.Expr) -> (text: string, literal, valid: bool) {
    lit, ok := ast.unparen_expr(e).derived_expr.(^ast.Basic_Lit)
    if !ok || lit.tok.kind != .String {
        return "", false, false
    }
    value, _, err := strconv.unquote_string(lit.tok.text, context.temp_allocator)
    if err != nil {
        diag_node(c, .E_STRING, e, "invalid Odin string literal: %v", err)
        return "", true, false
    }
    return value, true, true
}

@(private)
collection_rune :: proc(c: ^Ctx, lit: ^ast.Basic_Lit, hint: Type, sp: Source_Span) -> ^Expr {
    value, _, err := strconv.unquote_string(lit.tok.text, context.temp_allocator)
    if err != nil || value == "" {
        diag(c, .E_STRING, sp, "invalid Odin rune literal")
        return invalid_expr(c, sp)
    }
    scalar, width := utf8.decode_rune_in_string(value)
    if width != len(value) {
        diag(c, .E_STRING, sp, "rune literal must encode one Unicode scalar")
        return invalid_expr(c, sp)
    }
    kind := hint.int_kind if hint.kind == .Int else .I32
    if !in_range(kind, i128(scalar)) {
        diag(c, .E_CONST_RANGE, sp, "rune does not fit %s", int_name(kind))
        return invalid_expr(c, sp)
    }
    return collection_int(c, kind, i128(scalar), sp)
}

@(private)
collection_concat :: proc(c: ^Ctx, n: ^ast.Binary_Expr, sp: Source_Span) -> ^Expr {
    left, left_lit, left_ok := collection_text(c, n.left)
    right, right_lit, right_ok := collection_text(c, n.right)
    if !left_lit && !right_lit {
        return nil
    }
    if !left_ok || !right_ok || len(left) > COLLECTION_STRING_LIMIT || len(right) > COLLECTION_STRING_LIMIT - len(left) {
        diag(c, .E_STRING, sp, "string addition requires two literals totalling at most %d bytes", COLLECTION_STRING_LIMIT)
        return invalid_expr(c, sp)
    }
    bytes: [COLLECTION_STRING_LIMIT]u8
    copy(bytes[:], left)
    copy(bytes[len(left):], right)
    return collection_bytes_literal(c, string(bytes[:len(left) + len(right)]), sp)
}

@(private)
collection_byte_compare :: proc(c: ^Ctx, op: Binary_Op, left, right: ^Expr, sp: Source_Span) -> ^Expr {
    if collection_layout(c, left.type).kind != .Bytes || collection_layout(c, right.type).kind != .Bytes ||
       (op != .Eq && op != .Ne) {
        diag(c, .E_STRING, sp, "byte strings support equality, inequality and literal concatenation")
        return invalid_expr(c, sp)
    }
    left_len := collection_byte_part(c, left, 0, sp)
    right_len := collection_byte_part(c, right, 0, sp)
    equal := build_binary(c, .Eq, left_len, right_len, sp, {})
    limit := COLLECTION_STRING_LIMIT
    if lit, ok := left_len.node.(Int_Lit); ok {
        limit = int(lit.value)
    }
    if lit, ok := right_len.node.(Int_Lit); ok {
        limit = min(limit, int(lit.value))
    }
    // All inactive bytes are zero, so comparing storage also compares the active bytes.
    for i in 0 ..< limit {
        bytes_equal := build_binary(c, .Eq, collection_byte_part(c, left, i + 1, sp), collection_byte_part(c, right, i + 1, sp), sp, {})
        equal = build_binary(c, .And, equal, bytes_equal, sp, {})
    }
    if op == .Ne {
        return new_expr(c, sp, type_bool(), Unary{op = .Not, operand = equal})
    }
    return equal
}

@(private)
collection_byte_part :: proc(c: ^Ctx, base: ^Expr, part: int, sp: Source_Span) -> ^Expr {
    if lit, ok := base.node.(Struct_Lit); ok {
        if part == 0 {
            return lit.fields[0].value
        }
        return lit.fields[1].value.node.(Array_Lit).elems[part - 1]
    }
    if part == 0 {
        return collection_field(c, base, 0, sp)
    }
    return collection_at(c, collection_field(c, base, 1, sp), collection_u32(c, part - 1, sp), sp)
}

// Copy a checked range into a zero-tailed bounded value. Bind each source
// bound once, then use the existing slice check before narrowing either bound.
@(private)
collection_snapshot :: proc(c: ^Ctx, base: ^Expr, slice: ^ast.Slice_Expr, t: Type, out: ^[dynamic]^Stmt, sp: Source_Span) -> ^Expr {
    if is_invalid(base) || t.kind == .Invalid {
        return invalid_expr(c, sp)
    }
    view := collection_subview(c, base, slice, sp)
    if is_invalid(view) {
        return view
    }
    range := view.node.(Slice_Expr)
    if range.low != nil {
        range.low = collection_tmp(c, out, range.low, sp)
    }
    if range.high != nil {
        range.high = collection_tmp(c, out, range.high, sp)
    }
    view.node = range
    length := collection_tmp(c, out, collection_length(c, view, sp), sp)
    low := collection_u32(c, 0, sp)
    if range.low != nil {
        low = new_expr(c, sp, type_int(.U32), Cast{range.low})
    }
    result := collection_tmp(c, out, zero_value(c, t, sp), sp)
    limit := collection_layout(c, t).count
    lower: i128
    literal_lower := slice.low == nil
    if slice.low != nil {
        lower, literal_lower = collection_literal_int(slice.low)
    }
    if slice.high != nil {
        if upper, literal_upper := collection_literal_int(slice.high); literal_upper && upper >= 0 {
            start := lower if literal_lower && lower >= 0 && lower <= upper else 0
            limit = int(min(i128(limit), upper - start))
        }
    }
    for i in 0 ..< limit {
        index := collection_u32(c, i, sp)
        active := build_binary(c, .Lt, index, length, sp, {})
        offset := build_binary(c, .Add, low, index, sp, {})
        copy_one: [dynamic]^Stmt
        collection_update(c, &copy_one, result, 1, index, collection_at(c, base, offset, sp), sp)
        push_stmt(c, out, sp, If_Stmt{active, copy_one[:], nil})
    }
    collection_update(c, out, result, 0, nil, length, sp)
    return result
}
