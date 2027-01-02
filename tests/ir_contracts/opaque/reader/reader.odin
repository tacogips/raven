package reader

Result :: struct { value: u8, ok: bool }

@(private)
succeed: bool

set_outcome :: proc(success: bool) {
    succeed = success
}

current_outcome :: proc() -> bool {
    return succeed
}

fetch :: proc(x: u8) -> Result {
    if succeed { return {value = x, ok = true} }
    return {value = 0, ok = false}
}

echo :: proc(x: u8) -> u8 {
    return x
}

ready :: proc() -> bool {
    return succeed
}

undeclared :: proc() -> u8 { return 99 }
