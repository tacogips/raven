package fx

// Odin names that the extractor itself uses: frame fields, temporaries,
// helper names, Quint keywords. All must survive renaming without capture.
st :: struct {
    done:  i32,
    fault: bool,
    ret:   i32,
    st:    i32,
    val:   i32,
    l1_x:  i32,
}

f0 :: 11
t1 :: i32(13)
e2 :: 17
u_f9 :: 19

wrap_i32 :: proc(x: i32) -> i32 {
    return x + f0
}

div_trunc :: proc(a, b: i32) -> i32 {
    return a - b
}

fault :: proc(done: i32, ret: i32, state_in: i32) -> i32 {
    f1 := done / ret
    t2 := f1 + state_in
    l3_f1 := t2 * 2
    return div_trunc(l3_f1, wrap_i32(done)) + t1 + e2 + u_f9
}

done :: proc(state_in: ^st, val: i32, u_val: i32, f0: i32) -> i32 {
    ret := state_in.ret + val
    state_in.done = ret - u_val
    state_in.fault = !state_in.fault
    state_in.st = fault(ret, 3, f0)
    state_in.l1_x += state_in.val
    return state_in.st % 7
}

module :: proc(all: bool, any: bool, match: i32, def: i32) -> i32 {
    if all && !any {
        return match
    }
    return def
}
