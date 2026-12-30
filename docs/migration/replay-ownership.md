# Replay allocation ownership

`replay_trace` and `contract_replay_trace` borrow the decoded `Trace` and path
for the duration of the call. You can keep both in your own temporary storage,
call either replay API, and reuse them after it returns. Call `destroy_trace`
when you finish with the trace.

Use the allocator supplied to the decoders for action and expected-state data.
That data stays live through the end of the step. Replay installs separate
private `context.temp_allocator` scratch for callbacks, including `cleanup`.
Callbacks can call `free_all(context.temp_allocator)` while decoded data and
saved diagnostics remain valid. Keep returned action names and diff strings
live until the callback returns so replay can copy them. Replay clears scratch
after each step and releases it after cleanup. Use `context.allocator` for data
that must survive into later steps, and release state-owned allocations in
`cleanup`.

On failure, the returned `Failure` owns copies of its path, action, detail,
source metadata, and field differences. Those copies remain valid after the
trace and caller scratch are released. Call `destroy_failure` with the same
`context.allocator` that was active during replay.
