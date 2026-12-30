#+build !windows
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/info"
import "core:time"
import "../reuse"

@(private)
Verify_Slots :: struct {
	pool: reuse.Slot_Pool,
	inherited: string, // lifetime: the command arena owns this path and pool.dir.
	inherited_used: bool,
	disabled: bool,
	waiting: bool,
	since: time.Tick,
	announced: bool,
	wait_time: time.Duration,
}

verify_slots :: proc(configured: int, inherited: string) -> Verify_Slots {
	count := configured
	dir := trim_trailing_slashes(audit_cache_dir("RAVEN_VERIFY_SLOT_DIR", ".cache/raven/verify-slots"))
	if count == 0 {
		memory, _, _, _, known := info.ram_stats()
		count = reuse.slot_count(os.get_processor_core_count(), memory if known else 0)
	}
	valid := ""
	prefix := join_path(dir, "slot.")
	if is_absolute(dir) && strings.has_prefix(inherited, prefix) {
		index, ok := strconv.parse_int(inherited[len(prefix):], 10)
		if ok && inherited == fmt.aprintf("%s%d", prefix, index) && reuse.slot_taken(dir, index, context.allocator) {
			valid = inherited
		}
	}
	return {pool = {dir = dir, count = count, allocator = context.allocator}, inherited = valid}
}

verify_slot_take :: proc(s: ^Verify_Slots) -> (reuse.Slot, bool, bool) {
	if s.inherited != "" && !s.inherited_used {
		s.inherited_used = true
		return {}, true, true
	}
	if s.disabled {return {}, false, true}
	slot, status := reuse.slot_try(&s.pool)
	switch status {
	case .Got: return slot, false, true
	case .Waiting:
		if !s.announced {
			fmt.eprintfln("raven: waiting for one of %d verification slots", s.pool.count)
			s.announced = true
		}
		return {}, false, false
	case .Failed:
		verify_slots_disable(s)
	}
	return {}, false, true
}

verify_slots_disable :: proc(s: ^Verify_Slots) {
	if !s.disabled {
		fmt.eprintfln("raven: cannot use the verification slots in %s; running without the shared limit", s.pool.dir)
		s.disabled = true
	}
}

verify_slot_wait :: proc(s: ^Verify_Slots, waiting: bool) {
	s.waiting = waiting
	if waiting && s.since == {} {
		s.since = time.tick_now()
	} else if !waiting && s.since != {} {
		s.wait_time += time.tick_since(s.since)
		s.since = {}
	}
}

verify_slots_close :: proc(s: ^Verify_Slots) {
	reuse.slot_leave(&s.pool)
	verify_slot_wait(s, false)
	if s.announced {
		fmt.eprintfln("raven: parts waited %.1f s for a verification slot", time.duration_seconds(s.wait_time))
	}
}
