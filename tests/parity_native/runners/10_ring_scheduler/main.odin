package main

import "core:fmt"
import "core:os"
import p "raven:packages/10_ring_scheduler"

show :: proc(tag: string, s: p.Sched) {
    fmt.printf("%s count=%d active=%d ticks=%d", tag, s.tasks.count, s.active_count, s.ticks)
    for i in 0 ..< int(s.tasks.count) {
        t := s.tasks.items[i]
        fmt.printf(" [id=%d prio=%d runs=%d act=%v]", t.id, t.prio, t.runs, t.active)
    }
    fmt.println()
}

fresh :: proc() -> p.Sched {
    s: p.Sched
    _ = p.sched_admit(&s, 1, 5)
    _ = p.sched_admit(&s, 2, 9)
    _ = p.sched_admit(&s, 3, 2)
    return s
}

main :: proc() {
    if len(os.args) > 1 {
        n := u32(len(os.args)) // 2
        s := fresh()
        pol := p.Policy{max_runs = 10, quantum = 1}
        switch os.args[1] {
        case "fault:run_oob":
            _ = p.sched_run(&s, pol, n + 8) // idx 10
        case "fault:compact_slice_oob":
            p.sched_compact(&s, 1, n + 3) // hi = 5 > 4
        case:
            os.exit(64)
        }
        return
    }
    s := fresh()
    show("admit3", s)
    fmt.println("admit4", p.sched_admit(&s, 4, 7))
    fmt.println("admit5", p.sched_admit(&s, 5, 1))
    show("full", s)
    fmt.println("max_prio", p.sched_max_prio(s))

    pol := p.Policy{max_runs = 3, quantum = 1}
    fmt.println("run0", p.sched_run(&s, pol, 0))
    show("run0", s)
    p.sched_run_all(&s, pol)
    show("run_all", s)
    p.sched_drain(&s, pol, 8)
    show("drain8", s)

    u := fresh()
    big := p.Policy{max_runs = 2, quantum = 2}
    fmt.println("early_finish", p.sched_run(&u, big, 1))
    show("early_finish", u)
    p.sched_compact(&u, 0, 2)
    show("compact[0,2)", u)
    p.sched_compact(&u, 2, 2)
    show("compact[2,2)", u)
    p.sched_compact(&u, 0, 4)
    show("compact[0,4)", u)
    fmt.println("max_prio after", p.sched_max_prio(u))
}
