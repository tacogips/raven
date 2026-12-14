// expect: E_SWITCH_NON_EXHAUSTIVE
package fx

Lv :: enum u8 {
    A,
    B,
    C,
}

pick :: proc(l: Lv) -> u8 {
    r: u8 = 0
    #partial switch l {
    case .A:
        r = 1
    }
    return r
}
