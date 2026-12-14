package adv_case

down :: proc(p: ^u32) {
    if p^ > 0 {
        p^ -= 1
        down(p)
    }
}
