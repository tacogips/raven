#+build !windows
package main

// Runs a plan with at most `jobs` parts at a time. No threads: every step is one child of
// this process, awaited with waitpid(-1). Model commands run in bounded process groups.
// Everything lives in the command arena.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sys/posix"
import "core:time"
import "../formal"
import "../reuse"
import q "../quint-odin"

@(private = "file")
Running :: struct {
	part:    int,
	steps:   []Step,
	next:    int,
	short:   bool,
	group_names: []string,
	process: os.Process,
	start:   time.Tick,
	cpu_us:  i64,
	step_start: time.Tick,
	step_cpu_us: i64,
	probe_wall_ms: i64,
	bound: int,
	wall_killed: bool,
	limits: Model_Limits,
	choices: formal.Choices,
	notes: [dynamic]string,
	stopped: string,
	log:     string,
	manifest: string,
	slot:    reuse.Slot,
	borrowed_slot: bool,
	environment, removed: []string,
}

@(private = "file")
Run :: struct {
	plan:     formal.Plan,
	budget:   formal.Budget,
	dirs:     []string,
	results:  []Part_Result,
	schedule: formal.Schedule,
	running:  [dynamic]Running,
	raven:    string,
	odin_env: []string,
	slots: Verify_Slots,
	audits: string,
	decided: Together,
	// lifetime: run_project owns reuse_state until the runner returns.
	reuse_state: ^Verify_Reuse,
}

@(private = "file")
append_log :: proc(log: string, text: string) -> bool {
	f, err := os.open(log, {.Write, .Create, .Append}, os.Permissions_Default_File)
	if err != nil {return false}
	_, write_err := os.write_string(f, text)
	close_err := os.close(f)
	return write_err == nil && close_err == nil
}

@(private = "file")
trace_files :: proc(dir: string) -> (files: []string, err: os.Error) {
	out := make([dynamic]string)
	infos, read_err := os.read_directory_by_path(dir, -1, context.allocator)
	if read_err != nil {return nil, read_err}
	for info in infos {
		if strings.has_suffix(info.name, ".itf.json") {append(&out, join_path(dir, info.name))}
	}
	slice.sort(out[:])
	return out[:], nil
}

// A run that is only an assertion leaves a trace whose vars array is empty. ok is false
// when the trace cannot be read or has no vars array.
@(private = "file")
stateless :: proc(path: string) -> (empty, ok: bool) {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {return false, false}
	value, json_err := q.json_parse(data, context.allocator)
	if json_err != nil {return false, false}
	root, is_object := value.(q.Json_Object)
	if !is_object {return false, false}
	for member in root {
		if member.key == "vars" {
			vars, is_array := member.value.(q.Json_Array)
			return is_array && len(vars) == 0, is_array
		}
	}
	return false, false
}

// Appends the traces a runner step is given; message is the reason the step cannot run.
@(private = "file")
with_traces :: proc(step: Step, log: string) -> (argv: []string, message: string) {
	out := make([dynamic]string)
	append(&out, ..step.argv)
	for dir in step.runner_traces {
		files, err := trace_files(dir)
		if err != nil {return nil, fmt.aprintf("cannot read trace directory %s: %v", dir, err)}
		append(&out, ..files)
	}
	if step.run_traces != "" {
		files, err := trace_files(step.run_traces)
		if err != nil {return nil, fmt.aprintf("cannot read trace directory %s: %v", step.run_traces, err)}
		for path in files {
			empty, ok := stateless(path)
			if !ok {return nil, fmt.aprintf("unreadable trace of a run: %s", path)}
			if empty {
				append_log(log, fmt.aprintf("not replayed: %s has no state variables\n", basename(path)))
			} else {
				append(&out, path)
			}
		}
	}
	if (len(step.runner_traces) > 0 || step.run_traces != "") && len(out) == len(step.argv) {
		return nil, "no trace with state variables"
	}
	// safety: the result lives in the caller's arena or the command arena and is never deleted alone
	return out[:], ""
}

