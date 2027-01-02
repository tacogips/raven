package main

import "core:fmt"
import "core:os"
import "core:strconv"

State :: struct { digit, left, right: u32, linked: bool }

// The oracle models trap conditions before any native access. Each owner
// holds the address for physical cleanup even if a test loses all aliases.
Cell :: struct {
    // lifetime: the Cell owner keeps this allocation until checked release.
    storage: ^u32,
    live: bool,
}

Link :: struct {
    // lifetime: the enclosing case keeps both native owners through its check.
    next: ^Link,
    val: ^u32,
}

Fault :: enum { None, Null_Deref, Use_After_Free, Double_Free, Memory_Leak }

access :: proc(p: ^u32, live: bool, write: bool) -> Fault {
    if p == nil { return .Null_Deref }
    if !live { return .Use_After_Free }
    if write { p^ = 1 } else { _ = p^ }
    return .None
}

release :: proc(owner: ^Cell, p: ^u32) -> Fault {
    if p == nil { return .None }
    if !owner.live { return .Double_Free }
    owner.live = false
    free(p)
    return .None
}

run_case :: proc(name: string, staged: ^State) -> Fault {
    staged.digit = 42
    switch name {
    case "null_explicit":
        return access(nil, false, false)
    case "null_link", "null_chain", "stale_next":
        a := Link{}
        b_live := false
        if name == "stale_next" {
            // lifetime: this case owns the node until free; a.next thereafter is only tested by the oracle.
            b := new(Link)
            if b == nil { os.exit(2) }
            a.next = b
            free(b)
        }
        if a.next == nil { return .Null_Deref }
        if !b_live { return .Use_After_Free }
        return access(a.next.val, true, false)
    case "dead_alias", "dead_helper", "dead_write", "double_free", "double_free_field", "lost_reference":
        cell := Cell{new(u32), true}
        if cell.storage == nil { os.exit(2) }
        defer if cell.live { free(cell.storage) }
        alias := cell.storage
        if name == "lost_reference" {
            alias = nil
            if release(&cell, alias) != .None { os.exit(2) }
            return .Memory_Leak if cell.live else .None
        }
        box := Link{val = alias}
        if release(&cell, cell.storage) != .None { os.exit(2) }
        if name == "double_free" || name == "double_free_field" {
            return release(&cell, box.val)
        }
        return access(alias, cell.live, name == "dead_write")
    }
    os.exit(2)
}

main :: proc() {
    if (len(os.args) - 1) % 6 != 0 { os.exit(2) }
    for i := 1; i < len(os.args); i += 6 {
        digit, digit_ok := strconv.parse_u64(os.args[i + 2])
        left, left_ok := strconv.parse_u64(os.args[i + 3])
        right, right_ok := strconv.parse_u64(os.args[i + 4])
        link := os.args[i + 5]
        if !digit_ok || !left_ok || !right_ok || digit > u64(max(u32)) || left > u64(max(u32)) || right > u64(max(u32)) ||
           (link != "true" && link != "false") { os.exit(2) }
        state := State{u32(digit), u32(left), u32(right), link == "true"}
        staged := state
        fault := run_case(os.args[i + 1], &staged)
        if fault == .None { state = staged }
        fmt.printf("%s F:%v S:{{%d,%d,%d,%v}}\n", os.args[i], fault, state.digit, state.left, state.right, state.linked)
    }
}
