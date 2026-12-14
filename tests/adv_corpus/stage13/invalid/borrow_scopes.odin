package corpus

S :: struct {
    a:   u32,
    b:   u32,
    arr: [4]u32,
}

swap :: proc(a, b: ^u32) {
    a^, b^ = b^, a^
}

bump :: proc(s: ^S) {
    s.a += 1
}

access_while_live :: proc(s: ^S) {
    p := &s.a
    s.a = 1
    p^ += 1
}

read_while_live :: proc(s: ^S) -> u32 {
    p := &s.a
    p^ += 1
    x := s.a
    p^ += 1
    return x
}

same_statement :: proc(s: ^S, i: u32) {
    slot := &s.arr[i]
    s.arr[i] = slot^ + 1
}

loop_reuses_borrow :: proc(s: ^S) {
    slot := &s.arr[0]
    for i in u32(0) ..< 3 {
        s.arr[0] += 1
        slot^ += 1
    }
}

call_on_live_borrow :: proc(s: ^S) {
    p := &s.a
    swap(&s.a, &s.b)
    p^ += 1
}

state_call_on_live_borrow :: proc(s: ^S) {
    p := &s.a
    bump(s)
    p^ += 1
}

unproved_siblings :: proc(s: ^S, i, j: u32) {
    p := &s.arr[i]
    q := &s.arr[j]
    p^ += q^
}

// expect: E_BORROW_CONFLICT 19:5
// expect: E_BORROW_CONFLICT 26:5
// expect: E_BORROW_CONFLICT 33:5
// expect: E_BORROW_CONFLICT 38:5
// expect: E_BORROW_CONFLICT 46:5
// expect: E_BORROW_CONFLICT 52:5
// expect: E_BORROW_CONFLICT 58:5
