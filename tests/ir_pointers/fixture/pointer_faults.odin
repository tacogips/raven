package pointer_fixture

release_cell :: proc(p: ^u32) {
    free(p)
}

dead_helper :: proc(s: ^State) -> u32 {
    s.digit = 42
    a := new(u32)
    alias := a
    release_cell(a)
    hold := new(u32)
    defer free(hold)
    return alias^
}

dead_write :: proc(s: ^State) {
    s.digit = 42
    a := new(u32)
    alias := a
    free(a)
    alias^ = 1
}

null_chain :: proc(s: ^State) -> u32 {
    s.digit = 42
    a := new(Node)
    return a.next.val^
}

null_explicit :: proc(s: ^State) -> u32 {
    s.digit = 42
    p: ^u32
    return p^
}

double_free_field :: proc(s: ^State) {
    s.digit = 42
    a := new(u32)
    box := Node{val = a}
    free(a)
    free(box.val)
}

stale_next :: proc(s: ^State) -> u32 {
    s.digit = 42
    a := new(Node)
    b := new(Node)
    a.next = b
    free(b)
    return a.next.val^
}

lost_reference :: proc(s: ^State) {
    s.digit = 42
    a := new(u32)
    a = nil
    free(a)
}
