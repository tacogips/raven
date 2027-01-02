package invalid

f :: proc(x, y: u32) -> u32 { return x + y }
bad :: proc(d: u32) -> u32 { return f(y = 7 / d, x = 2) }
