package ir

import "core:strings"

// lifetime: the extractor owns the emitter, its module and the output builder.
@(private)
emit_schedule_lean :: proc(q: ^LA, body: ^strings.Builder) {
    m := q.m
    for name in ([]string{
        "RunState", "StepStatus", "initial", "advance", "complete", "deadlock", "race", "inversion",
        "scheduleCount", "schedulePc", "scheduleOp", "scheduleMutex", "scheduleOwner",
        "scheduleBlocked", "scheduleValid", "scheduleBody", "scheduleCommit",
    }) {
        la_claim(q, name, "the bounded schedule", Source_Span{})
    }
    if len(q.diags) != 0 {
        return
    }
    q.b = body^
    st := q.ltype["State"]
    schedule_lean_line(q, "structure RunState where")
    schedule_lean_line(q, "  st : %s", st)
    schedule_lean_line(q, "  pc0 : Nat")
    schedule_lean_line(q, "  pc1 : Nat")
    schedule_lean_line(q, "  seen01 : Bool")
    schedule_lean_line(q, "  seen10 : Bool")
    schedule_lean_line(q, "  deriving Repr, DecidableEq")
    schedule_lean_line(q, "inductive StepStatus where")
    for status in Step_Status {
        schedule_lean_line(q, "  | %v", status)
    }
    schedule_lean_line(q, "  deriving Repr, DecidableEq")
    schedule_lean_line(q, "def initial : RunState := ⟨⟨0, 0, 0, 0, 0, 0, false, false⟩, 0, 0, false, false⟩")
    schedule_lean_line(q, "def scheduleCount (t : Nat) : Nat := if t == 0 then %d else %d", m.schedule.count[0], m.schedule.count[1])
    schedule_lean_line(q, "def schedulePc (r : RunState) (t : Nat) : Nat := if t == 0 then r.pc0 else r.pc1")
    schedule_lean_line(q, "def scheduleOp : Nat → Nat → String")
    for count, tid in m.schedule.count {
        for pc in 0..<count {
            schedule_lean_line(q, "  | %d, %d => \"%v\"", tid, pc, m.schedule.steps[tid][pc].op)
        }
    }
    schedule_lean_line(q, "  | _, _ => \"Invalid\"")
    schedule_lean_line(q, "def scheduleMutex (t p : Nat) : Nat :=")
    for count, tid in m.schedule.count {
        for pc in 0..<count {
            if m.schedule.steps[tid][pc].mutex == 1 {
                schedule_lean_line(q, "  if t == %d && p == %d then 1 else", tid, pc)
            }
        }
    }
    schedule_lean_line(q, "  0")
    schedule_lean_line(q, "def scheduleOwner (r : RunState) (k : Nat) : Nat :=")
    schedule_lean_line(q, "  if k == 0 then r.st.%s.toNat else r.st.%s.toNat", lval("m0"), lval("m1"))
    schedule_lean_line(q, "def scheduleValid (r : RunState) : Bool :=")
    schedule_lean_line(q, "  decide (scheduleOwner r 0 ≤ 2) && decide (scheduleOwner r 1 ≤ 2) &&")
    schedule_lean_line(q, "  decide (r.pc0 ≤ scheduleCount 0) && decide (r.pc1 ≤ scheduleCount 1)")
    schedule_lean_line(q, "def scheduleBlocked (r : RunState) (t : Nat) : Bool :=")
    schedule_lean_line(q, "  let p := schedulePc r t")
    schedule_lean_line(q, "  scheduleOp t p == \"Lock\" && scheduleOwner r (scheduleMutex t p) == 2 - t")
    schedule_lean_line(q, "def complete (r : RunState) : Bool :=")
    schedule_lean_line(q, "  scheduleValid r && r.pc0 == scheduleCount 0 && r.pc1 == scheduleCount 1")
    schedule_lean_line(q, "def deadlock (r : RunState) : Bool :=")
    schedule_lean_line(q, "  scheduleValid r && !complete r &&")
    schedule_lean_line(q, "  (r.pc0 == scheduleCount 0 || scheduleBlocked r 0) && (r.pc1 == scheduleCount 1 || scheduleBlocked r 1)")
    schedule_lean_line(q, "def race (r : RunState) : Bool :=")
    schedule_lean_line(q, "  let left := scheduleOp 0 r.pc0")
    schedule_lean_line(q, "  let right := scheduleOp 1 r.pc1")
    schedule_lean_line(q, "  scheduleValid r && ((left == \"Write_Add\" && (right == \"Read\" || right == \"Write_Add\")) ||")
    schedule_lean_line(q, "    (left == \"Read\" && right == \"Write_Add\"))")
    schedule_lean_line(q, "def inversion (r : RunState) : Bool := scheduleValid r && r.seen01 && r.seen10")
    schedule_lean_line(q, "def scheduleBody (s : %s) : Nat → Nat → Except RavenFault %s", st, st)
    for count, tid in m.schedule.count {
        for pc in 0..<count {
            step := m.schedule.steps[tid][pc]
            schedule_lean_line(q, "  | %d, %d => %s s", tid, pc, q.lproc[m.procs[step.proc_index].name])
        }
    }
    schedule_lean_line(q, "  | _, _ => .ok s")
    schedule_lean_line(q, "def scheduleCommit (r : RunState) (t p k : Nat) (instruction : String)")
    schedule_lean_line(q, "    (body : Except RavenFault %s) : Except RavenFault (RunState × StepStatus) := do", st)
    schedule_lean_line(q, "  let s ← body")
    schedule_lean_line(q, "  return (⟨s, (if t == 0 then p + 1 else r.pc0), (if t == 1 then p + 1 else r.pc1),")
    schedule_lean_line(q, "    r.seen01 || (instruction == \"Lock\" && k == 1 && scheduleOwner r 0 == t + 1),")
    schedule_lean_line(q, "    r.seen10 || (instruction == \"Lock\" && k == 0 && scheduleOwner r 1 == t + 1)⟩, .Advanced)")
    schedule_lean_line(q, "def advance (r : RunState) (t p : Nat) : Except RavenFault (RunState × StepStatus) :=")
    schedule_lean_line(q, "  let instruction := scheduleOp t p")
    schedule_lean_line(q, "  let k := scheduleMutex t p")
    schedule_lean_line(q, "  let owner := scheduleOwner r k")
    schedule_lean_line(q, "  if !scheduleValid r || (t != 0 && t != 1) || p != schedulePc r t then .ok (r, .Invalid)")
    schedule_lean_line(q, "  else if p == scheduleCount t then .ok (r, .Done)")
    schedule_lean_line(q, "  else if instruction == \"Lock\" && owner == t + 1 then .ok (r, .Double_Lock)")
    schedule_lean_line(q, "  else if instruction == \"Lock\" && owner != 0 then .ok (r, .Blocked)")
    schedule_lean_line(q, "  else if instruction == \"Unlock\" && owner != t + 1 then .ok (r, .Unowned)")
    schedule_lean_line(q, "  else scheduleCommit r t p k instruction (scheduleBody r.st t p)")
    schedule_lean_line(q, "")
    body^ = q.b
}
