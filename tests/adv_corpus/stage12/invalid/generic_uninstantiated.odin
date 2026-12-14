package corpus

// A generic that is never instantiated would keep its body out of every verified artifact, so it is
// an error. `Used` and `used_proc` are instantiated and not reported. Valid Odin.
// expect: E_GENERIC_UNINSTANTIATED 13:1
// expect: E_GENERIC_UNINSTANTIATED 17:1
// expect: E_GENERIC_UNINSTANTIATED 26:1

Used :: struct($T: typeid) {
    x: T,
}

Unused :: struct($T: typeid, $N: u32) {
    data: [N]T,
}

unused_proc :: proc(x: $T) -> T {
    return x
}

used_proc :: proc(x: $T) -> T {
    return x
}

// only reachable from another uninstantiated generic: reported too
helper :: proc(x: $T) -> T {
    return used_proc(x)
}

entry :: proc(x: u32) -> u32 {
    u: Used(u32)
    u.x = used_proc(x)
    return u.x
}