// lifetime: the runner owns r and the currently executing part owns p.
// Starts the process of the next step that has one. done is true when the part ended.
@(private = "file")
advance :: proc(r: ^Run, p: ^Running) -> (done: bool, code: int) {
	for p.next < len(p.steps) {
		step := p.steps[p.next]
		if step.probe {
			p.choices = read_model_choices(r.dirs[p.part])
			probe_can_confirm := p.choices.certain && p.choices.exhaustive && !p.choices.open
			if p.choices.enabled || p.choices.product <= p.limits.combinations ||
			   (p.choices.guard.product > p.limits.combinations && !probe_can_confirm) {
				if p.choices.guard.product > p.limits.combinations {
					return true, stop_for_combinations(p, guard_warning(model_name(r.plan, p.part), p.choices.guard, p.limits.combinations))
				}
				if p.choices.open {
					model_note(p, choices_note(model_name(r.plan, p.part), p.choices))
				}
				p.next += 1
				continue
			}
		}
		if step.problem != "" {
			append_log(p.log, fmt.aprintf("%s\n", step.problem))
			return true, EXIT_FAILURE
		}
		if step.make_dir != "" && !mkdir_p(step.make_dir) {
			append_log(p.log, fmt.aprintf("cannot create %s\n", step.make_dir))
			return true, EXIT_FAILURE
		}
		if step.write_path != "" {
			if err := os.write_entire_file(step.write_path, transmute([]byte)step.write_text); err != nil {
				append_log(p.log, fmt.aprintf("cannot write %s: %v\n", step.write_path, err))
				return true, EXIT_FAILURE
			}
		}
		if step.copy_from != "" {
			if err := os.copy_file(step.copy_to, step.copy_from); err != nil {
				append_log(p.log, fmt.aprintf("cannot copy %s to %s: %v\n", step.copy_from, step.copy_to, err))
				return true, EXIT_FAILURE
			}
		}
		if len(step.argv) == 0 {
			p.next += 1
			continue
		}
		argv, message := with_traces(step, p.log)
		if message != "" {
			append_log(p.log, fmt.aprintf("%s\n", message))
			return true, EXIT_FAILURE
		}
		header := strings.concatenate({"$ ", strings.join(argv, " "), "\n"})
		if !append_log(p.log, header) {return true, EXIT_FAILURE}
		program := argv[0]
		if !strings.contains_rune(program, '/') {
			found := false
			program, found = find_tool(program)
			if !found {
				append_log(p.log, fmt.aprintf("cannot find %q on PATH\n", argv[0]))
				return true, EXIT_NOT_FOUND
			}
		}
		log, log_err := os.open(p.log, {.Write, .Append})
		if log_err != nil {return true, EXIT_FAILURE}
		null_in, null_err := os.open("/dev/null", {.Read})
		if null_err != nil {
			os.close(log)
			return true, EXIT_FAILURE
		}
		command := make([]string, len(argv))
		copy(command, argv)
		command[0] = program
		desc := os.Process_Desc{command = command, stdin = null_in, stdout = log, stderr = log}
		extra, extra_err := make([dynamic]string, 0, len(step.env)+3)
		if extra_err != nil {
			os.close(null_in)
			os.close(log)
			return true, EXIT_FAILURE
		}
		defer delete(extra)
		append(&extra, ..step.env)
		if r.plan.parts[p.part].kind == .Build && apple_current(&r.reuse_state.apple) {
			apple_extra, err := apple_env(r.reuse_state.apple, context.allocator)
			if err != nil {
				r.reuse_state.apple.ok = false
			} else if _, push_err := append(&extra, ..apple_extra); push_err != nil {
				os.close(null_in)
				os.close(log)
				append_log(p.log, "cannot allocate child environment\n")
				return true, EXIT_FAILURE
			}
		}
		slot_path := ""
		if p.borrowed_slot {
			slot_path = r.slots.inherited
		} else if p.slot.lock != 0 {
			slot_path = fmt.aprintf("%s/slot.%d", r.slots.pool.dir, p.slot.index)
			if !reuse.slot_lend(p.slot, true) {
				reuse.slot_release(&p.slot)
				verify_slots_disable(&r.slots)
				slot_path = ""
			}
		}
		if slot_path != "" {append(&extra, strings.concatenate({"RAVEN_VERIFY_SLOT=", slot_path}))}
		if program == r.raven && len(argv) > 1 && argv[1] == "lean" {
			if r.audits != "" {append(&extra, strings.concatenate({"RAVEN_AUDIT_RESULTS=", r.audits}))}
			append(&extra, strings.concatenate({LEAN_VERIFIED_ENV, "=", p.manifest}))
		}
		if len(extra) > 0 || len(p.removed) > 0 {
			env_err: mem.Allocator_Error
			desc.env, env_err = env_merge(p.environment, extra[:], p.removed)
			if env_err != nil {
				os.close(null_in)
				os.close(log)
				append_log(p.log, "cannot allocate child environment\n")
				return true, EXIT_FAILURE
			}
		}
		p.bound, p.wall_killed = 0, false
		before: posix.sigset_t
		if p.limits.stop > 0 {
			p.bound = max(1, p.limits.stop - int(max(p.cpu_us, 0) / 1_000_000))
			if step.probe {p.bound = PROBE_SECONDS}
			desc.command = limited_command(r.raven, p.bound, command)
			if desc.command == nil {
				os.close(null_in)
				os.close(log)
				return true, EXIT_FAILURE
			}
			before = block_signals()
		}
		p.step_start = time.tick_now()
		process, start_err := os.process_start(desc)
		if p.bound > 0 {
			if start_err == nil && !group_add(posix.pid_t(process.pid)) {
				group_end(posix.pid_t(process.pid))
				wait_exit_code(process)
				restore_signals(before)
				os.close(null_in)
				os.close(log)
				append_log(p.log, "cannot register verification process group\n")
				return true, EXIT_FAILURE
			}
			restore_signals(before)
		}
		if p.slot.lock != 0 && !reuse.slot_lend(p.slot, false) {
			append_log(p.log, "cannot reset the verification slot descriptor\n")
		}
		os.close(null_in)
		os.close(log)
		if start_err != nil {
			append_log(p.log, fmt.aprintf("cannot start %q: %v\n", program, start_err))
			missing := !os.exists(program)
			return true, EXIT_NOT_FOUND if missing else EXIT_NOT_EXECUTABLE
		}
		p.process = process
		return false, 0
	}
	return true, 0
}

