package review

import "core:testing"
import b "../cases/borrow_effects"
import e "../cases/emitter_order"
import u "../cases/unicode_shadow"

@(test)
borrow_writeback :: proc(t: ^testing.T) {
    testing.expect_value(t, b.caller_p_s1a({1, 2}), u32(42))
    testing.expect_value(t, b.caller_p_s1b({{1}, {3}}), u32(2))
    testing.expect_value(t, b.caller_p_s1c({}), u32(77))
    s: b.State
    testing.expect_value(t, b.update(&s), u32(88))
    testing.expect_value(t, s.box.arr[0], u32(88))
    b.loop_incr(&s)
    testing.expect_value(t, s.arr[0], u32(2))
    testing.expect_value(t, b.big_div_wrap(), u64(0))
}

@(test)
evaluation_order :: proc(t: ^testing.T) {
    pair := e.make_pair({1, 2})
    testing.expect_value(t, pair.a, u32(99))
    testing.expect_value(t, pair.b, u32(7))
    testing.expect_value(t, e.inv_wrap(), u32(0))
    testing.expect_value(t, e.post_measure_div0(), u32(0))
    testing.expect_value(t, e.cast_measure(0, 1), u32(1))
}

@(test)
distinct_binders :: proc(t: ^testing.T) {
    testing.expect_value(t, e.use_ns(11, 20), u32(32))
    testing.expect_value(t, e.collide_f3({10}, 25), u32(35))
    testing.expect_value(t, u.shadow_uni({11}, 5), u32(16))
    testing.expect_value(t, e.instReprPair(45), u32(45))
}
