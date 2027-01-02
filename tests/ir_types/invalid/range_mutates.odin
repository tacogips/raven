package invalid

bad :: proc(xs: []int) -> int {
    total := 0
    for x in xs {
        xs[0] = 2
        total += x
    }
    return total
}
