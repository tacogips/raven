package fx

// Positive control for partial operations and overflow modes. native.odin
// prints the calls that are defined natively; documented.tsv lists the calls
// that fault under the documented semantics (ir/eval.odin header).
S :: struct {
    x: u16,
    y: u16,
}

risky :: proc(s: ^S, d: u16) {
    s.x = 7
    s.y = s.y / d
}

outer :: proc(s: ^S, d: u16) -> u16 {
    s.x = 1
    risky(s, d)
    s.x += 1
    return s.y
}

guard :: proc(a, b: u8) -> bool {
    return b != 0 && a / b > 1
}

guard_or :: proc(a, b: u8) -> bool {
    return b == 0 || a % b == 0
}

shl :: proc(a: u8, n: u8) -> u8 {
    return a << n
}

shr :: proc(a: i8, n: u8) -> i8 {
    return a >> n
}

sdiv :: proc(a, b: i8) -> i8 {
    return a / b
}

srem :: proc(a, b: i8) -> i8 {
    return a % b
}

divm1 :: proc(a: i32) -> i32 {
    return a / -1
}

@(raven_checked)
cadd :: proc(a, b: i8) -> i8 {
    return a + b
}

@(raven_checked)
cneg :: proc(a: u8) -> u8 {
    return -a
}

@(raven_checked)
cneg_s :: proc(a: i16) -> i16 {
    return -a
}

@(raven_checked)
cmul :: proc(a, b: i64) -> i64 {
    return a * b
}

@(raven_checked)
csub :: proc(a, b: u64) -> u64 {
    return a - b
}

@(raven_checked)
ccast :: proc(a: i32) -> u8 {
    return u8(a)
}

@(raven_checked)
cshl :: proc(a: u8, n: u8) -> u8 {
    return a << n
}

@(raven_wrap)
wadd :: proc(a, b: i8) -> i8 {
    return a + b
}

@(raven_checked)
call_wrap :: proc(a, b: i8) -> i8 {
    return wadd(a, b) - 1
}

fault_in_arg :: proc(a, b: i8) -> i8 {
    return wadd(a / b, 1)
}

dead_fault :: proc(a, b: i8) -> i8 {
    if b == 0 {
        return 0
    }
    return a / b
}

local_fault :: proc(a, b: i8) -> i8 {
    x := a / b
    return 5
}

cond_fault :: proc(a, b: i8) -> i8 {
    if a / b > 0 {
        return 1
    }
    return 2
}

switch_fault :: proc(a, b: i8) -> i8 {
    switch a % b {
    case 0:
        return 1
    case:
    }
    return 2
}

assign_fault :: proc(s: ^S, d: u16) -> u16 {
    if d > 100 {
        return 0
    }
    s.x = s.y % d
    return s.x
}
