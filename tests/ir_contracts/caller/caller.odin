package caller

import library "ioext:reader"

State :: struct { digit: u32 }

apply :: proc(s: ^State) -> u8 {
    s.digit = 1
    allocation := new(u32)
    allocation^ = 17
    defer free(allocation)
    defer s.digit = 9
    result := library.fetch(7)
    if !result.ok { return 3 }
    return result.value
}

requires_probe :: proc(s: ^State) -> u8 {
    s.digit = 2
    return library.fetch(0).value
}

operand_probe :: proc(s: ^State, d: u8) -> u8 {
    s.digit = 2
    return library.fetch(7 / d).value
}

independent :: proc() -> u8 {
    result: u8
    if library.ready() { result += 2 }
    if library.ready() { result += 1 }
    return result
}

echo :: proc(x: u8) -> u8 {
    return library.echo(x)
}
