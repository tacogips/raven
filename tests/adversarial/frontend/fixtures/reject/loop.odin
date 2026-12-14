// expect: E_LOOP
package fx

sum :: proc(n: u8) -> u8 {
    r: u8 = 0
    for i: u8 = 0; i < n; i += 1 {
        r += i
    }
    return r
}
