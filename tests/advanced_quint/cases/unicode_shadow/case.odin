package unicode_shadow

@(raven_checked)
shadow_uni :: proc(a: [1]u32, δ: u32) -> u32 {
    {
        δ := a[0] + δ
        return δ
    }
}
