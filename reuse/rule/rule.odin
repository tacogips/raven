package reuse_rule

// When a stored pass may stand for a run. No imports: raven-ir extracts this file to
// proofs/extracted/ReuseRule.lean.

FORMAT :: u32(1)

// SHA-256 as four big endian words.
Digest :: struct {
	a: u64,
	b: u64,
	c: u64,
	d: u64,
}

Outcome :: enum u8 {
	Unknown,
	Passed,
	Failed,
	No_Verdict,
}

Record :: struct {
	intact:  bool, // a regular file of the right form whose own checksum is right
	format:  u32,
	outcome: Outcome,
	key:     Digest,
}

Inputs :: struct {
	known:   bool, // every input of the part was found and read
	key:     Digest,
	witness: Digest, // which files were read: device, inode, size and status change time of each
}

same_digest :: proc(x: Digest, y: Digest) -> bool {
	return x.a == y.a && x.b == y.b && x.c == y.c && x.d == y.d
}

may_reuse :: proc(fresh: bool, now: Inputs, record: Record) -> bool {
	return !fresh && now.known && record.intact && record.format == FORMAT && record.outcome == .Passed && same_digest(record.key, now.key)
}

// before was taken before the part started, after when its last process had ended. The witness
// refuses inputs that were changed and changed back in between, which the key cannot show.
may_store :: proc(outcome: Outcome, before: Inputs, after: Inputs) -> bool {
	return outcome == .Passed && before.known && after.known && same_digest(before.key, after.key) && same_digest(before.witness, after.witness)
}

record_of :: proc(outcome: Outcome, before: Inputs) -> Record {
	return Record{intact = true, format = FORMAT, outcome = outcome, key = before.key}
}

// Exit status of a part: 0 passed, 3 no verdict.
outcome_of :: proc(code: i32) -> Outcome {
	if code == 0 {
		return .Passed
	}
	if code == 3 {
		return .No_Verdict
	}
	return .Failed
}

// A part runs unless its pass is reused, or its pass is reused and a part that runs needs its product.
must_run :: proc(reusable: bool, product_wanted: bool) -> bool {
	return !reusable || product_wanted
}
