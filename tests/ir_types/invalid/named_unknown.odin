package invalid

f :: proc(x: u32) -> u32 { return x }
bad :: proc() -> u32 { return f(what = 1) }
