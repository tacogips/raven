package ir

@(private)
collection_guard_fault :: proc(builtin: Builtin) -> Fault_Kind {
    switch builtin {
    case .RequireContract: return .Contract_Precondition
    case .RequireTag:      return .Type_Assertion
    case .RequireCapacity: return .Capacity_Exceeded
    case .RequireIndex:    return .Index_OOB
    case .RequireSlice:    return .Slice_OOB
    case .Min, .Max, .Clamp: return .None
    }
    return .None
}

// The argument list and expression belong to the module arena.
@(private)
collection_guard :: proc(c: ^Ctx, builtin: Builtin, cond: ^Expr, sp: Source_Span) -> ^Expr {
    args, err := make([]^Expr, 1, c.m.alloc)
    if err != nil {
        return refused_expr(c, sp)
    }
    args[0] = cond
    return new_expr(c, sp, type_bool(), Builtin_Call{builtin, args})
}
