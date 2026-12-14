package ring_scheduler

import "raven:spec"

// Stage 14 combined benchmark: generic Slot_Table(Task, 4), read-only
// policy, scoped borrow with early-return write-back, static range loop,
// dynamic loop with decreases/bound, and subslice compaction.
// Invariant: active_count == number of active tasks, active_count <= 4.

Slot_Table :: struct($T: typeid, $N: u32) {
    items: [N]T,
    count: u32,
}

Task :: struct {
    id:     u32,
    prio:   u32,
    runs:   u32,
    active: bool,
}

Policy :: struct {
    max_runs: u32,
    quantum:  u32,
}

Task_Table :: Slot_Table(Task, 4)

Sched :: struct {
    tasks:        Task_Table,
    ticks:        u32,
    active_count: u32,
}

@(raven_checked)
table_push :: proc(t: ^Slot_Table($T, $N), v: T) -> bool {
    if t.count >= N {
        return false
    }
    t.items[t.count] = v
    t.count += 1
    return true
}

@(raven_checked)
sched_admit :: proc(s: ^Sched, id, prio: u32) -> bool {
    if !table_push(&s.tasks, Task{id = id, prio = prio, runs = 0, active = true}) {
        return false
    }
    s.active_count += 1
    return true
}

// Runs task idx once. Returns false when it was inactive or just finished.
@(raven_checked)
sched_run :: proc(s: ^Sched, #by_ptr policy: Policy, idx: u32) -> bool {
    t := &s.tasks.items[idx]
    if !t.active {
        return false
    }
    t.runs += policy.quantum
    if t.runs >= policy.max_runs {
        t.active = false
        s.active_count -= 1
        return false
    }
    s.ticks += 1
    return true
}

@(raven_checked)
sched_run_all :: proc(s: ^Sched, #by_ptr policy: Policy) {
    for i in u32(0) ..< 4 {
        if i >= s.tasks.count {
            break
        }
        _ = sched_run(s, policy, i)
    }
}

// At most `rounds` passes over the table; at most 8 passes are modelled.
@(raven_checked)
sched_drain :: proc(s: ^Sched, #by_ptr policy: Policy, rounds: u32) {
    r := rounds
    for r > 0 && s.active_count > 0 {
        spec.invariant(s.active_count <= 4)
        spec.decreases(r)
        spec.bound(8)
        sched_run_all(s, policy)
        r -= 1
    }
}

@(raven_checked)
deactivate_range :: proc(xs: []Task) -> u32 {
    n := u32(len(xs))
    killed: u32 = 0
    i: u32 = 0
    for i < n {
        spec.decreases(n - i)
        if xs[i].active {
            xs[i].active = false
            killed += 1
        }
        i += 1
    }
    return killed
}

@(raven_checked)
sched_compact :: proc(s: ^Sched, lo, hi: u32) {
    n := deactivate_range(s.tasks.items[lo:hi])
    s.active_count -= n
}

@(raven_checked)
sched_max_prio :: proc(#by_ptr s: Sched) -> u32 {
    best: u32 = 0
    i: u32 = 0
    for i < s.tasks.count {
        spec.decreases(s.tasks.count - i)
        spec.bound(4)
        if s.tasks.items[i].prio > best {
            best = s.tasks.items[i].prio
        }
        i += 1
    }
    return best
}
