package adv_case

import "raven:spec"

// C2: references and borrowed write-back (stage 13) that must agree with native Odin.

Slot :: struct {
    hits:   u32,
    active: bool,
}

Table :: struct {
    slots: [3]Slot,
    n:     u32,
}

Org :: struct {
    teams: [2]Table,
    total: u32,
}

inc :: proc(p: ^u32) -> u32 {
    p^ += 1
    return p^ * 2
}

swap :: proc(a, b: ^u32) {
    a^, b^ = b^, a^
}

touch :: proc(s: ^Slot, by: u32) -> bool {
    s.hits += by
    s.active = s.hits > 3
    return s.active
}

early :: proc(t: ^Table, i, lim: u32) -> bool {
    slot := &t.slots[i]
    slot.hits += 1
    if slot.hits > lim {
        return false
    }
    slot.active = true
    t.n += 1
    return true
}

loopb :: proc(t: ^Table, lim: u32) -> u32 {
    done: u32 = 0
    for i in u32(0) ..< 3 {
        slot := &t.slots[i]
        if slot.active {
            continue
        }
        slot.hits += 10
        if slot.hits > lim {
            break
        }
        slot.active = true
        done += 1
    }
    return done
}

nested :: proc(o: ^Org, g, i: u32) -> u32 {
    team := &o.teams[g]
    slot := &team.slots[i]
    slot.hits += 5
    team.n += 1
    o.total += slot.hits
    return o.total
}

frozen :: proc(a: [4]u32, i0: u32) -> [4]u32 {
    arr := a
    i := i0
    p := &arr[i]
    i = 3
    p^ += 100
    return arr
}

shadow :: proc(v: u32) -> u32 {
    x := v
    if x > 0 {
        x := inc(&x)
        return x
    }
    return x
}

reborrow :: proc(p: ^Slot, by: u32) -> bool {
    r := touch(p, by)
    return r
}

call_sub :: proc(t: ^Table, i: u32) -> bool {
    if touch(&t.slots[i], 2) {
        t.n += 1
        return true
    }
    return false
}

guarded :: proc(a: ^[4]u32, i, j: u32) -> bool {
    if i < j {
        swap(&a[i], &a[j])
        return true
    }
    return false
}

count_down :: proc(p: ^u32) -> u32 {
    spec.decreases(p^)
    if p^ == 0 {
        return 0
    }
    p^ -= 1
    r := count_down(p)
    return r + 1
}

accumulate :: proc(dst, src: []u32) {
    n := u32(len(dst))
    m := u32(len(src))
    i: u32 = 0
    for i < n {
        spec.decreases(n - i)
        if i < m {
            dst[i] += src[i]
        }
        i += 1
    }
}

halves :: proc(a: ^[5]u32, mid: u32) {
    accumulate(a^[:mid], a^[mid:])
}
