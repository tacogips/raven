package fx

// Positive control: nested lexical scopes, shadowing of locals and package
// constants, enum values, aliases, implicit selectors and switches.
N :: 5

Lv :: enum i8 {
    Neg = -1,
    Zero,
    One,
    Big = 100,
}

LvAlias :: Lv
DEF :: Lv.One

Rec :: struct {
    lv: Lv,
    on: bool,
    n:  u8,
}

scope :: proc(x: i32) -> i32 {
    r: i32 = x
    {
        x: i32 = x + 1
        r += x
        {
            x: i32 = x * 10
            r += x
        }
        r += x
    }
    if r > 0 {
        N: i32 = 7
        r += N
    } else {
        r -= N
    }
    r += N
    return r + x
}

sw :: proc(l: Lv, k: u8) -> i32 {
    r: i32
    switch l {
    case .Neg, .Zero:
        y: i32 = 1
        r = y
    case .One:
        y: i32 = 2
        r = y
    case .Big:
        r = 3
    }
    switch k {
    case 0, 1:
        r += 10
    case N:
        r += 20
    case 255:
        r += 30
    case:
        r += 40
    }
    return r
}

ecast :: proc(l: Lv) -> u16 {
    return u16(l) + u16(u8(l))
}

next :: proc(l: LvAlias) -> Lv {
    if l == .Neg {
        return .Zero
    }
    if l == DEF {
        return Lv.Big
    }
    return DEF
}

mk :: proc(l: Lv) -> Rec {
    return Rec{lv = next(l), on = l != .Zero}
}

use :: proc(l: Lv) -> u8 {
    r := mk(l)
    if r.on {
        return u8(r.lv) + r.n
    }
    return 0
}
