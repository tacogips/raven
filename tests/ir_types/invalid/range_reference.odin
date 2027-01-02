package invalid

bad :: proc(xs: []int) {
    for &x in xs { x = 1 }
}
