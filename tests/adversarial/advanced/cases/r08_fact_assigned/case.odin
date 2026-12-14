package adv_case

add_both :: proc(p, q: ^u32) {
    p^ += 1
    q^ += 10
}

f :: proc(a: ^[4]u32, i0, j: u32) {
    i := i0
    if i != j {
        i = j
        add_both(&a[i], &a[j])
    }
}
