package names

import "raven:spec"

// Source names that look like the names the emitters generate themselves.

Rec :: struct {
    st:    u32,
    done:  bool,
    fault: u32,
    ret:   [2]u32,
}

// a shadowing local is renamed NAME_<id>; a user local may already have that name
dup2 :: proc(a: u32) -> u32 {
    x := a + 1
    x_2 := a + 2
    {
        x := a + 100
        x_2 += x
    }
    return x * 1000 + x_2
}

dup4 :: proc(a: u32) -> u32 {
    x := a + 1
    x_4 := a + 2
    {
        x := a + 100
        x_4 += x
    }
    return x * 1000 + x_4
}

hyp :: proc(n: u32) -> u32 {
    h: u32 = 5
    rem: u32 = 1
    i: u32 = 0
    for i < n {
        spec.decreases(n - i)
        spec.bound(8)
        h += i
        rem += h
        i += 1
    }
    return h * 100 + rem
}

frame :: proc(done: u32, fault: u32, ret: u32, st: u32, flow: u32) -> u32 {
    acc: [2]u32
    acc[0] = done + fault
    acc[1] = ret + st + flow
    return acc[0] * 3 + acc[1]
}

upd :: proc(st: ^Rec, state_in: u32, o1_x: u32) -> u32 {
    st.st += state_in
    st.done = st.st > 5
    st.fault = o1_x
    st.ret[1] = st.st + st.fault
    return st.ret[1] + st.ret[0]
}
