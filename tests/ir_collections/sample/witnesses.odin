package collections

ordered_head :: proc() -> u8 {
    a := make([dynamic]u8, 0, 3)
    append(&a, 2)
    append(&a, 5)
    append(&a, 7)
    ordered_remove(&a, 0)
    head := a[0]
    delete(a)
    return head
}

full_update :: proc() -> u8 {
    m := make(map[u8]u8, 2)
    m[3] = 0
    m[1] = 4
    m[3] = 8
    v := m[3]
    delete(m)
    return v
}
