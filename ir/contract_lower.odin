package ir

import "core:fmt"
import "core:odin/ast"

@(private)
contract_signature :: proc(c: ^Ctx, entry: ^Entry, pd: ^Proc_Decl) -> bool {
    if c.graph == nil || c.m.contract_manifest_hash == "" || entry.file == nil do return true
    origin := c.m.origins[pd.name]
    if pkg := entry.file.pkg.contract; pkg != nil {
        for &p in pkg.procs {
            if p.name == origin.source_name {
                entry.contract = &p
                if p.outcome != .Identity do entry.contract_slots = 1
                break
            }
        }
        if entry.contract == nil {
            c.m.refused = true
            return false
        }
    } else if origin.index == 0 {
        entry.contract_slots = c.graph.policy.choices[origin.source_name]
        if entry.contract_slots != 0 && (!origin.visible || entry.thread || entry.ptr_helper || entry.inst != nil) {
            diag(c, .E_CONTRACT, pd.span, "choice slots require an ordinary public entry")
            return false
        }
    }
    for i in 0..<entry.contract_slots {
        name := intern(c, fmt.tprintf("%s%d", CONTRACT_CHOICE_PREFIX, i))
        if c.m.refused || !add_param(c, pd, name, type_bool(), .Value) do return false
    }
    return true
}

@(private)
contract_check_requires :: proc(c: ^Ctx, entry: ^Entry, pd: ^Proc_Decl, out: ^[dynamic]^Stmt) {
    contract := entry.contract
    if contract == nil || len(contract.requires) == 0 do return
    sp := pd.span
    param := pd.locals[0]
    lhs := new_expr(c, sp, param.type, Local_Ref{0, param.name})
    condition: ^Expr
    for clause in contract.requires {
        rhs := collection_bool(c, clause.value != 0, sp) if param.type.kind == .Bool else collection_int(c, .U8, clause.value, sp)
        test := new_expr(c, sp, type_bool(), Binary{op = .Eq if clause.equal else .Ne, left = lhs, right = rhs})
        condition = test if condition == nil else new_expr(c, sp, type_bool(), Binary{op = .And, left = condition, right = test})
    }
    collection_tmp(c, out, collection_guard(c, .RequireContract, condition, sp), sp)
}

@(private)
contract_internal_call :: proc(c: ^Ctx, entry: ^Entry, sp: Source_Span) -> bool {
    if entry.contract_slots == 0 || entry.contract != nil do return true
    diag(c, .E_CONTRACT, sp, "an entry with contract choice inputs cannot be called internally")
    return false
}

@(private)
contract_args :: proc(c: ^Ctx, ce: ^ast.Call_Expr, entry: ^Entry, pd: ^Proc_Decl, sp: Source_Span) -> ([]^Expr, bool) {
    if entry.contract == nil do return lower_args(c, ce.args, pd, ce)
    if c.fn == nil || c.fn.contract_spec {
        diag(c, .E_CONTRACT, sp, "contract calls require an executable procedure body")
        return nil, false
    }
    visible := pd.param_count - entry.contract_slots
    if len(ce.args) != visible || has_named_args(ce.args) {
        diag(c, .E_ARITY, sp, "%s requires %d positional argument(s)", entry.contract.name, visible)
        return nil, false
    }
    // lifetime: the module owns the declaration and its parameter storage.
    view := pd^
    view.param_count = visible
    args, ok := lower_args(c, ce.args, &view, ce)
    if !ok do return nil, false
    choice := -1
    if entry.contract_slots != 0 {
        owner := c.fn.contract_entry
        if owner == nil || owner.contract != nil || c.fn.contract_blocked || c.fn.pointer.active ||
           c.cur_inst != nil || c.has_threads || c.fn.contract_next >= owner.contract_slots {
            diag(c, .E_CONTRACT, sp, "contract choice requires an unused slot in a direct public entry outside loops, defer, specs and concurrency")
            return nil, false
        }
        choice = c.fn.contract_next
        caller := &c.m.procs[c.fn.pi]
        slot := caller.param_count - owner.contract_slots + choice
        full, err := make([]^Expr, pd.param_count, c.m.alloc)
        if err != nil {
            c.m.refused = true
            return nil, false
        }
        copy(full, args)
        full[visible] = new_expr(c, sp, type_bool(), Local_Ref{slot, caller.locals[slot].name})
        args = full
        c.fn.contract_next += 1
    }
    contract_assume(c, sp, entry.file.pkg.contract.path, entry.contract.name, choice, len(entry.contract.requires) != 0)
    return args, !c.m.refused
}

