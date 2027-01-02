package pointer_fixture

State :: struct {
    digit, left, right: u32,
    linked: bool,
}
Link :: struct {
    next: ^Link,
    val: ^u32,
}

pair :: proc(first, second: ^u32) -> u32 {
    first^ = 7
    return second^
}

alias_effect :: proc(s: ^State, same: bool) -> u32 {
    a: u32 = 3
    b: u32 = 8
    first: ^u32 = &a
    second: ^u32 = &b
    if same {
        second = first
    }
    result := pair(first, second)
    s^ = State{42, a, b, true}
    return result
}

linked_write :: proc(s: ^State) -> u32 {
    x: u32 = 4
    y: u32 = 9
    a := Link{val = &x}
    b := Link{val = &y}
    a.next = &b
    copy := a
    copy.next.val^ = 12
    result := b.val^
    s^ = State{42, x, y, true}
    return result
}

dead_alias :: proc(s: ^State) -> u32 {
    s.digit = 42
    a := new(u32)
    copy := a
    free(a)
    return copy^
}

null_link :: proc(s: ^State) -> u32 {
    s.digit = 42
    p: ^Link
    return p.val^
}

double_free :: proc(s: ^State) {
    s.digit = 42
    a := new(u32)
    copy := a
    free(a)
    free(copy)
}
