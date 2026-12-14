package corpus

Node :: struct { next: ^Node }
F :: struct { x: f32 }
Str :: struct { s: string }
Any :: struct { a: any }
Sl :: struct { s: []u8 }
Dy :: struct { d: [dynamic]u8 }
Mp :: struct { m: map[u8]u8 }
Ar :: struct { a: [4]u8 }
U :: union { u8, u16 }
Raw :: struct { p: rawptr }

// expect: E_POINTER_FIELD 3:24
// expect: E_FLOAT 4:18
// expect: E_STRING 5:20
// expect: E_ANY 6:20
// expect: E_SLICE 7:19
// expect: E_DYN_ARRAY 8:19
// expect: E_MAP 9:19
// expect: E_ARRAY 10:19
// expect: E_UNION 11:6
// expect: E_RAW_POINTER 12:20
