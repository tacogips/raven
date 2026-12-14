package corpus

Mode :: enum { A, B }
Wide :: enum int { A }
Zero :: enum u8 { A = 1, B }
Holder :: struct { z: Zero }
Dup :: enum u8 { A = 1, B = 1 }

make_holder :: proc() -> Holder {
    return Holder{}
}

// expect: E_ENUM_BACKING 3:9
// expect: E_PLATFORM_INT 4:14
// expect: E_ENUM_ZERO 10:12
// expect: E_ENUM_DUPLICATE 7:25
