package invalid

f :: proc(x, y: u32) -> u32 { return x + y }
bad :: proc() -> u32 { return f(x = 1, x = 2) }
