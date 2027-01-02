package ir

import "core:odin/ast"

@(private)
collection_u32 :: proc(c: ^Ctx, n: int, sp: Source_Span) -> ^Expr {
    return collection_int(c, .U32, i128(n), sp)
}

@(private)
collection_index_operand :: proc(c: ^Ctx, ast_index: ^ast.Expr) -> ^Expr {
    e := lower_expr(c, ast_index, {})
    if !is_invalid(e) && is_untyped(e) && untyped_value(e) < 0 {
        return coerce(c, e, type_int(.I64))
    }
    if is_untyped(e) {
        return coerce(c, e, type_int(.U64))
    }
    if !is_invalid(e) && e.type.kind != .Int {
        diag(c, .E_TYPE_MISMATCH, e.span, "collection index must be a fixed-width integer")
        return invalid_expr(c, e.span)
    }
    return e
}

// Compare at full width before lowering to the internal u32 index.
@(private)
collection_index_check :: proc(c: ^Ctx, index, length: ^Expr, out: ^[dynamic]^Stmt, sp: Source_Span) -> ^Expr {
    if is_invalid(index) || is_invalid(length) {
        return invalid_expr(c, sp)
    }
    kind := index.type.int_kind
    nonnegative := collection_bool(c, true, sp)
    if int_signed(kind) {
        nonnegative = build_binary(c, .Ge, index, collection_int(c, kind, 0, sp), sp, {})
    }
    wide_index := new_expr(c, sp, type_int(.U64), Cast{index})
    wide_length := new_expr(c, sp, type_int(.U64), Cast{length})
    under := build_binary(c, .Lt, wide_index, wide_length, sp, {})
    valid := build_binary(c, .And, nonnegative, under, sp, {})
    collection_tmp(c, out, collection_guard(c, .RequireIndex, valid, sp), sp)
    return new_expr(c, sp, type_int(.U32), Cast{index})
}

@(private)
collection_array_append :: proc(c: ^Ctx, dest: ^Expr, layout: Collection_Layout, arg: ^ast.Expr, out: ^[dynamic]^Stmt, sp: Source_Span) {
    value := collection_tmp(c, out, coerce(c, lower_expr(c, arg, layout.elem), layout.elem), sp)
    if is_invalid(value) {
        return
    }
    n := collection_tmp(c, out, collection_field(c, dest, 0, sp), sp)
    available := build_binary(c, .Lt, n, collection_u32(c, layout.count, sp), sp, {})
    collection_tmp(c, out, collection_guard(c, .RequireCapacity, available, sp), sp)
    collection_update(c, out, dest, 1, n, value, sp)
    collection_update(c, out, dest, 0, nil, build_binary(c, .Add, n, collection_u32(c, 1, sp), sp, {}), sp)
}

@(private)
collection_array_remove :: proc(c: ^Ctx, dest: ^Expr, layout: Collection_Layout, arg: ^ast.Expr, ordered: bool, out: ^[dynamic]^Stmt, sp: Source_Span) -> ^Expr {
    n := collection_tmp(c, out, collection_field(c, dest, 0, sp), sp)
    pos: ^Expr
    if arg != nil {
        pos = collection_tmp(c, out, collection_index_operand(c, arg), sp)
        pos = collection_index_check(c, pos, n, out, sp)
        if is_invalid(pos) {
            return pos
        }
    } else {
        nonempty := build_binary(c, .Gt, n, collection_u32(c, 0, sp), sp, {})
        collection_tmp(c, out, collection_guard(c, .RequireIndex, nonempty, sp), sp)
    }
    last := collection_tmp(c, out, build_binary(c, .Sub, n, collection_u32(c, 1, sp), sp, {}), sp)
    items := collection_field(c, dest, 1, sp)
    if pos == nil {
        pos = last
    }
    value := collection_tmp(c, out, collection_at(c, items, pos, sp), sp)
    if arg != nil && ordered {
        for i in 0 ..< layout.count - 1 {
            index := collection_u32(c, i, sp)
            next := collection_u32(c, i + 1, sp)
            in_suffix := build_binary(c, .Le, pos, index, sp, {})
            has_next := build_binary(c, .Lt, next, n, sp, {})
            arm: [dynamic]^Stmt
            collection_update(c, &arm, dest, 1, index, collection_at(c, items, next, sp), sp)
            push_stmt(c, out, sp, If_Stmt{build_binary(c, .And, in_suffix, has_next, sp, {}), arm[:], nil})
        }
    } else if arg != nil {
        collection_update(c, out, dest, 1, pos, collection_at(c, items, last, sp), sp)
    }
    collection_update(c, out, dest, 1, last, zero_value(c, layout.elem, sp), sp)
    collection_update(c, out, dest, 0, nil, last, sp)
    return value
}

// A sequence is decoded only for len, indexing or further slicing. User calls and
// ordinary local declarations cannot capture the backing storage of an owned value.
@(private)
collection_sequence :: proc(c: ^Ctx, source: ^ast.Expr) -> (base: ^Expr, handled: bool) {
    if !collection_direct(c) {
        return nil, false
    }
    sp := node_span(c, source)
    if loc, layout, owned := collection_local(c, source); owned {
        ref := collection_owner_ref(c, loc, layout, sp)
        if layout.kind == .Map {
            return ref, true
        }
        return collection_live_items(c, ref, sp), true
    }
    if slice, ok := ast.unparen_expr(source).derived_expr.(^ast.Slice_Expr); ok {
        inner, known := collection_sequence(c, slice.expr)
        if known {
            return collection_subview(c, inner, slice, sp), true
        }
    }
    if view := collection_field_view(c, source); view != nil {
        return view, true
    }
    return nil, false
}

@(private)
collection_subview :: proc(c: ^Ctx, base: ^Expr, n: ^ast.Slice_Expr, sp: Source_Span) -> ^Expr {
    if is_invalid(base) {
        return base
    }
    if n.interval.text != ":" || (base.type.kind != .Array && base.type.kind != .Slice) {
        diag(c, .E_SLICE, sp, "bounded views require a sequence and a half-open slice")
        return invalid_expr(c, sp)
    }
    low, high: ^Expr
    if n.low != nil {
        low = collection_index_operand(c, n.low)
        if is_invalid(low) {
            return low
        }
    }
    if n.high != nil {
        high = collection_index_operand(c, n.high)
        if is_invalid(high) {
            return high
        }
    }
    t, ok := type_slice(base.type.elem^, c.m.alloc)
    if !ok {
        return refused_expr(c, sp)
    }
    return new_expr(c, sp, t, Slice_Expr{base, low, high, {.Slice_Bounds}})
}
