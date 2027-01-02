package ir

import "core:fmt"
import "core:odin/ast"
import "core:unicode/utf8"

@(private = "file")
stdlib_view_base :: proc(c: ^Ctx, call: Stdlib_Call, operand: ^ast.Expr) -> ^Expr {
    view, sliced := ast.unparen_expr(operand).derived_expr.(^ast.Slice_Expr)
    if !sliced || view.low != nil || view.high != nil || view.interval.text != ":" {
        return stdlib_call_error(c, call, "expected a full view a[:] of a local byte array")
    }
    base := stdlib_local(c, call, view.expr)
    if is_invalid(base) do return base
    local, named := base.node.(Local_Ref)
    t := base.type
    if !named || c.m.procs[c.fn.pi].locals[local.id].is_param ||
       t.kind != .Array || t.nominal != "" || t.elem == nil ||
       t.array_len < 1 || t.array_len > 16 || !types_equal(t.elem^, type_int(.U8)) {
        return stdlib_call_error(c, call, "expected an addressable local [1..16]u8 array")
    }
    if c.fn.collection_protected[local.id] == .View {
        diag(c, .E_SLICE_FIELD, call.span, "a frozen snapshot owner cannot lend another view")
        return invalid_expr(c, call.span)
    }
    return base
}

@(private = "file")
stdlib_contains_tree :: proc(c: ^Ctx, base, needle: ^Expr, start, end: int, sp: Source_Span) -> ^Expr {
    if end - start == 1 {
        item := collection_at(c, base, collection_u32(c, start, sp), sp)
        return build_binary(c, .Eq, item, needle, sp, {})
    }
    mid := start + (end - start) / 2
    left := stdlib_contains_tree(c, base, needle, start, mid, sp)
    right := stdlib_contains_tree(c, base, needle, mid, end, sp)
    return build_binary(c, .Or, left, right, sp, {})
}

@(private)
lower_stdlib_slice :: proc(c: ^Ctx, call: Stdlib_Call, contains: bool) -> ^Expr {
    left := stdlib_view_base(c, call, call.node.args[0])
    if is_invalid(left) do return left
    sp := call.span
    if contains {
        needle := stdlib_local(c, call, call.node.args[1])
        if is_invalid(needle) do return needle
        if !types_equal(needle.type, type_int(.U8)) {
            return stdlib_call_error(c, call, "expected a u8 needle")
        }
        return stdlib_contains_tree(c, left, needle, 0, left.type.array_len, sp)
    }
    right := stdlib_view_base(c, call, call.node.args[1])
    if is_invalid(right) do return right
    if left.type.array_len != right.type.array_len {
        // Retain both reads for the regular borrow checker. The lengths are fixed and unequal.
        return build_binary(c, .Eq, collection_length(c, left, sp), collection_length(c, right, sp), sp, {})
    }
    return lower_value_equality(c, .Eq, left, right, sp)
}

// lifetime: decoded text borrows the syntax or load scratch arena through this call.
@(private = "file")
stdlib_literal_text :: proc(c: ^Ctx, call: Stdlib_Call, index: int) -> (string, ^Expr) {
    text, literal, valid := collection_text(c, call.node.args[index])
    if !literal do return "", stdlib_call_error(c, call, "expected a string literal")
    if !valid do return "", invalid_expr(c, call.span)
    if len(text) > COLLECTION_STRING_LIMIT {
        diag(c, .E_STRING, call.span, "%s.%s: string literal exceeds %d bytes",
            call.pkg.name, call.member, COLLECTION_STRING_LIMIT)
        return "", invalid_expr(c, call.span)
    }
    return text, nil
}

@(private)
lower_stdlib_affix :: proc(c: ^Ctx, call: Stdlib_Call, prefix: bool) -> ^Expr {
    base := stdlib_local(c, call, call.node.args[0])
    if is_invalid(base) do return base
    if base.type.nominal != "" || collection_layout(c, base.type).kind != .Bytes {
        return stdlib_call_error(c, call, "expected a bounded local string")
    }
    affix, failure := stdlib_literal_text(c, call, 1)
    if failure != nil do return failure
    sp := call.span
    length := collection_byte_part(c, base, 0, sp)
    size := collection_u32(c, len(affix), sp)
    enough := build_binary(c, .Ge, length, size, sp, {})
    if len(affix) == 0 do return enough

    items := collection_field(c, base, 1, sp)
    if is_invalid(length) || is_invalid(size) || is_invalid(items) do return invalid_expr(c, sp)
    offset := size // lifetime: offset and the array expression belong to the module arena.
    if prefix || len(affix) == COLLECTION_STRING_LIMIT {
        offset = collection_u32(c, 0, sp)
    } else {
        // The length guard makes the subtraction and all subsequent indices fit u32.
        offset = new_expr(c, sp, type_int(.U32), Binary{op = .Sub, left = length, right = size, mode = .Wrap})
    }

    chunk := ""
    if len(affix) >= 2 * AFFIX_CHUNK {
        chunk = stdlib_affix_helper(c, items.type, sp)
        if chunk == "" do return invalid_expr(c, sp)
    }
    matches := stdlib_affix_tree(c, items, offset, affix, chunk, 0, len(affix), sp)
    return build_binary(c, .And, enough, matches, sp, {})
}

