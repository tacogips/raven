package invalid

bad :: proc(x: bool) -> bool {
    when x { return true } else { return false }
}
