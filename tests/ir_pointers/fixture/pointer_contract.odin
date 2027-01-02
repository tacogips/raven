package pointer_fixture

Node :: struct {
    next: ^Node,
    val: ^u32,
}

write_then_read :: proc(first, second: ^u32) -> u32 {
    first^ = 7
    return second^
}

read_or_zero :: proc(p: ^u32) -> u32 {
    result: u32
    if nil != p {
        result = p^
    }
    return result
}

alias_checks :: proc(s: ^State, same: bool) -> u32 {
    a := new(u32)
    b := new(u32)
    a^ = 3
    b^ = 3
    different := a != b
    b^ = 8
    target := b
    if same {
        target = a
    }
    same_cell := a == target
    empty: ^u32
    nil_checks := empty == nil && nil == empty
    untouched := read_or_zero(empty)
    result: u32
    if same {
        result = write_then_read(a, target)
    } else {
        result = write_then_read(a, b)
    }
    s.digit = 42
    s.left = a^
    s.right = b^
    s.linked = different && nil_checks && untouched == 0 && same_cell == same
    free(a)
    free(b)
    return result
}

linked_cycle :: proc(s: ^State) -> u32 {
    a := new(Node)
    b := new(Node)
    x: u32 = 4
    y: u32 = 9
    default_next := a.next
    default_val := b.val
    a.next = b
    b.next = a
    a.val = &x
    b.val = &y
    copy := a^
    copy.next.val^ = 12
    cycle := a.next.next == a
    s.left = x
    s.right = y
    s.digit = 42
    result := b.val^
    a.next = nil
    b.next = nil
    broken_a := a.next
    broken_b := b.next
    s.linked = cycle && default_next == nil && default_val == nil && broken_a == nil && broken_b == nil
    free(a)
    free(b)
    return result
}

linked_heap :: proc() -> u32 {
    a := new(Node)
    b := new(Node)
    x := new(u32)
    y := new(u32)
    x^ = 4
    y^ = 9
    a^ = Node{next = b, val = x}
    b^ = Node{a, y}
    copy := a^
    copy.next.val^ = 12
    result := y^
    free(b.val)
    free(a.val)
    free(b)
    free(a)
    return result
}

stack_alias :: proc() -> u32 {
    x: u32 = 4
    a := &x
    b := a
    x = 5
    old := b^
    new_value := write_then_read(a, b)
    return old + new_value + x
}

stack_address_argument :: proc() -> u32 {
    x: u32 = 4
    stored := &x
    return write_then_read(stored, &x)
}

deferred_rebind :: proc() -> u32 {
    p := new(u32)
    alias := p
    p^ = 5
    defer free(p)
    p = new(u32)
    p^ = 7
    old := alias^
    free(alias)
    empty: ^u32
    free(empty)
    return p^ + old
}
