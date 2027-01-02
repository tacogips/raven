package memory_fixture

import "raven:spec"

cleanup_void :: proc(s: ^State) {
    s.digit = 0
    defer push_digit(s, 1)
    defer push_digit(s, 2)
    {
        defer push_digit(s, 3)
    }
}

late_operand :: proc(s: ^State, skip: bool) {
    s.digit = 0
    if skip {
        return
    }
    d: u32 = 4
    defer push_digit(s, d)
    d = 7
}

iteration_cleanup :: proc(s: ^State) {
    s.digit = 0
    defer push_digit(s, 9)
    for i in u32(1)..<4 {
        spec.bound(3)
        item := new(u32)
        defer free(item)
        item^ = i
        saved := item^
        defer push_digit(s, saved)
        if i == 1 {
            continue
        }
        break
    }
}

nested :: proc(s: ^State) -> u32 {
    defer push_digit(s, 1)
    return released(s)
}

slice_cells :: proc() -> u32 {
    a := make([]u32, 8)
    defer delete(a)
    a[0] = 5
    a[7] = a[0]
    copied := a[7]
    return copied + u32(len(a))
}

resize_cells :: proc() -> u32 {
    a := make([dynamic]u32, 2)
    defer delete(a)
    a[0] = 5
    a[1] = 9
    {
        defer {
            resize(&a, 3)
            a[2] = 0
        }
        resize(&a, 1)
    }
    x := a[0]
    y := a[1]
    z := a[2]
    return x*1000 + y*100 + z*10 + u32(cap(a))
}

empty :: proc() -> u32 {
    a := make([]u32, 0)
    delete(a)
    delete(a)
    p: ^u32 = nil
    free(p)
    return u32(len(a))
}

branch_slots :: proc(choice: bool) -> u8 {
    if choice {
        a := new(u8)
        defer free(a)
        a^ = 5
        return a^
    }
    a := new(u8)
    defer free(a)
    a^ = 9
    return a^
}
