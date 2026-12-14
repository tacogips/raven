package fx

import "core:fmt"

// Prints one line per call: <Quint expression> TAB <value in Quint REPL syntax>.
// The value is what native Odin computed; the harness evaluates the expression
// against the extracted module and compares the two texts.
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

I8 :: []i8{-128, -127, -8, -7, -1, 0, 1, 2, 7, 126, 127}
I64 :: []i64{min(i64), min(i64) + 1, -1 << 32, -7, -1, 0, 1, 7, 1 << 32, max(i64) - 1, max(i64)}
U64 :: []u64{0, 1, 2, 7, 255, 1 << 32, 1 << 63, max(u64) - 1, max(u64)}

main :: proc() {
    for a in I8 {
        for b in I8 {
            if b != 0 && !(a == -128 && b == -1) {
                r("sdiv8", i128(sdiv8(a, b)), i128(a), i128(b))
                r("srem8", i128(srem8(a, b)), i128(a), i128(b))
            }
        }
        for n in u8(0) ..< 8 {
            r("shl8", i128(shl8(a, n)), i128(a), i128(n))
            r("shr8", i128(shr8(a, n)), i128(a), i128(n))
        }
        r("neg8", i128(neg8(a)), i128(a))
        r("not8", i128(not8(a)), i128(a))
        r("unsign_cast", i128(unsign_cast(a)), i128(a))
    }
    for a in I64 {
        for b in I64 {
            if b != 0 && !(a == min(i64) && b == -1) {
                r("sdiv64", i128(sdiv64(a, b)), i128(a), i128(b))
                r("srem64", i128(srem64(a, b)), i128(a), i128(b))
            }
            r("smul64", i128(smul64(a, b)), i128(a), i128(b))
            r("xor64", i128(xor64(a, b)), i128(a), i128(b))
        }
        for n in ([]u64{0, 1, 31, 32, 62, 63}) {
            r("shr64", i128(shr64(a, n)), i128(a), i128(n))
        }
        r("conv", i128(conv(a)), i128(a))
    }
    for a in U64 {
        for b in U64 {
            if b != 0 {
                r("udiv64", i128(udiv64(a, b)), i128(a), i128(b))
                r("urem64", i128(urem64(a, b)), i128(a), i128(b))
            }
            r("mul64", i128(mul64(a, b)), i128(a), i128(b))
            r("andnot64", i128(andnot64(a, b)), i128(a), i128(b))
        }
        for n in ([]u64{0, 1, 31, 32, 62, 63}) {
            r("shl64", i128(shl64(a, n)), i128(a), i128(n))
            r("ushr64", i128(ushr64(a, n)), i128(a), i128(n))
        }
        r("sign_cast", i128(sign_cast(a)), i128(a))
    }
    for a in ([]i32{min(i32), min(i32) + 1, -10, -4, -3, -2, -1, 0, 1, 2, 3, 4, 10, max(i32)}) {
        r("divc", i128(divc(a)), i128(a))
        for b in ([]i32{min(i32), -5, 0, 6, max(i32)}) {
            r("precedence", i128(precedence(a, b, 3)), i128(a), i128(b), 3)
            r("precedence", i128(precedence(b, a, -100000)), i128(b), i128(a), -100000)
        }
    }
    for a in ([]i16{min(i16), -256, -1, 0, 1, 0x0F0F, 0x7AAA, max(i16)}) {
        for b in ([]i16{min(i16), -2, 0, 3, 0x5555, max(i16)}) {
            r("bits", i128(bits(a, b)), i128(a), i128(b))
            // crossed and ordered bounds for clamp
            r("mm", i128(mm(a, b, 5)), i128(a), i128(b), 5)
            r("mm", i128(mm(b, 5, a)), i128(b), 5, i128(a))
        }
    }
    for a in ([]u16{0, 1, 127, 128, 255, 256, 0x7FFF, 0x8000, 0xFF80, 0xFFFF}) {
        r("notu16", i128(notu16(a)), i128(a))
        r("narrow", i128(narrow(a)), i128(a))
    }
    for a in ([]u8{0, 1, 128, 255}) {
        for b in ([]u8{0, 1, 128, 255}) {
            r("sub_u8", i128(sub_u8(a, b)), i128(a), i128(b))
        }
    }
}
