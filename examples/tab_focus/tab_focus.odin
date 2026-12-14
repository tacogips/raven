package tab_focus

// Tab focus with late asynchronous completion.
//
// Three fixed tab slots, each loading a document asynchronously. A load is
// identified by the epoch it was started with; a completion that arrives after
// the tab was reloaded, closed or reopened carries an old epoch and must be
// ignored. One Odin source of truth for the Quint and Lean extractors.
//
// Intended behaviour (checked independently, never inside this file):
//   * the focused slot is never a Closed tab; a tab is focused whenever one is open
//   * a stale completion (wrong epoch or tab not Loading) changes nothing
//   * epochs handed out never decrease and never repeat
//   * no checked operation overflows (the epoch counter is the only candidate)
//
// Compile natively with `-custom-attribute:raven_checked,raven_wrap`.

Tab_Status :: enum u8 {
    Closed,
    Loading,
    Ready,
}

Active_Tab :: enum u8 {
    None,
    Slot0,
    Slot1,
    Slot2,
}

Slot :: enum u8 {
    Slot0,
    Slot1,
    Slot2,
}

Tab :: struct {
    status:        Tab_Status,
    epoch:         u32, // epoch of the request whose result is shown (0: none yet)
    pending_epoch: u32, // epoch of the request in flight (meaningful while Loading)
    doc_version:   u32, // version of the loaded document
}

State :: struct {
    tab0:       Tab,
    tab1:       Tab,
    tab2:       Tab,
    active:     Active_Tab,
    next_epoch: u32, // next request epoch to hand out; starts at 1
}

// ---------------------------------------------------------------- pure helpers

tab_of :: proc(s: State, slot: Slot) -> Tab {
    switch slot {
    case .Slot0:
        return s.tab0
    case .Slot1:
        return s.tab1
    case .Slot2:
        return s.tab2
    }
    return Tab{}
}

active_of :: proc(slot: Slot) -> Active_Tab {
    switch slot {
    case .Slot0:
        return .Slot0
    case .Slot1:
        return .Slot1
    case .Slot2:
        return .Slot2
    }
    return .None
}

is_open :: proc(t: Tab) -> bool {
    return t.status != .Closed
}

// The first open slot, the focus after the focused tab is closed.
first_open :: proc(s: State) -> Active_Tab {
    if is_open(s.tab0) {
        return .Slot0
    }
    if is_open(s.tab1) {
        return .Slot1
    }
    if is_open(s.tab2) {
        return .Slot2
    }
    return .None
}

// A completion is stale unless the tab still waits for exactly this request.
is_current :: proc(t: Tab, req_epoch: u32) -> bool {
    return t.status == .Loading && t.pending_epoch == req_epoch
}

// ---------------------------------------------------------------- state updates

init :: proc(s: ^State) {
    s^ = State{next_epoch = 1}
}

put_tab :: proc(s: ^State, slot: Slot, t: Tab) {
    switch slot {
    case .Slot0:
        s.tab0 = t
    case .Slot1:
        s.tab1 = t
    case .Slot2:
        s.tab2 = t
    }
}

// Hands out the next request epoch.
@(raven_checked)
fresh_epoch :: proc(s: ^State) -> u32 {
    e := s.next_epoch
    s.next_epoch += 1
    return e
}

// Opens a closed tab, starts its first load and focuses it.
@(raven_checked)
open_tab :: proc(s: ^State, slot: Slot) -> bool {
    cur := tab_of(s^, slot)
    if is_open(cur) {
        return false
    }
    e := fresh_epoch(s)
    put_tab(s, slot, Tab{status = .Loading, pending_epoch = e})
    s.active = active_of(slot)
    return true
}

// Closes an open tab; the focus moves to the first remaining open tab.
@(raven_checked)
close_tab :: proc(s: ^State, slot: Slot) -> bool {
    cur := tab_of(s^, slot)
    if !is_open(cur) {
        return false
    }
    put_tab(s, slot, Tab{})
    if s.active == active_of(slot) {
        rest := s^
        s.active = first_open(rest)
    }
    return true
}

// Focuses an open tab.
focus_tab :: proc(s: ^State, slot: Slot) -> bool {
    cur := tab_of(s^, slot)
    if !is_open(cur) {
        return false
    }
    s.active = active_of(slot)
    return true
}

// Starts a (re)load of an open tab; an earlier request in flight becomes stale.
@(raven_checked)
start_load :: proc(s: ^State, slot: Slot) -> bool {
    cur := tab_of(s^, slot)
    if !is_open(cur) {
        return false
    }
    e := fresh_epoch(s)
    cur.status = .Loading
    cur.pending_epoch = e
    put_tab(s, slot, cur)
    return true
}

// A load finished. Reports whether the result was applied; a stale completion
// (tab reloaded, closed or reopened since the request) is dropped.
@(raven_checked)
complete_load :: proc(s: ^State, slot: Slot, req_epoch: u32, doc_version: u32) -> bool {
    cur := tab_of(s^, slot)
    if !is_current(cur, req_epoch) {
        return false
    }
    cur.status = .Ready
    cur.epoch = req_epoch
    cur.doc_version = doc_version
    put_tab(s, slot, cur)
    return true
}
