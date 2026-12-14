// expect: E_ADDRESS_OF
package fx

deref :: proc(x: i32) -> i32 {
    y := x
    p := &y
    return p^
}
