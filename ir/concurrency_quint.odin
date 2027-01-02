package ir

// lifetime: the extractor owns the emitter and its module throughout this call.
@(private)
emit_schedule_quint :: proc(q: ^Q) {
    m := q.m
    for name in ([]string{
        "RunState", "initial", "advance", "complete", "deadlock", "race", "inversion",
        "scheduleCount", "schedulePc", "scheduleOp", "scheduleMutex", "scheduleOwner",
        "scheduleBlocked", "scheduleValid", "scheduleBody", "scheduleTurn",
        "current", "tid", "pc", "op", "faulted", "init", "step",
    }) {
        claim(q, name, "the bounded schedule", Source_Span{})
    }
    if len(q.diags) != 0 {
        return
    }
    st := q.qtype["State"]
    schedule_quint_line(q, "")
    schedule_quint_line(q, "type RunState = {{ st: %s, pc0: int, pc1: int, seen01: bool, seen10: bool }}", st)
    schedule_quint_line(q, "pure val initial: RunState = {{ st: {{ %s: 0, %s: 0, %s: 0, %s: 0, %s: 0, %s: 0, %s: false, %s: false }}, pc0: 0, pc1: 0, seen01: false, seen10: false }}",
        qval("x"), qval("a"), qval("l0"), qval("l1"), qval("m0"), qval("m1"), qval("ok0"), qval("ok1"))
    schedule_quint_line(q, "pure def scheduleCount(t: int): int = if (t == 0) %d else %d", m.schedule.count[0], m.schedule.count[1])
    schedule_quint_line(q, "pure def schedulePc(r: RunState, t: int): int = if (t == 0) r.pc0 else r.pc1")
    schedule_quint_line(q, "pure def scheduleOp(t: int, p: int): str =")
    for count, tid in m.schedule.count {
        for pc in 0..<count {
            schedule_quint_line(q, "  if (t == %d and p == %d) \"%v\" else", tid, pc, m.schedule.steps[tid][pc].op)
        }
    }
    schedule_quint_line(q, "  \"Invalid\"")
    schedule_quint_line(q, "pure def scheduleMutex(t: int, p: int): int =")
    for count, tid in m.schedule.count {
        for pc in 0..<count {
            if m.schedule.steps[tid][pc].mutex == 1 {
                schedule_quint_line(q, "  if (t == %d and p == %d) 1 else", tid, pc)
            }
        }
    }
    schedule_quint_line(q, "  0")
    schedule_quint_line(q, "pure def scheduleOwner(r: RunState, k: int): int = if (k == 0) r.st.%s else r.st.%s", qval("m0"), qval("m1"))
    schedule_quint_line(q, "pure def scheduleValid(r: RunState): bool =")
    schedule_quint_line(q, "  0 <= scheduleOwner(r, 0) and scheduleOwner(r, 0) <= 2 and")
    schedule_quint_line(q, "  0 <= scheduleOwner(r, 1) and scheduleOwner(r, 1) <= 2 and")
    schedule_quint_line(q, "  0 <= r.pc0 and r.pc0 <= scheduleCount(0) and 0 <= r.pc1 and r.pc1 <= scheduleCount(1)")
    schedule_quint_line(q, "pure def scheduleBlocked(r: RunState, t: int): bool = {{")
    schedule_quint_line(q, "  val p = schedulePc(r, t)")
    schedule_quint_line(q, "  scheduleOp(t, p) == \"Lock\" and scheduleOwner(r, scheduleMutex(t, p)) == 2 - t")
    schedule_quint_line(q, "}}")
    schedule_quint_line(q, "pure def complete(r: RunState): bool = scheduleValid(r) and r.pc0 == scheduleCount(0) and r.pc1 == scheduleCount(1)")
    schedule_quint_line(q, "pure def deadlock(r: RunState): bool = scheduleValid(r) and not(complete(r)) and")
    schedule_quint_line(q, "  (r.pc0 == scheduleCount(0) or scheduleBlocked(r, 0)) and (r.pc1 == scheduleCount(1) or scheduleBlocked(r, 1))")
    schedule_quint_line(q, "pure def race(r: RunState): bool = {{")
    schedule_quint_line(q, "  val left = scheduleOp(0, r.pc0)")
    schedule_quint_line(q, "  val right = scheduleOp(1, r.pc1)")
    schedule_quint_line(q, "  scheduleValid(r) and ((left == \"Write_Add\" and (right == \"Read\" or right == \"Write_Add\")) or")
    schedule_quint_line(q, "    (left == \"Read\" and right == \"Write_Add\"))")
    schedule_quint_line(q, "}}")
    schedule_quint_line(q, "pure def inversion(r: RunState): bool = scheduleValid(r) and r.seen01 and r.seen10")
    schedule_quint_line(q, "pure def scheduleBody(s: %s, t: int, p: int): {{ st: %s, fault: str }} =", st, st)
    for count, tid in m.schedule.count {
        for pc in 0..<count {
            step := m.schedule.steps[tid][pc]
            schedule_quint_line(q, "  if (t == %d and p == %d) %s(s) else", tid, pc, q.qproc[m.procs[step.proc_index].name])
        }
    }
    schedule_quint_line(q, "  {{ st: s, fault: \"Invalid\" }}")
    schedule_quint_line(q, "pure def advance(r: RunState, t: int, p: int): {{ next: RunState, status: str }} = {{")
    schedule_quint_line(q, "  val instruction = scheduleOp(t, p)")
    schedule_quint_line(q, "  val k = scheduleMutex(t, p)")
    schedule_quint_line(q, "  val owner = scheduleOwner(r, k)")
    schedule_quint_line(q, "  if (not(scheduleValid(r)) or (t != 0 and t != 1) or p != schedulePc(r, t))")
    schedule_quint_line(q, "    {{ next: r, status: \"Invalid\" }}")
    schedule_quint_line(q, "  else if (p == scheduleCount(t)) {{ next: r, status: \"Done\" }}")
    schedule_quint_line(q, "  else if (instruction == \"Lock\" and owner == t + 1) {{ next: r, status: \"Double_Lock\" }}")
    schedule_quint_line(q, "  else if (instruction == \"Lock\" and owner != 0) {{ next: r, status: \"Blocked\" }}")
    schedule_quint_line(q, "  else if (instruction == \"Unlock\" and owner != t + 1) {{ next: r, status: \"Unowned\" }}")
    schedule_quint_line(q, "  else {{")
    schedule_quint_line(q, "    val result = scheduleBody(r.st, t, p)")
    schedule_quint_line(q, "    if (result.fault != \"\") {{ next: r, status: \"Invalid\" }}")
    schedule_quint_line(q, "    else {{ status: \"Advanced\", next: {{ st: result.st,")
    schedule_quint_line(q, "      pc0: if (t == 0) p + 1 else r.pc0, pc1: if (t == 1) p + 1 else r.pc1,")
    schedule_quint_line(q, "      seen01: r.seen01 or (instruction == \"Lock\" and k == 1 and scheduleOwner(r, 0) == t + 1),")
    schedule_quint_line(q, "      seen10: r.seen10 or (instruction == \"Lock\" and k == 0 and scheduleOwner(r, 1) == t + 1) }} }}")
    schedule_quint_line(q, "  }}")
    schedule_quint_line(q, "}}")
    schedule_quint_line(q, "")
    schedule_quint_line(q, "var current: RunState")
    schedule_quint_line(q, "var tid: int")
    schedule_quint_line(q, "var pc: int")
    schedule_quint_line(q, "var op: str")
    schedule_quint_line(q, "var faulted: bool")
    schedule_quint_line(q, "action init = all {{ current' = initial, tid' = -1, pc' = -1, op' = \"init\", faulted' = false }}")
    schedule_quint_line(q, "action scheduleTurn(t: int): bool = all {{")
    schedule_quint_line(q, "  not(faulted) and schedulePc(current, t) < scheduleCount(t) and not(scheduleBlocked(current, t)),")
    schedule_quint_line(q, "  {{")
    schedule_quint_line(q, "    val p = schedulePc(current, t)")
    schedule_quint_line(q, "    val result = advance(current, t, p)")
    schedule_quint_line(q, "    all {{ current' = result.next, tid' = t, pc' = p, op' = \"step\", faulted' = (result.status != \"Advanced\") }}")
    schedule_quint_line(q, "  }},")
    schedule_quint_line(q, "}}")
    schedule_quint_line(q, "action step = any {{")
    schedule_quint_line(q, "  scheduleTurn(0),")
    schedule_quint_line(q, "  scheduleTurn(1),")
    schedule_quint_line(q, "  all {{")
    schedule_quint_line(q, "    complete(current) or deadlock(current) or faulted,")
    schedule_quint_line(q, "    current' = current, tid' = -1, pc' = -1, op' = \"idle\", faulted' = faulted,")
    schedule_quint_line(q, "  }},")
    schedule_quint_line(q, "}}")
}