// The process of the current step ended with code. Validate its products before advancing.
@(private = "file")
step_result :: proc(p: Running, code: int) -> int {
	step := p.steps[p.next]
	if code != 0 || step.count_dir == "" {return code}
	files, err := trace_files(step.count_dir)
	if err != nil {
		append_log(p.log, fmt.aprintf("cannot read trace directory %s: %v\n", step.count_dir, err))
		return EXIT_FAILURE
	}
	found := len(files)
	if !trace_count_matches(found, step.count) {
		expected := "at least 1" if step.count < 0 else fmt.aprint(step.count)
		append_log(p.log, fmt.aprintf("Incomplete trace set: found %d, expected %s\n", found, expected))
		return EXIT_FAILURE
	}
	return 0
}

// lifetime: the runner owns r and the currently executing part owns p.
@(private = "file")
advance_part :: proc(r: ^Run, p: ^Running, previous: int) -> (done: bool, code: int) {
	ended, result := true, previous
	if previous == 0 {
		for {
			ended, result = advance(r, p)
			if !ended || result == 0 || p.stopped != "" || p.next >= len(p.steps) || !p.steps[p.next].probe {break}
			if p.choices.guard.product > p.limits.combinations {
				return true, stop_for_combinations(p, guard_warning(model_name(r.plan, p.part), p.choices.guard, p.limits.combinations))
			}
			model_note(p, choices_note(model_name(r.plan, p.part), p.choices))
			p.next += 1
		}
	}
	if !ended || result == 0 || !p.short {return ended, result}

	dir := r.dirs[p.part]
	if os.remove_all(join_path(dir, "random")) != nil || os.remove_all(join_path(dir, "runs")) != nil ||
	   os.write_entire_file(p.log, "") != nil {
		append_log(p.log, "cannot clear the incomplete model run before retrying\n")
		return true, EXIT_FAILURE
	}
	p.short, p.next = false, 0
	p.steps = part_steps(r.plan.parts[p.part], r.plan, r.dirs, p.part, r.raven, r.odin_env)
	return advance(r, p)
}

