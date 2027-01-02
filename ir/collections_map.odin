package ir

import "core:odin/ast"

@(private)
collection_map_find :: proc(c: ^Ctx, dest: ^Expr, layout: Collection_Layout, key: ^Expr, out: ^[dynamic]^Stmt, sp: Source_Span) -> (position, n, found: ^Expr) {
    n = collection_tmp(c, out, collection_field(c, dest, 0, sp), sp)
    position = collection_tmp(c, out, n, sp)
    keys := collection_field(c, dest, 2, sp)
    for i in 0 ..< layout.count {
        index := collection_u32(c, i, sp)
        active := build_binary(c, .Lt, index, n, sp, {})
        equal := build_binary(c, .Eq, collection_at(c, keys, index, sp), key, sp, {})
        body: [dynamic]^Stmt
        collection_store(c, &body, position, index, sp)
        push_stmt(c, out, sp, If_Stmt{build_binary(c, .And, active, equal, sp, {}), body[:], nil})
    }
    found = build_binary(c, .Lt, position, n, sp, {})
    return
}

@(private)
collection_map_lookup :: proc(c: ^Ctx, n: ^ast.Index_Expr, out: ^[dynamic]^Stmt) -> (value, present: ^Expr, handled: bool) {
    loc, layout, owned := collection_local(c, n.expr)
    if !owned || layout.kind != .Map {
        return nil, nil, false
    }
    sp := node_span(c, n)
    dest := collection_owner_ref(c, loc, layout, sp)
    key := collection_tmp(c, out, coerce(c, lower_expr(c, n.index, layout.key), layout.key), sp)
    if is_invalid(dest) || is_invalid(key) {
        bad := invalid_expr(c, sp)
        return bad, bad, true
    }
    position, _, found := collection_map_find(c, dest, layout, key, out, sp)
    value = collection_tmp(c, out, zero_value(c, layout.elem, sp), sp)
    hit: [dynamic]^Stmt
    collection_store(c, &hit, value, collection_at(c, collection_field(c, dest, 1, sp), position, sp), sp)
    push_stmt(c, out, sp, If_Stmt{found, hit[:], nil})
    return value, found, true
}

@(private)
collection_map_insert :: proc(c: ^Ctx, dest: ^Expr, layout: Collection_Layout, key, value: ^Expr, out: ^[dynamic]^Stmt, sp: Source_Span) {
    position, n, found := collection_map_find(c, dest, layout, key, out, sp)
    has_room := build_binary(c, .Lt, n, collection_u32(c, layout.count, sp), sp, {})
    allowed := build_binary(c, .Or, found, has_room, sp, {})
    collection_tmp(c, out, collection_guard(c, .RequireCapacity, allowed, sp), sp)
    miss: [dynamic]^Stmt
    collection_update(c, &miss, dest, 2, position, key, sp)
    collection_update(c, &miss, dest, 0, nil, build_binary(c, .Add, n, collection_u32(c, 1, sp), sp, {}), sp)
    push_stmt(c, out, sp, If_Stmt{found, nil, miss[:]})
    collection_update(c, out, dest, 1, position, value, sp)
}

@(private)
collection_map_delete :: proc(c: ^Ctx, dest: ^Expr, layout: Collection_Layout, key_node: ^ast.Expr, out: ^[dynamic]^Stmt, sp: Source_Span) {
    key := collection_tmp(c, out, coerce(c, lower_expr(c, key_node, layout.key), layout.key), sp)
    if is_invalid(key) {
        return
    }
    position, n, found := collection_map_find(c, dest, layout, key, out, sp)
    hit: [dynamic]^Stmt
    last := collection_tmp(c, &hit, build_binary(c, .Sub, n, collection_u32(c, 1, sp), sp, {}), sp)
    collection_update(c, &hit, dest, 1, position, collection_at(c, collection_field(c, dest, 1, sp), last, sp), sp)
    collection_update(c, &hit, dest, 2, position, collection_at(c, collection_field(c, dest, 2, sp), last, sp), sp)
    collection_update(c, &hit, dest, 1, last, zero_value(c, layout.elem, sp), sp)
    collection_update(c, &hit, dest, 2, last, zero_value(c, layout.key, sp), sp)
    collection_update(c, &hit, dest, 0, nil, last, sp)
    push_stmt(c, out, sp, If_Stmt{found, hit[:], nil})
}
