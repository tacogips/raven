package invalid

A :: struct { x: u32 }
B :: struct { using a: A, using b: A }
bad :: proc(v: B) -> u32 { return 0 }