// lifetime: the runner owns r for the duration of this call.
@(private = "file")
group_result :: proc(r: ^Run, p: Running, code: int) {
	if code != 0 || len(p.steps) == 0 {return}
	if r.plan.parts[p.part].tool == .Simulations {
		r.decided.names[p.part] = "\n"
		return
	}
	text, ok := read_text(join_path(r.dirs[p.part], "witnessed"))
	if !ok || text == "" || !strings.has_suffix(text, "\n") {return}
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		if !slice.contains(p.group_names, line) {return}
	}
	report, err := strings.concatenate({"\n", text})
	if err == nil {r.decided.names[p.part] = report}
}

@(private = "file")
report :: proc(r: ^Run, part: int, passed: bool) {
	p := r.plan.parts[part]
	if p.kind == .Tool && passed {return}
	fmt.printfln("%s %s (%.1f s)", "ok     " if passed else "FAIL   ", part_label(r.plan, part), r.results[part].seconds)
}

@(private = "file")
finish_part :: proc(r: ^Run, p: ^Running, step_code: int) {
	code := step_code
	if formal.group_tool(r.plan.parts[p.part].tool) {
		group_result(r, p^, step_code)
		if p.stopped != "" {r.decided.stopped[p.part] = p.stopped}
		code = 0
	}
	elapsed := time.tick_since(p.start)
	wall_ms := i64(elapsed / time.Millisecond)
	cpu_ms := p.cpu_us / 1000 if p.cpu_us >= 0 else -1
	verdict: formal.Time_Verdict
	if p.stopped == "" && r.plan.parts[p.part].kind != .Tool && r.plan.parts[p.part].kind != .Setup {
		entry, found := verify_part_budget(r.budget, r.plan, p.part)
		verdict = formal.time_verdict(r.budget, entry, found, wall_ms, cpu_ms)
	}
	reuse.slot_release(&p.slot)
	if p.borrowed_slot {r.slots.inherited_used = false}
	passed := code == 0
	r.results[p.part] = Part_Result{state = .Passed if passed else .Failed, code = code, seconds = time.duration_seconds(elapsed), log = p.log,
		cpu_ms = cpu_ms, verdict = verdict, notes = p.notes[:], stopped = p.stopped}
	formal.schedule_finish(&r.schedule, p.part, passed)
	report(r, p.part, passed)
	verify_after_part(r.reuse_state, p.part, code, r.budget.enforced && verdict == .Slow, r.dirs[p.part])
}

