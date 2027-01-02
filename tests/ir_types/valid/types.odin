#+feature using-stmt
package ir_types

Counter :: distinct int
Counter_Alias :: Counter
Flag :: distinct bool
Color :: enum { Red, Green }
Other_Color :: distinct Color
Inner :: struct { value: u32 }
Outer :: struct { using inner: Inner }
Tagged :: distinct Outer
BASE :: Outer{inner = Inner{value = 5}}
VALUES :: [?]int{3, 7, 2}

when ENABLED {
    VALUE :: u32(11)
    when false {
        rejected :: proc() { defer rejected() }
    }
} else {
    VALUE :: u32(3)
}
ENABLED :: 1 < 2 && !false
when !ENABLED {
    OTHER :: u32(9)
} else when ENABLED {
    OTHER :: u32(13)
}
when ODIN_OS == .Darwin && ODIN_ARCH == .arm64 {
    TARGET :: u32(17)
} else {
    TARGET :: u32(19)
}

distinct_values :: proc(c: Counter, shade: Other_Color, wrapped: Tagged, flag: Flag) -> (int, int, u32, bool) {
    return int(c), int(shade), wrapped.value, bool(flag)
}

w_distinct :: proc() -> (int, int, u32, bool) {
    c: Counter_Alias = Counter(7)
    shade: Other_Color = .Green
    wrapped := Tagged(Outer{Inner{9}})
    return distinct_values(c, shade, wrapped, true)
}

w_when :: proc() -> (u32, u32, u32) {
    when !ENABLED {
        defer w_when()
    } else {
        selected := OTHER
    }
    return VALUE, selected, TARGET
}

decimal :: proc "contextless" (tens: u32, units: u32 = 4) -> u32 {
    return tens * 10 + units
}

w_default :: proc() -> u32 { return decimal(3) }
inferred_default :: proc(n := 4) -> int { return n }
w_inferred_default :: proc() -> int { return inferred_default() }
w_named :: proc() -> u32 { return decimal(units = 2, tens = 7) }

swap :: proc(x, y: u32) -> (left, right: u32) {
    a, b := x, y
    a, b = b, a
    left, right = a, b
    return
}

pair :: proc(x: u32) -> (u32, u32) { return x, x + 1 }
one :: proc(x: u32) -> (r: u32) { r = x; return }

w_swap :: proc() -> (u32, u32, u32, u32) {
    a, b := swap(2, 7)
    _, next := pair(a)
    b, next = pair(b)
    return a, b, one(a * 10 + b), next
}

assign_elements :: proc(index: u32) -> (u32, u32, u32) {
    arr := [3]u32{index, 7, 2}
    arr[0], arr[arr[0]] = 2, 60
    return arr[0], arr[1], arr[2]
}

w_elements_disjoint :: proc() -> (u32, u32, u32) { return assign_elements(1) }
w_elements_coincident :: proc() -> (u32, u32, u32) { return assign_elements(0) }
w_elements_oob :: proc() -> (u32, u32, u32) { return assign_elements(3) }

guarded :: proc(n, d: int) -> int {
    if divisor := d; n > 0 {
        return divisor == 0 ? 99 : n / divisor
    } else {
        return divisor
    }
}

w_select :: proc() -> (int, int) { return guarded(12, 0), guarded(12, 3) }

promoted :: proc(using src: Outer) -> u32 { return value }
w_using :: proc() -> (u32, u32, u32) {
    before := promoted(BASE)
    copy := BASE
    copy.value = 8
    return before, copy.value, BASE.value
}

word_succ :: proc(x: int) -> int { return x + 1 }
word_pred :: proc(x: uint) -> uint { return x - 1 }
word_square :: proc(x: uint) -> uint { return x * x }
w_words :: proc() -> (int, uint, uint) {
    return word_succ(max(int)), word_pred(0), word_square(max(uint))
}

sum :: proc(xs: []int) -> int {
    total := 0
    for x in xs {
        total += x
    }
    return total
}

w_ranges :: proc() -> (int, int, int, int, int) {
    values := VALUES
    flat, weighted := 0, 0
    for v in values do flat += v
    for v, i in values do weighted += (i + 1) * v
    zero := sum(values[:0])
    return flat, weighted, zero, len(values), sum(values[:])
}

walk_range :: proc(stop: bool) -> int {
    values := [4]int{3, 7, 2, 9}
    total := 0
    for value, index in values {
        if index == 1 do continue
        if index == 3 && stop do return total
        total += value
    }
    return total
}
w_continue :: proc() -> (int, int) { return walk_range(true), walk_range(false) }

w_bound :: proc() -> int {
    values := [8]int{1, 1, 1, 1, 1, 1, 1, 1}
    return sum(values[:])
}

select_item :: proc(take: bool, index: int) -> int {
    values := [3]int{3, 7, 2}
    return take ? values[index] : 99
}

w_oob :: proc() -> int { return select_item(true, 3) }

State :: struct { n: uint }
@(raven_checked)
checked_update :: proc(s: ^State, x: uint) -> uint {
    before := s.n
    s.n = x
    return before + x
}

w_untyped_range :: proc() -> int {
    total := 0
    for i in 0..<4 do total += i
    return total
}

array_length :: proc(a: [2][2]u8, i: int) -> int {
    return len(a[i])
}
w_array_length :: proc() -> int {
    a: [2][2]u8
    return array_length(a, 7)
}

split_update :: proc(s: ^State, x: uint) -> (uint, uint) {
    before := s.n
    s.n = x
    return before, x
}

w_state_pair :: proc() -> (uint, uint, uint) {
    s := State{n = 2}
    before, after := split_update(&s, 7)
    return s.n, before, after
}