@(private)
Contract_Scan :: struct {
    // lifetime: the syntax arena owns the choice lookup for the current validation pass.
    stubs: map[string]bool,
    first, limit: int,
    seen: [16]int,
    invalid: bool,
}

@(private = "file")
contract_scan_call :: proc(expr: ^Expr, raw: rawptr) {
    scan := cast(^Contract_Scan)raw
    call, found := expr.node.(Call)
    if !found || !scan.stubs[call.callee] do return
    if len(call.args) == 0 {
        scan.invalid = true
        return
    }
    ref, local := call.args[len(call.args) - 1].node.(Local_Ref)
    index := ref.id - scan.first
    if !local || index < 0 || index >= scan.limit {
        scan.invalid = true
        return
    }
    scan.seen[index] += 1
}

@(private)
contract_validate :: proc(c: ^Ctx, root: ^Package_Node) {
    if c.m.contract_manifest_hash == "" do return
    if c.m.schedule.present {
        contract_error(c, "$", "contract graphs cannot use the schedule fragment")
        return
    }
    for name in c.graph.policy.choices {
        e := root.by_name[name]
        if e == nil || e.kind != .Proc || e.contract_slots == 0 || e.failed {
            contract_error(c, fmt.tprintf("$.choices.%s", name), "choice entry is not an ordinary public procedure")
            return
        }
    }
    stubs := make(map[string]bool, c.graph.allocator)
    expanded := make(map[string]int, c.graph.allocator)
    for e in c.entries {
        if e.contract_slots == 0 do continue
        if e.contract != nil {
            stubs[e.name] = true
            if !stubs[e.name] {
                c.m.refused = true
                return
            }
        } else {
            expanded[e.name] = e.contract_slots
            if expanded[e.name] != e.contract_slots {
                c.m.refused = true
                return
            }
        }
    }
    for &p in c.m.procs {
        if !p.valid do continue
        for call in p.callees {
            if expanded[call.callee] != 0 {
                diag(c, .E_CONTRACT, call.span, "an entry with contract choice inputs cannot be called internally")
            }
        }
        count := expanded[p.name]
        scan := Contract_Scan{stubs = stubs, first = p.param_count - count, limit = count}
        // lifetime: the synchronous walk borrows the stack-owned scan.
        walk_stmts(p.body, &scan, contract_scan_call)
        walk_expr(p.decreases, &scan, contract_scan_call)
        if count != 0 && p.is_recursive do scan.invalid = true
        for i in 0..<count {
            if scan.seen[i] != 1 do scan.invalid = true
        }
        if scan.invalid {
            diag(c, .E_CONTRACT, p.span, "choice slots in %s are absent, reused, or evaluated recursively", p.name)
        }
    }
    // The graph's imports are installed first. Order calls by source span
    // within the lowering order of files, retaining nested call order at a tie.
    rows := c.m.contract_assumptions[:]
    order := make(map[string]int, c.graph.allocator)
    for f, i in c.m.files {
        order[f.name] = i
        if f.name not_in order { c.m.refused = true; return }
    }
    start := 0
    for row in rows {
        if row.procedure != "" do break
        start += 1
    }
    for i in start + 1..<len(rows) {
        row := rows[i]
        j := i
        for j > start && contract_row_before(row, rows[j - 1], order) {
            rows[j] = rows[j - 1]
            j -= 1
        }
        rows[j] = row
    }
}

@(private = "file")
contract_row_before :: proc(a, b: Contract_Assumption, order: map[string]int) -> bool {
    if a.span.file != b.span.file do return order[a.span.file] < order[b.span.file]
    if a.span.start_line != b.span.start_line do return a.span.start_line < b.span.start_line
    return a.span.start_col < b.span.start_col
}