// Starts parts while the schedule allows it.
@(private = "file")
fill :: proc(r: ^Run) {
	r.slots.waiting = false
	for formal.schedule_ready(&r.schedule) {
		slot, borrowed, ready := verify_slot_take(&r.slots)
		if !ready {
			verify_slot_wait(&r.slots, true)
			return
		}
		part, _ := formal.schedule_next(&r.schedule)
		p := Running{part = part, start = time.tick_now(), log = join_path(r.dirs[part], "log.txt"),
			slot = slot, borrowed_slot = borrowed}
		if reserve(&r.running, len(r.running)+1) != nil || !mkdir_p(r.dirs[part]) || !append_log(p.log, "") {
			finish_part(r, &p, EXIT_FAILURE)
			continue
		}
		policy := start_env_policy(r.plan.parts[part], r.reuse_state.choices[part].before.known)
		items, err := os.environ(context.allocator)
		if err != nil {
			append_log(p.log, "cannot read environment for verification part\n")
			finish_part(r, &p, EXIT_FAILURE)
			continue
		}
		p.environment = items
		if policy.mode != .Unclaimed {
			keyed, removed, alloc_err := part_environment(items, policy, context.allocator)
			delete(keyed)
			if alloc_err != nil {
				append_log(p.log, "cannot filter environment for verification part\n")
				finish_part(r, &p, EXIT_FAILURE)
				continue
			}
			p.removed = removed
			if policy.mode == .Declared_Replay && len(removed) > 0 {
				if !append_log(p.log, fmt.aprintf("raven: declared inputs: the replay does not see %s\n", strings.join(removed, ", "))) {
					finish_part(r, &p, EXIT_FAILURE)
					continue
				}
			}
		}
		p.manifest = lean_share_for(r.reuse_state, r.dirs, part)
		item := r.plan.parts[part]
		p.limits = model_limits(r.budget, r.plan, part)
		if item.kind == .Model {
			if group, found := formal.together_of(r.plan, part); found && r.decided.stopped[group] != "" {
				p.stopped = r.decided.stopped[group]
				append_log(p.log, p.stopped)
				finish_part(r, &p, EXIT_FAILURE)
				continue
			}
		}
		if formal.group_tool(item.tool) {
			names, members, names_err := formal.together_names(r.plan, r.reuse_state.run_parts, part, context.allocator)
			if names_err == nil && members >= 2 && (item.tool != .Witnesses || len(names) >= 2) {
				if item.tool == .Simulations {
					p.limits.combinations = common_combinations(r.budget, r.plan, part, r.reuse_state.run_parts)
				}
				if item.tool != .Simulations || p.limits.combinations != 0 {
					p.group_names = names
					p.steps = group_steps(item, r.dirs[part], r.raven, names)
				}
			}
		} else {
			p.steps, p.short = short_steps(item, r.plan, r.dirs, part, r.raven, r.odin_env, r.decided)
			if item.kind == .Refute && p.short {
				message := fmt.aprintf("violated %s: simulator, reached in the common search of %s\n", item.property, item.path)
				if !append_log(p.log, message) {
					p.steps = part_steps(item, r.plan, r.dirs, part, r.raven, r.odin_env)
				}
				p.short = false
			}
		}
		done, code := advance_part(r, &p, 0)
		if done {
			finish_part(r, &p, code)
		} else {
			append(&r.running, p)
		}
	}
	reuse.slot_leave(&r.slots.pool)
	verify_slot_wait(&r.slots, false)
}

@(private = "file")
children_cpu_us :: proc() -> i64 {
	usage: posix.rusage
	if posix.getrusage(.CHILDREN, &usage) != .OK {return -1}
	user, system := usage.ru_utime, usage.ru_stime
	micros := i64(user.tv_usec) + i64(system.tv_usec)
	user_seconds, system_seconds := i64(user.tv_sec), i64(system.tv_sec)
	limit := (max(i64) - micros) / 1_000_000
	if user_seconds < 0 || system_seconds < 0 || user_seconds > limit || system_seconds > limit - user_seconds {
		return -1
	}
	return (user_seconds + system_seconds) * 1_000_000 + micros
}

