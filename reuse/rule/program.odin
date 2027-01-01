package reuse_rule

// When a stored program may stand for a compilation, and what the store may remove.

// The digest covers the name of the program and its bytes. A size of 0 is no program.
Product :: struct {
	digest: Digest,
	size:   u64,
}

// named is what the record says, found is what lies in the store now.
may_reuse_program :: proc(fresh: bool, now: Inputs, record: Record, named: Product, found: Product) -> bool {
	return may_reuse(fresh, now, record) && named.size != 0 && named.size == found.size && same_digest(named.digest, found.digest)
}

fits :: proc(used: u64, size: u64, limit: u64) -> bool {
	return size <= limit && used <= limit - size
}

// Seconds. A path that was printed belongs to its reader for an hour.
HANDED_OUT :: u64(3600)

handed_out :: proc(now: u64, at: u64) -> bool {
	return at >= now || now - at < HANDED_OUT
}

may_remove :: proc(held: bool, printed: bool, now: u64, at: u64) -> bool {
	return !held && !(printed && handed_out(now, at))
}

// A default-limit store can retain recent programs while the disk has room.
RECENT_USE :: u64(14400)
DISK_RESERVE :: u64(17179869184)

roomy :: proc(soft: bool, known: bool, free: u64) -> bool {
	return soft && known && free >= DISK_RESERVE
}

spared :: proc(roomy: bool, now: u64, at: u64) -> bool {
	return roomy && (at >= now || now - at < RECENT_USE)
}
