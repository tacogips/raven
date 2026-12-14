package corpus

start :: proc(j: ^Job, work: u8) {
    if j.phase == .Idle && work > 0 {
        j.phase = .Busy
        j.left = work
    }
}

tick :: proc(j: ^Job) -> bool {
    if j.phase != .Busy {
        return false
    }
    j.left -= 1
    if j.left == 0 {
        j.phase = .Done
    }
    return true
}

finished :: proc(j: Job) -> bool {
    return j.phase == .Done
}
