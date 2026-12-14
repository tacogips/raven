// expect: E_STATE_ALIAS
package fx

S :: struct {
    n: i32,
}

bump :: proc(s: ^S) {
    s.n += 1
}

alias :: proc(s: ^S) {
    t := s
    bump(t)
}
