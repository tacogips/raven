package fx

// Conversions the Lean backend has no translation for (the emitter would write
// an integer where a Bool or a constructor is needed). All valid Odin.

Level :: enum u8 {
    Low,
    Mid,
    High,
}

Other :: enum u8 {
    A,
    B,
}

int_to_enum :: proc(v: u8) -> Level {
    return Level(v)
}

enum_to_enum :: proc(v: Level) -> Other {
    return Other(v)
}

bool_to_int :: proc(b: bool) -> i32 {
    return i32(b)
}

int_to_bool :: proc(v: i32) -> bool {
    return bool(v)
}

b8_to_bool :: proc(v: b8) -> bool {
    return bool(v)
}

// min / max / clamp on enums: the Lean helpers need an order on the type
enum_min :: proc(a, b: Level) -> Level {
    return min(a, b)
}

enum_clamp :: proc(a, b, c: Level) -> Level {
    return clamp(a, b, c)
}

// struct comparison
Pair :: struct {
    a, b: i32,
}

struct_eq :: proc(x, y: Pair) -> bool {
    return x == y
}
