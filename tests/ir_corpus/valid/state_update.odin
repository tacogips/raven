package corpus

// The single-state fragment: one ^State parameter, field and whole-state
// assignment, compound assignment, value copies of the state, state-update
// calls as statements / `x := f(s)` / `x = f(s)` / `return f(s)`.

Dir :: enum u8 {
    Up,
    Down,
}

Counter :: struct {
    n:    u16,
    hits: u16,
    dir:  Dir,
}

reset :: proc(s: ^Counter) {
    s^ = Counter{}
}

flip :: proc(s: ^Counter) {
    switch s.dir {
    case .Up:
        s.dir = .Down
    case .Down:
        s.dir = .Up
    }
}

bump :: proc(s: ^Counter, by: u16) -> u16 {
    if s.dir == .Up {
        s.n += by
    } else {
        s.n -= by
    }
    s.hits += 1
    return s.n
}

double_bump :: proc(s: ^Counter, by: u16) -> u16 {
    first := bump(s, by)
    second: u16 = 0
    second = bump(s, first)
    flip(s)
    return second
}

bump_and_report :: proc(s: ^Counter) -> u16 {
    return bump(s, 1)
}

snapshot_hits :: proc(s: ^Counter) -> u16 {
    before := s^
    s.hits = 0
    return before.hits
}

peek :: proc(s: ^Counter) -> u16 {
    return s.n
}
