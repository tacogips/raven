#+feature using-stmt
package corpus

S :: struct { a: u8 }
Inner :: struct { b: u8 }
Outer :: struct { using inner: Inner }

f :: proc(s: ^S) {
    defer s.a = 0
}

g :: proc(x: u8) -> u8 {
    y: u8 = u8(context.user_index)
    return x + y
}

h :: proc(s: ^S) {
    using s
}

// expect: E_USING 6:25
// expect: E_DEFER 9:5
// expect: E_CONTEXT 13:16
// expect: E_USING 18:5