// The results in plan order; blocked parts have no log. ok is false after a lost child.
run_plan :: proc(plan: formal.Plan, budget: formal.Budget, dir: string, jobs: int, reuse_state: ^Verify_Reuse, slot_count: int, inherited_slot: string) -> (results: []Part_Result, ok: bool) {
	exe, exe_err := os.get_executable_path(context.allocator)
	if exe_err != nil {
		fail(EXIT_FAILURE, "cannot locate the running binary: %v", exe_err)
		return nil, false
	}
	after, after_err := make([][]int, len(plan.parts), context.allocator)
	imported, imported_err := make([][]int, len(plan.parts), context.allocator)
	if after_err != nil || imported_err != nil {return nil, false}
	decided, decided_err := make([]string, len(plan.parts))
	if decided_err != nil {return nil, false}
	stopped, stopped_err := make([]string, len(plan.parts))
	if stopped_err != nil {return nil, false}
	dirs := make([]string, len(plan.parts))
	for part, i in plan.parts {
		after[i] = part.after
		imported[i] = part.imported
		dirs[i] = part_directory(dir, plan, i)
	}
	order, ordered := formal.schedule_order(after, imported, verify_times_read(reuse_state), context.allocator)
	if !ordered {order = {}}
	defer formal.schedule_order_destroy(&order, context.allocator)
	schedule, made := formal.schedule_make(after, jobs, context.allocator, order)
	if !made {
		fail(EXIT_FAILURE, "cannot make the schedule")
		return nil, false
	}
	r := Run {
		plan     = plan,
		budget   = budget,
		dirs     = dirs,
		results  = make([]Part_Result, len(plan.parts)),
		schedule = schedule,
		decided  = {names = decided, stopped = stopped},
		running  = make([dynamic]Running),
		raven    = exe,
		odin_env = reuse_state.odin_env,
		reuse_state = reuse_state,
		slots = verify_slots(slot_count, inherited_slot),
	}
	defer verify_slots_close(&r.slots)
	audits := join_path(dir, "audits")
	if os.make_directory(audits, {.Read_User, .Write_User, .Execute_User}) == nil {
		r.audits = audits
	}
	defer if r.audits != "" {os.remove_all(r.audits)}
	for runs, i in reuse_state.run_parts {
		if !runs {
			formal.schedule_preset(&r.schedule, i)
			r.results[i] = Part_Result{state = .Passed, reused = plan.parts[i].kind != .Tool}
		}
	}
	if !group_signals() {
		fail(EXIT_FAILURE, "cannot install verification process-group handlers")
		return r.results, false
	}
	defer group_signals_end()
	fill(&r)
	for !formal.schedule_settled(r.schedule) {
		if len(r.running) == 0 && !r.slots.waiting {
			fail(EXIT_FAILURE, "internal error: parts wait but none runs")
			return r.results, false
		}
		status: i32
		pid: posix.pid_t
		cpu_us: i64 = -1
		wait_err: posix.Errno
		if len(r.running) > 0 {
			flags: posix.Wait_Flags
			if r.slots.waiting || has_limited_children(&r) {flags = {.NOHANG}}
			before := children_cpu_us()
			pid = posix.waitpid(-1, &status, flags)
			if pid == -1 {wait_err = posix.errno()}
			after := children_cpu_us()
			if before >= 0 && after >= before {cpu_us = after - before}
		}
		if pid == 0 {
			for &running in r.running {enforce_wall_limit(&running)}
			if r.slots.waiting {
				time.sleep(50*time.Millisecond)
				fill(&r)
			} else {
				time.sleep(10*time.Millisecond)
			}
			continue
		}
		if pid == -1 && wait_err == .EINTR {continue}
		if pid == -1 {
			fail(EXIT_FAILURE, "waiting for the children failed")
			for p in r.running {fail(EXIT_FAILURE, "still running: %s", part_label(plan, p.part))}
			return r.results, false
		}
		if !posix.WIFEXITED(status) && !posix.WIFSIGNALED(status) {continue}
		at := -1
		for p, i in r.running {
			if posix.pid_t(p.process.pid) == pid {at = i}
		}
		if at < 0 {
			fail(EXIT_FAILURE, "internal error: an unknown child ended")
			return r.results, false
		}
		code := 128 + int(posix.WTERMSIG(status)) if posix.WIFSIGNALED(status) else int(posix.WEXITSTATUS(status))
		p := r.running[at]
		if p.bound > 0 {
			// The leader was reaped. Signal any remaining group members, then forget the group.
			group_end(pid, leader_alive = false)
			group_remove(pid)
		}
		p.step_cpu_us = cpu_us
		if p.steps[p.next].probe {
			p.probe_wall_ms += i64(time.tick_since(p.step_start) / time.Millisecond)
		} else {
			if cpu_us < 0 || p.cpu_us < 0 || cpu_us > max(i64) - p.cpu_us {
				p.cpu_us = -1
			} else {
				p.cpu_us += cpu_us
			}
		}
		// On Linux the handle of a process is a pidfd that the caller of waitpid closes.
		when ODIN_OS == .Linux {
			if p.process.handle != max(uintptr) {posix.close(posix.FD(p.process.handle))}
		}
		previous := verify_step_status(&r, &p, code)
		if previous == 0 {p.next += 1}
		done, part_code := advance_part(&r, &p, previous)
		if done {
			unordered_remove(&r.running, at)
			finish_part(&r, &p, part_code)
		} else {
			r.running[at] = p
		}
		fill(&r)
	}
	for state, i in r.schedule.states {
		if state == .Blocked {r.results[i] = Part_Result{state = .Blocked}}
	}
	verify_times_write(reuse_state, r.results)
	return r.results, true
}

@(private = "file")
PROBE_SECONDS :: 10

