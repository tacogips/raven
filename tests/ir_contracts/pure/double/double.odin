package double

Byte :: distinct struct { value: u8 }

twice :: proc(x: Byte) -> u8 {
    return x.value + x.value
}
