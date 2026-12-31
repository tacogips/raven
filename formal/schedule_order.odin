package formal

import "core:mem"

SCHEDULE_DAY_MS :: 86_400_000

Schedule_Order :: struct {
	imported: [][]int, // lifetime: caller owns the import edges until schedule_order_destroy
	chain: []i64,     // owned; total milliseconds along the longest dependent chain
}

// Sort both edge kinds, then propagate the longest dependent chains in reverse order.
schedule_order :: proc(after, imported: [][]int, ms: []i64, allocator: mem.Allocator) -> (Schedule_Order, bool) {
	n := len(after)
	if (imported != nil && len(imported) != n) || (ms != nil && len(ms) != n) || n == max(int) {return {}, false}
	indegree, degree_err := make([]int, n, allocator)
	if degree_err != nil {return {}, false}
	defer delete(indegree, allocator)
	offset, offset_err := make([]int, n + 1, allocator)
	if offset_err != nil {return {}, false}
	defer delete(offset, allocator)
	count := 0
	for group in ([2][][]int{after, imported}) {
		for edges, part in group {
			if len(edges) > max(int) - count {return {}, false}
			count += len(edges)
			indegree[part] += len(edges)
			for previous in edges {
				if previous < 0 || previous >= n {return {}, false}
				offset[previous + 1] += 1
			}
		}
	}
	for i in 0 ..< n {offset[i + 1] += offset[i]}
	targets, target_err := make([]int, count, allocator)
	if target_err != nil {return {}, false}
	defer delete(targets, allocator)
	cursor, cursor_err := make([]int, n, allocator)
	if cursor_err != nil {return {}, false}
	defer delete(cursor, allocator)
	copy(cursor, offset[:n])
	for group in ([2][][]int{after, imported}) {
		for edges, part in group {
			for previous in edges {
				targets[cursor[previous]] = part
				cursor[previous] += 1
			}
		}
	}
	queue, queue_err := make([]int, n, allocator)
	if queue_err != nil {return {}, false}
	defer delete(queue, allocator)
	tail := 0
	for degree, i in indegree {
		if degree == 0 {queue[tail] = i; tail += 1}
	}
	for head := 0; head < tail; head += 1 {
		p := queue[head]
		for next in targets[offset[p]:offset[p + 1]] {
			indegree[next] -= 1
			if indegree[next] == 0 {queue[tail] = next; tail += 1}
		}
	}
	if tail != n {return {}, false}
	order := Schedule_Order{imported = imported}
	if ms == nil {return order, true}
	chain, chain_err := make([]i64, n, allocator)
	if chain_err != nil {return {}, false}
	for head := n - 1; head >= 0; head -= 1 {
		p := queue[head]
		longest: i64
		for next in targets[offset[p]:offset[p + 1]] {longest = max(longest, chain[next])}
		own := clamp(ms[p], 0, SCHEDULE_DAY_MS)
		chain[p] = longest + min(own, max(i64) - longest)
	}
	order.chain = chain
	return order, true
}

schedule_order_destroy :: proc(order: ^Schedule_Order, allocator: mem.Allocator) {
	delete(order.chain, allocator)
	order^ = {}
}
