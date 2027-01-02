package corpus

S :: struct {
    a:   u32,
    b:   u32,
    arr: [4]u32,
}

rebind :: proc(s: ^S) {
    p := &s.a
    p = &s.b
}

copy_pointer :: proc(s: ^S) {
    p := &s.a
    q := p
    q^ += 1
}

return_pointer :: proc(s: ^S) -> ^u32 {
    return &s.a
}

double_pointer :: proc(p: ^^u32) {
}

pointer_to_slice :: proc(p: ^[]u32) {
}

pointer_of_pointer_local :: proc(s: ^S) {
    p := &s.a
    q := &p
    q^ = nil
}

untyped_borrow :: proc(s: ^S) {
    p: ^u32 = &s.a
    p^ += 1
    r: [^]u32
}

// expect: E_BORROW_REBIND 11:5
// expect: E_BORROW_ALIAS 16:10
// expect: E_BORROW_ESCAPE 20:34
// expect: E_RAW_POINTER 24:28
// expect: E_RAW_POINTER 27:30
// expect: E_RAW_POINTER 32:11
// expect: E_RAW_POINTER 39:8
