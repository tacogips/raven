package collections

RAVEN_SLICE_CAP :: u32(4)
Choice :: union {u8, bool}
Non_Nil :: union #no_nil {bool, u8}
Maybe_Byte :: union {u8}
Box :: struct {xs: []u8}
State :: struct {mark: u8}

union_select :: proc(k: u8) -> u8 {
    u: Choice
    if k == 0 { u = false }
    if k == 1 { u = u8(0) }
    switch v in u {
    case nil: return 3
    case bool:
        if v { return 1 }
        return 2
    case u8: return v
    case: return 99
    }
}

no_nil :: proc() -> bool {
    u: Non_Nil = false
    first := u.(bool)
    u = u8(3)
    v := u.(u8)
    return !first && v == 3
}

union_pair :: proc() -> u8 {
    u: Choice = false
    v, ok := u.(u8)
    if ok { return 9 }
    return v
}

assert_fault :: proc(s: ^State) -> u8 {
    s.mark = 99
    u: Choice = false
    return u.(u8)
}

optional :: proc(d: u8) -> u8 {
    u: Maybe_Byte = u8(0)
    v := u.? or_else (u8(10) / d)
    return v
}

optional_return :: proc(s: ^State) -> bool {
    s.mark = 5
    u: Maybe_Byte
    v := u.? or_return
    s.mark = v
    return true
}

strings :: proc() -> bool {
    s: string = "é\x00"
    cut := s[1:2]
    empty := s[3:3]
    joined := "a" + "b"
    c: rune = 'é'
    return u8(len(s)) == 3 && s[0] == 195 && s[1] == 169 && s[2] == 0 &&
        cut == "\xa9" && joined == "ab" && u8(len(empty)) == 0 && c == 233
}

string_fault :: proc(s: ^State) -> u8 {
    s.mark = 99
    text := `abc`
    cut := text[0:4]
    return u8(len(cut))
}

unordered_tail :: proc() -> u8 {
    a := make([dynamic]u8, 0, 3)
    append(&a, 2)
    append(&a, 5)
    append(&a, 7)
    unordered_remove(&a, 0)
    tail := pop(&a)
    delete(a)
    return tail
}

dynamic_reuse :: proc() -> bool {
    a := make([dynamic]u8, 0, 3)
    append(&a, 4)
    append(&a, 6)
    a[1] = 8
    cut := a[1:2][0]
    length := u8(len(a[1:]))
    clear(&a)
    append(&a, 3)
    cap_value := u8(cap(a))
    tail := pop(&a)
    delete(a)
    return cut == 8 && length == 1 && cap_value == 3 && tail == 3
}

append_fault :: proc(s: ^State) -> u8 {
    s.mark = 99
    a := make([dynamic]u8, 0, 1)
    append(&a, 2)
    append(&a, 5)
    n := u8(len(a))
    delete(a)
    return n
}

pop_fault :: proc(s: ^State) -> u8 {
    s.mark = 99
    a := make([dynamic]u8, 0, 1)
    v := pop(&a)
    delete(a)
    return v
}

wide_index_fault :: proc(s: ^State) -> u8 {
    s.mark = 99
    a := make([dynamic]u8, 0, 1)
    append(&a, 2)
    v := a[u64(4294967296)]
    delete(a)
    return v
}

remove_fault :: proc(s: ^State) -> u8 {
    s.mark = 99
    a := make([dynamic]u8, 0, 1)
    unordered_remove(&a, 0)
    delete(a)
    return 0
}

map_pair :: proc() -> u8 {
    m := make(map[u8]u8, 2)
    m[1] = 4
    m[3] = 0
    v, ok := m[2]
    w, found := m[3]
    delete(m)
    if ok || !found || w != 0 { return 99 }
    return v
}

map_reuse :: proc() -> bool {
    m := make(map[u8]u8, 2)
    m[1] = 4
    m[3] = 0
    delete_key(&m, 7)
    length := u8(len(m))
    delete_key(&m, 1)
    m[2] = 8
    v := m[2] or_else 77
    clear(&m)
    m[5] = 9
    w := m[5]
    delete(m)
    return length == 2 && v == 8 && w == 9
}

map_fallback :: proc(k: u8) -> u8 {
    m := make(map[u8]u8, 2)
    m[1] = 0
    v := m[k] or_else 9
    delete(m)
    return v
}

map_return :: proc(s: ^State, k: u8) -> bool {
    s.mark = 5
    m := make(map[u8]u8, 2)
    m[0] = 23
    v := m[k] or_return
    delete(m)
    s.mark = v
    return true
}

map_fault :: proc(s: ^State) -> u8 {
    s.mark = 99
    m := make(map[u8]u8, 2)
    m[3] = 0
    m[1] = 4
    m[2] = 8
    n := u8(len(m))
    delete(m)
    return n
}

view :: proc() -> bool {
    a := [3]u8{4, 6, 8}
    b := Box{xs = a[1:3]}
    return u8(len(b.xs)) == 2 && b.xs[0] == 6 && u8(len(b.xs[2:])) == 0
}

view_fault :: proc(s: ^State) -> u8 {
    s.mark = 99
    a := [3]u8{4, 6, 8}
    b := Box{xs = a[1:3]}
    return b.xs[2]
}
