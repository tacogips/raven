package fx

import "core:fmt"

r :: proc(name: string, ret: i128, args: ..i128) {
    fmt.printf("%s(", name)
    for a, i in args {
        if i > 0 {
            fmt.print(", ")
        }
        fmt.print(a)
    }
    fmt.printf(")\t{{ fault: false, ret: %d }}\n", ret)
}

I8 :: []i8{-128, -127, -3, -1, 0, 1, 2, 100, 127}

main :: proc() {
    for d in ([]u16{1, 3, 65535}) {
        s := S{1, 8}
        risky(&s, d)
        fmt.printf("risky({{ x: 1, y: 8 }}, %d)\t{{ fault: false, st: {{ x: %d, y: %d }} }}\n", d, s.x, s.y)
        s = S{1, 8}
        v := outer(&s, d)
        fmt.printf("outer({{ x: 1, y: 8 }}, %d)\t{{ fault: false, ret: %d, st: {{ x: %d, y: %d }} }}\n", d, v, s.x, s.y)
        s = S{1, 8}
        v = assign_fault(&s, d)
        fmt.printf("assign_fault({{ x: 1, y: 8 }}, %d)\t{{ fault: false, ret: %d, st: {{ x: %d, y: %d }} }}\n", d, v, s.x, s.y)
    }
    for a in ([]u8{0, 1, 9, 255}) {
        for b in ([]u8{0, 1, 3, 255}) {
            fmt.printf("guard(%d, %d)\t{{ fault: false, ret: %v }}\n", a, b, guard(a, b))
            fmt.printf("guard_or(%d, %d)\t{{ fault: false, ret: %v }}\n", a, b, guard_or(a, b))
        }
        for n in u8(0) ..< 8 {
            r("shl", i128(shl(a, n)), i128(a), i128(n))
            r("cshl", i128(cshl(a, n)), i128(a), i128(n))
        }
        if a == 0 {
            r("cneg", i128(cneg(a)), i128(a))
        }
    }
    for a in I8 {
        for n in u8(0) ..< 8 {
            r("shr", i128(shr(a, n)), i128(a), i128(n))
        }
        for b in I8 {
            if b != 0 && !(a == -128 && b == -1) {
                r("sdiv", i128(sdiv(a, b)), i128(a), i128(b))
                r("srem", i128(srem(a, b)), i128(a), i128(b))
                r("fault_in_arg", i128(fault_in_arg(a, b)), i128(a), i128(b))
                r("local_fault", i128(local_fault(a, b)), i128(a), i128(b))
                r("cond_fault", i128(cond_fault(a, b)), i128(a), i128(b))
                r("switch_fault", i128(switch_fault(a, b)), i128(a), i128(b))
            }
            if !(a == -128 && b == -1) {
                r("dead_fault", i128(dead_fault(a, b)), i128(a), i128(b))
            }
            sum := i16(a) + i16(b)
            if sum >= -128 && sum <= 127 {
                r("cadd", i128(cadd(a, b)), i128(a), i128(b))
            }
            if wadd(a, b) != -128 {
                // wadd wraps, the outer subtraction is checked
                r("call_wrap", i128(call_wrap(a, b)), i128(a), i128(b))
            }
            r("wadd", i128(wadd(a, b)), i128(a), i128(b))
        }
    }
    for a in ([]i32{min(i32) + 1, -1, 0, 1, 255, 256, max(i32)}) {
        r("divm1", i128(divm1(a)), i128(a))
        r("ccast", i128(ccast(a)), i128(a))
    }
    for a in ([]i16{min(i16) + 1, -1, 0, 1, max(i16)}) {
        r("cneg_s", i128(cneg_s(a)), i128(a))
    }
    r("cmul", i128(cmul(3037000499, 3037000499)), 3037000499, 3037000499)
    r("cmul", i128(cmul(min(i64), 1)), i128(min(i64)), 1)
    r("cmul", i128(cmul(max(i64), -1)), i128(max(i64)), -1)
    r("cmul", i128(cmul(-4294967296, 2147483648)), -4294967296, 2147483648)
    r("csub", i128(csub(max(u64), max(u64))), i128(max(u64)), i128(max(u64)))
    r("csub", i128(csub(max(u64), 0)), i128(max(u64)), 0)
}
