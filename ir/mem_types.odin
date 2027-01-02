package ir

// A failed predicate stops the working transaction before any later cleanup.
Memory_Check :: struct {
    condition: ^Expr, // lifetime: module arena owns the predicate
    fault: Fault_Kind,
    obligation: Obligation_Kind,
    owner: int, // backing local ID within the procedure
}

@(private)
MEM_CELLS :: 8

@(private)
Mem_Kind :: enum { Pointer, Slice, Dynamic }

@(private)
Mem_Owner :: struct {
    kind: Mem_Kind,
    storage: int,
    alive: int,
    length: int,
    capacity: int,
    nil_pointer: bool,
    span: Source_Span,
}

@(private)
module_has_memory :: proc(m: ^Module) -> bool {
    for &pd in m.procs {
        if pd.has_memory {
            return true
        }
    }
    return false
}