@(private = "file")
read_model_choices :: proc(dir: string) -> formal.Choices {
	if text, ok := read_text(join_path(dir, "choices")); ok {
		if choices, parsed := formal.choices_parse(text); parsed {return choices}
	}
	return {}
}

// lifetime: the runner owns the current part and its notes live in the command arena.
@(private = "file")
model_note :: proc(p: ^Running, note: string) {
	if note == "" {return}
	fmt.println(note)
	if _, err := append(&p.notes, note); err != nil {
		append_log(p.log, "cannot retain model diagnostic for the summary\n")
	}
}

// lifetime: the runner owns p; the message belongs to its command arena.
@(private = "file")
stop_for_combinations :: proc(p: ^Running, message: string) -> int {
	p.stopped = message
	p.short = false
	fmt.println(message)
	append_log(p.log, fmt.aprintf("%s\n", message))
	return EXIT_FAILURE
}

// lifetime: the runner owns r and its currently executing part owns p.
@(private = "file")
verify_step_status :: proc(r: ^Run, p: ^Running, code: int) -> int {
	step := p.steps[p.next]
	over := p.bound > 0 && code != 0 && (p.wall_killed ||
		code == 128 + int(posix.Signal.SIGXCPU) || p.step_cpu_us / 1_000_000 >= i64(p.bound))
	config := r.plan.parts[p.part].config
	if step.probe {
		answer: formal.Probe_Answer
		taken: int
		if code == 0 {
			text, _ := read_text(p.log)
			answer, taken = formal.probe_answer(text[strings.last_index(text, "\n$ ") + 1:], config.steps)
			if answer == .Ended && p.choices.certain && p.choices.exhaustive && !p.choices.open {
				return stop_for_combinations(p, choices_warning(model_name(r.plan, p.part), p.choices, p.limits.combinations, taken, config.steps))
			}
		}
		if p.choices.guard.product > p.limits.combinations {
			return stop_for_combinations(p, guard_warning(model_name(r.plan, p.part), p.choices.guard, p.limits.combinations))
		}
		if answer != .Runs_On || p.choices.open {
			model_note(p, choices_note(model_name(r.plan, p.part), p.choices))
		}
		return 0
	}
	if over {
		p.stopped = stop_message(model_name(r.plan, p.part), p.limits.stop, p.wall_killed, p.choices, p.limits.combinations, r.budget)
		p.short = false
		append_log(p.log, p.stopped)
		return EXIT_FAILURE
	}
	result := step_result(p^, code)
	if result == 0 && step.simulates && p.limits.rate != 0 {
		text, _ := read_text(p.log)
		wall_ms, ok := formal.simulation_ms(text[strings.last_index(text, "\n$ ") + 1:])
		if ok {
			cpu_ms := p.step_cpu_us / 1000
			tenths, slow := formal.slow_rate(config.samples, wall_ms, cpu_ms, p.limits.rate)
			if slow {
				model_note(p, rate_warning(model_name(r.plan, p.part), config.samples, min(wall_ms, cpu_ms), tenths, p.limits.rate, p.choices, p.limits.combinations))
			}
		}
	}
	return result
}

// lifetime: the runner owns r and all its executing parts.
@(private = "file")
has_limited_children :: proc(r: ^Run) -> bool {
	for p in r.running {
		if p.bound > 0 {return true}
	}
	return false
}

// lifetime: the currently executing part owns p.
@(private = "file")
enforce_wall_limit :: proc(p: ^Running) {
	if p.bound == 0 || p.wall_killed {return}
	limit := i64(p.limits.stop) * formal.WALL_FACTOR * 1000
	elapsed := i64(time.tick_since(p.start) / time.Millisecond) - p.probe_wall_ms
	if p.steps[p.next].probe {
		limit = i64(p.bound) * formal.WALL_FACTOR * 1000
		elapsed = i64(time.tick_since(p.step_start) / time.Millisecond)
	}
	if elapsed > limit {
		p.wall_killed = true
		group_end(posix.pid_t(p.process.pid))
	}
}

verify_system :: proc() -> string {
	info: posix.utsname
	if posix.uname(&info) != 0 {return ""}
	return fmt.aprintf("%s %s", cstring(&info.sysname[0]), cstring(&info.release[0]))
}
