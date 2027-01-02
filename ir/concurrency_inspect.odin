package ir

@(private)
schedule_obligations :: proc(m: ^Module, out: ^[dynamic]Obligation) -> bool {
    for count, tid in m.schedule.count {
        for pc in 0..<count {
            step := m.schedule.steps[tid][pc]
            if step.op == .Lock || step.op == .Unlock {
                p := m.procs[step.proc_index]
                kind: Obligation_Kind = .Mutex_Free if step.op == .Lock else .Mutex_Owned
                if _, err := append(out, Obligation{p.name, kind, p.span, type_int(.U8)}); err != nil {
                    return false
                }
            }
        }
    }
    return true
}
