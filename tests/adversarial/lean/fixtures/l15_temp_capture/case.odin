package fx

// The bodies use generated temporaries `t<N>` / `x<N>`. Value names of that
// form are renamed (`u_t1`), type names are not. After the call of `touch` the
// temporary `t1` holds the returned state, and `t1.A` is no longer the enum
// member but the field `A` of that state.

t1 :: enum u8 {
    B,
    A,
}

S :: struct {
    A: t1,
    n: i32,
}

touch :: proc(s: ^S) {
    s.n += 1
}

set_a :: proc(s: ^S) {
    touch(s)
    s.A = .A
}

// control: the same writes without a state-update call before them
set_plain :: proc(s: ^S) {
    s.n += 1
    s.A = .A
}
