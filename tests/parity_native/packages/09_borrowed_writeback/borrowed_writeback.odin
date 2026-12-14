package borrowed_writeback

// Stage 13 positive corpus: lexical scoped borrows (`slot := &s.slots[i]`)
// with write-back on early return, nested borrows, sibling borrows and
// atomic rollback when a fault occurs mid-borrow.

Slot :: struct {
    hits:   u32,
    active: bool,
}

Table :: struct {
    slots: [4]Slot,
}

Org :: struct {
    tables: [2]Table,
    total:  u32,
}

Pair :: struct {
    left:  Slot,
    right: Slot,
}

@(raven_checked)
bump_or_abort :: proc(s: ^Table, i, lim: u32) -> bool {
    slot := &s.slots[i]
    slot.hits += 1
    if slot.hits > lim {
        return false
    }
    slot.active = true
    return true
}

@(raven_checked)
nested_bump :: proc(s: ^Org, g, i: u32) {
    t := &s.tables[g]
    slot := &t.slots[i]
    slot.hits += 1
    slot.active = true
    s.total += 1
}

@(raven_checked)
sibling_update :: proc(s: ^Pair) {
    l := &s.left
    r := &s.right
    l.hits += 1
    r.hits += l.hits
    r.active = true
}

// d == 0 faults after the increment; the whole update must be discarded.
@(raven_checked)
fault_mid_borrow :: proc(s: ^Table, i, d: u32) {
    slot := &s.slots[i]
    slot.hits += 1
    slot.hits = 1000 / d
}