@(private = "file")
AFFIX_CHUNK :: 4

// A regular IR procedure bounds the size of each comparison tree in the
// emitted models. A separate helper per source call preserves fault spans.
@(private = "file")
stdlib_affix_helper :: proc(c: ^Ctx, array_type: Type, sp: Source_Span) -> string {
    name := intern(c, fmt.tprintf("RvnValueEq%d", len(c.equality_helpers)))
    if c.m.refused do return ""
    helper := Proc_Decl{name = name, span = sp, kind = .Pure, mode = .Wrap,
        param_count = 2 + AFFIX_CHUNK, has_result = true, result = type_bool(), valid = true}
    names := [2 + AFFIX_CHUNK]string{"bytes", "start", "first", "second", "third", "fourth"}
    for label, id in names {
        t := type_int(.U8)
        switch id {
        case 0: t = array_type
        case 1: t = type_int(.U32)
        }
        if n, err := append(&helper.locals, Local{id, label, t, true, false}); n != 1 || err != nil {
            c.m.refused = true
            return ""
        }
        if n, err := append(&helper.param_modes, Param_Mode.Value); n != 1 || err != nil {
            c.m.refused = true
            return ""
        }
    }
    items := new_expr(c, sp, array_type, Local_Ref{0, names[0]})
    start := new_expr(c, sp, type_int(.U32), Local_Ref{1, names[1]})
    matches := new_expr(c, sp, type_bool(), Bool_Lit{true})
    for i in 0 ..< AFFIX_CHUNK {
        index := stdlib_affix_index(c, start, i, sp)
        actual := collection_at(c, items, index, sp)
        expected := new_expr(c, sp, type_int(.U8), Local_Ref{i + 2, names[i + 2]})
        matches = build_binary(c, .And, matches, build_binary(c, .Eq, actual, expected, sp, {}), sp, {})
    }
    body: [dynamic]^Stmt
    if is_invalid(matches) || !push_stmt(c, &body, sp, Return_Stmt{matches}) do return ""
    helper.body = body[:]
    if n, err := append(&c.equality_helpers, helper); n != 1 || err != nil {
        c.m.refused = true
        return ""
    }
    return name
}

@(private = "file")
stdlib_affix_index :: proc(c: ^Ctx, offset: ^Expr, i: int, sp: Source_Span) -> ^Expr {
    if i == 0 do return offset
    if literal, constant := offset.node.(Int_Lit); constant && literal.value == 0 {
        return collection_u32(c, i, sp)
    }
    displacement := collection_u32(c, i, sp)
    if is_invalid(offset) || is_invalid(displacement) do return invalid_expr(c, sp)
    return new_expr(c, sp, type_int(.U32), Binary{op = .Add, left = offset, right = displacement, mode = .Wrap})
}

@(private = "file")
stdlib_affix_tree :: proc(c: ^Ctx, items, offset: ^Expr, affix, chunk: string, start, end: int, sp: Source_Span) -> ^Expr {
    count := end - start
    if chunk != "" && count == AFFIX_CHUNK {
        // lifetime: the module arena owns the argument array and each expression.
        args, err := make([]^Expr, 2 + AFFIX_CHUNK, c.m.alloc)
        if err != nil {
            c.m.refused = true
            return invalid_expr(c, sp)
        }
        args[0] = items
        args[1] = stdlib_affix_index(c, offset, start, sp)
        if is_invalid(args[1]) do return args[1]
        for i in 0 ..< AFFIX_CHUNK {
            byte_value := collection_int(c, .U8, i128(affix[start + i]), sp)
            if is_invalid(byte_value) do return byte_value
            args[i + 2] = byte_value
        }
        record_callee(c, chunk, sp)
        return new_expr(c, sp, type_bool(), Call{chunk, args})
    }
    if count == 1 {
        actual := collection_at(c, items, stdlib_affix_index(c, offset, start, sp), sp)
        expected := collection_int(c, .U8, i128(affix[start]), sp)
        return build_binary(c, .Eq, actual, expected, sp, {})
    }
    mid := start + count / 2
    left := stdlib_affix_tree(c, items, offset, affix, chunk, start, mid, sp)
    right := stdlib_affix_tree(c, items, offset, affix, chunk, mid, end, sp)
    return build_binary(c, .And, left, right, sp, {})
}

@(private)
lower_stdlib_runes :: proc(c: ^Ctx, call: Stdlib_Call) -> ^Expr {
    text, failure := stdlib_literal_text(c, call, 0)
    if failure != nil do return failure
    if !utf8.valid_string(text) {
        diag(c, .E_STRING, call.span, "%s.%s: expected a valid UTF-8 literal", call.pkg.name, call.member)
        return invalid_expr(c, call.span)
    }
    count: i128
    for i in 0 ..< len(text) {
        if (text[i] & 0xc0) != 0x80 do count += 1
    }
    t := word_type(c, "int", call.span)
    if t.kind == .Invalid do return invalid_expr(c, call.span)
    return new_expr(c, call.span, t, Int_Lit{count})
}
