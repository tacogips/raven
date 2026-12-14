package corpus

// Value structs: nesting, literals (named and positional), copies and field updates on locals.

Vec :: struct {
    x: i32,
    y: i32,
}

Rect :: struct {
    min:    Vec,
    max:    Vec,
    filled: bool,
}

width :: proc(r: Rect) -> i32 {
    return r.max.x - r.min.x
}

grow :: proc(r: Rect, by: i32) -> Rect {
    out := r
    out.min.x -= by
    out.max.x += by
    return out
}

unit :: proc() -> Rect {
    return Rect{min = Vec{0, 0}, max = Vec{x = 1, y = 1}, filled = true}
}

origin_rect :: proc() -> Rect {
    return Rect{}
}

area :: proc(r: Rect) -> i64 {
    return i64(width(r)) * i64(r.max.y - r.min.y)
}

swap_axes :: proc(v: Vec) -> Vec {
    t := v
    t.x = v.y
    t.y = v.x
    return t
}
