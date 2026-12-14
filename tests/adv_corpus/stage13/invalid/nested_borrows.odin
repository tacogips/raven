package corpus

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

// `slot` is a borrow of a part of `t`: the place of `t` stays borrowed for as long as `slot` is live.
through_child :: proc(s: ^Org, g, i: u32) {
    t := &s.tables[g]
    slot := &t.slots[i]
    s.tables[g].slots[i].hits += 1
    slot.hits += 1
}

parent_only :: proc(s: ^Org, g: u32) {
    t := &s.tables[g]
    s.tables[g].slots[0].hits += 1
    t.slots[0].hits += 1
}

child_of_other_slot :: proc(s: ^Org, g, i: u32) {
    t := &s.tables[g]
    slot := &t.slots[i]
    s.tables[g].slots[0].hits += 1
    slot.hits += 1
}

// expect: E_BORROW_CONFLICT 21:5
// expect: E_BORROW_CONFLICT 27:5
// expect: E_BORROW_CONFLICT 34:5
