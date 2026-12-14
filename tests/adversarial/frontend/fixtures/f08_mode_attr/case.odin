package fx

// Contradictory or negated overflow-mode attributes. Each is accepted by
// `odin check -custom-attribute:raven_checked,raven_wrap`.

@(raven_checked)
@(raven_wrap)
both :: proc(a: u8, b: u8) -> u8 {
    return a + b
}

@(raven_wrap, raven_checked)
both_rev :: proc(a: u8, b: u8) -> u8 {
    return a + b
}

@(raven_checked = false)
negated :: proc(a: u8, b: u8) -> u8 {
    return a + b
}

// Positive controls.
@(raven_checked)
checked :: proc(a: u8, b: u8) -> u8 {
    return a + b
}

@(raven_wrap)
wrap :: proc(a: u8, b: u8) -> u8 {
    return a + b
}
