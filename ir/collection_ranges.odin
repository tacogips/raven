package ir

import "core:odin/ast"

@(private)
lower_collection_range :: proc(c: ^Ctx, n: ^ast.Range_Stmt, out: ^[dynamic]^Stmt, span: Source_Span) {
    if n.label != nil {
        diag(c, .E_BRANCH_LABEL, span, "labelled collection ranges are not supported")
        return
    }
    if len(n.vals) < 1 || len(n.vals) > 2 {
        diag(c, .E_LOOP, span, "a collection range binds a value and an optional index")
        return
    }
    names: [2]string
    for v, i in n.vals {
        id, ok := v.derived_expr.(^ast.Ident)
        if !ok {
            diag_node(c, .E_LOOP, v, "reference iteration is not supported")
            return
        }
        names[i] = intern(c, id.name)
    }
    block, is_block := n.body.derived_stmt.(^ast.Block_Stmt)
    if !is_block {
        diag(c, .E_LOOP, span, "a collection range needs a block body")
        return
    }
    source := lower_expr(c, n.expr, Type{})
    if is_invalid(source) do return
    if source.type.kind != .Array && source.type.kind != .Slice {
        diag(c, .E_LOOP, span, "only integer intervals, fixed arrays and slice parameters can be ranged over")
        return
    }
    pd := &c.m.procs[c.fn.pi]
    if source.type.kind == .Slice {
        ref, ok := source.node.(Local_Ref)
        if !ok || !pd.locals[ref.id].is_param {
            diag(c, .E_LOOP, source.span, "collection iteration requires a slice parameter or a fixed array value")
            return
        }
    }
    if !push_scope(c) do return
    defer pop_scope(c)
    iterable := source
    if source.type.kind == .Array {
        iterable = capture_value(c, source, out, "_iterable")
        if is_invalid(iterable) do return
    }
    int_type := word_type(c, "int", span)
    if int_type.kind == .Invalid do return
    len_expr := new_expr(c, span, int_type, Len_Expr{iterable, {.Len_Range}})
    upper := capture_value(c, len_expr, out, "_end")
    cursor, ok := declare_temp(c, out, span, "_cursor", int_type, new_expr(c, span, int_type, Int_Lit{0}))
    if !ok || is_invalid(upper) do return
    index := new_expr(c, span, int_type, Local_Ref{cursor, "_cursor"})
    cond := new_expr(c, span, type_bool(), Binary{op = .Lt, left = index, right = upper})
    measure := new_expr(c, span, int_type, Binary{op = .Sub, left = upper, right = index, mode = .Wrap})

    // Headers run at the top of an iteration, before the value and index bindings.
    rest, header := parse_loop_header(c, block.stmts, false)
    body: [dynamic]^Stmt
    bind_ids := [2]int{-1, -1}
    for name, i in names[:len(n.vals)] {
        if name == "_" do continue
        item := index
        if i == 0 {
            item = new_expr(c, span, iterable.type.elem^, Index_Read{iterable, index, {.Index_Bounds}})
        }
        id, declared := declare_local(c, n.vals[i], name, item.type)
        if !declared || !push_stmt(c, &body, span, Local_Decl{id, item}) do return
        bind_ids[i] = id
    }
    if !lower_breakable(c, rest, &body, true) do return
    bw := Body_Writes{pd = pd}
    bw.locals.allocator = context.temp_allocator
    bw.declared.allocator = context.temp_allocator
    visit_stmts(body[:], &bw, bw_stmt_cb)
    walk_stmts(body[:], &bw, bw_expr_cb)
    for info in pd.borrows {
        if bw.declared[info.local] || bw.locals[info.local] do bw_mark_place(&bw, info.source)
    }
    for id in bind_ids {
        if id >= 0 && bw.locals[id] {
            diag(c, .E_LOOP, span, "collection range bindings cannot be assigned")
            return
        }
    }
    if !range_bound_stable(pd, source, &bw) {
        diag(c, .E_LOOP, source.span, "the collection may be modified by the range body")
        return
    }

    one := new_expr(c, span, int_type, Int_Lit{1})
    step := new_expr(c, span, int_type, Binary{op = .Add, left = index, right = one, mode = .Wrap})
    post: [dynamic]^Stmt
    if !push_stmt(c, &post, span, Assign{Place{root = .Local, local = cursor, type = int_type}, step}) do return
    bound := header.bound
    if bound.kind == .None && source.type.kind == .Array do bound = Loop_Bound{.Static_Range, u64(source.type.array_len)}
    push_stmt(c, out, span, For_Loop_Stmt{
        cond = cond, body = body[:], invariants = header.invariants[:],
        decreases = measure, bound = bound, post = post[:],
    })
}
