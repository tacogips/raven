package adv_case

// F6: `x = call(...)` of a state-update or borrowing call stores its result in the local `dest`. The borrow pass does
// not count that store as an access of x, so a live borrow `p := &x` keeps its stale copy and overwrites the result
// when it is written back. An ordinary assignment `x = 7` in the same position is E_BORROW_CONFLICT.

T :: struct {
    k: u32,
}

next :: proc(s: ^T) -> u32 {
    s.k += 1
    return 7
}

inc :: proc(p: ^u32) -> u32 {
    p^ += 1
    return 50
}

update_dest :: proc(s: ^T) -> u32 {
    x: u32 = 1
    p := &x
    x = next(s)
    p^ += 1
    return x
}

borrow_dest :: proc() -> u32 {
    x: u32 = 1
    y: u32 = 5
    p := &x
    x = inc(&y)
    p^ += 1
    return x
}

// the borrow's last use is before the call: its write-back is still emitted after the call (before `return x`)
after_borrow :: proc(s: ^T) -> u32 {
    x: u32 = 1
    p := &x
    p^ += 1
    x = next(s)
    return x
}

// control: a read of x ends the borrow (and writes it back) before the call
read_first :: proc(s: ^T) -> u32 {
    x: u32 = 1
    p := &x
    p^ += 1
    y := x
    x = next(s)
    return x * 10 + y
}
