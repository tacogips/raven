package adv_case

// F7: the disjointness check trusts a dominating fact `i != j` as long as neither local is "assigned". The set of
// assigned locals is computed before the borrow pass inserts its Borrow_Writeback statements, so a local that only
// changes through a scoped borrow (`q := &i; q^ = j`) still counts as stable. `&a[i]` and `&a[j]` are then accepted
// as disjoint although they are the same element, and the two copies of the Borrow_Call lose one update.

add_both :: proc(p, q: ^u32) {
    p^ += 1
    q^ += 10
}

stale :: proc(a: ^[4]u32, i0, j: u32) {
    i := i0
    if i != j {
        q := &i
        q^ = j
        add_both(&a[i], &a[j])
    }
}

stale_lt :: proc(a: ^[4]u32, i0, j: u32) {
    i := i0
    if i < j {
        q := &i
        q^ += j - i0
        add_both(&a[i], &a[j])
    }
}

// control: the fact holds
fresh :: proc(a: ^[4]u32, i, j: u32) {
    if i != j {
        add_both(&a[i], &a[j])
    }
}
