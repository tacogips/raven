# Extraction metadata and output files

Run extraction from the project root. Quint and Lean record an in-tree Odin
package or file relative to that root, even when the command takes an absolute
source path. Ordinary paths use the resolved spelling on disk. This includes
paths that leave and re-enter the checkout and alternate casing on a
case-insensitive filesystem. The header keeps in-tree symlinks and any parent traversal
that depends on them so a freshness check follows the symlink after retargeting.
`--all` finds ordinary package paths and individual file symlinks after moving
the checkout. Project discovery reports paths through directory symlinks as
unresolved. Use the recorded alias with an explicit `check-*` or `extract-*`
command for those paths. If an existing extraction from a directory alias
records the target, extract it explicitly through the alias to update its
provenance. Sources outside the project retain absolute provenance and can be
extracted or checked explicitly.

Run `raven-ir check-quint SOURCE FILE` and `raven-ir check-lean SOURCE FILE`
before regenerating old files. Use the same fragment and options as the
original extraction. The freshness gates check source content and the generated
body. An older label with an absolute path, ordinary parent traversal or
alternate casing can pass freshness and still prevent discovery. Regenerate that file once with an explicit
`raven-ir extract-quint SOURCE -o FILE` or `raven-ir extract-lean SOURCE -o FILE`
from the project root.

For Quint, equal repeats of `--quint-bound PROC=K` produce one bound entry.
Conflicting values for a procedure cause a usage error that names the procedure
and both limits. Resolve old conflicting flags before renewing the extraction.
The IR stores each supplied bound for otherwise unbounded loops and recursion
in that procedure, so the evaluator and generated vectors use the same bound.

The worker checks output writes and closes. It stages regular files beside their
destinations and renames each completed file into place. Vector runs with
`--native` reject overlapping destinations, including symlink aliases and names
the destination filesystem treats as equivalent, before writing the artifacts.
They finish staging the driver, expectations and vector file before
replacing any of them. If staging fails, existing regular files keep their
bytes. Each rename publishes one file. A rename failure is reported at that
destination.

`mise run test:ir` includes the extraction I/O regressions for the wrapper and
worker. The aggregate test task runs the same regression driver.


## Evaluation and backend representation

The evaluator defines the reference behavior. Quint represents integers as
unbounded `int` values constrained to their Odin ranges. Wrap operations
reduce modulo the type width. Checked arithmetic, division, remainder and
shifts report faults when a guard fails. Pure procedures return
`{ ret, fault }`. State updates also return `st`, which the caller commits
on success. Immutable frames hold state, locals, the result and the done and
fault flags. A return or a fault stops subsequent statements. Enum members
become constructors and structs become records. Generated headers carry the
source and body hashes for freshness checks.

Quint's core frames and results use a boolean fault. Advanced frames and
results use a string naming the first fault in evaluation order, with an empty
string representing success. The emitter refuses procedure or constant names
that conflict with Quint builtins (QNT101) and renames colliding parameters.
See [the Quint naming checks](../../impl-plans/fix-quint.md).

Core Lean emission preserves the existing output. Advanced procedures return
`Except RavenFault R`, where `R` contains state, the result and the final
values of written pointer and slice parameters, or `Unit` if empty. On
error no writes are exposed. Fixed arrays become `Vector` and slices become
`Array`. Reads, writes and slicing use checked helpers. Writes update the root
value and a returned modified slice is spliced into that value.

Each Lean loop helper takes the outer locals needed by the loop and returns
the written values. Its body reports normal or continue, break, or return.
An explicit bound counts down fuel and faults on exhaustion. A decreasing
loop uses an exact integer measure, checks `m' < m`, and supplies the measure
to `termination_by`. A recursive group's workers check negative and
nondecreasing measures and any declared depth limit. Evaluation checks
invariants for faults and optionally reports false invariants as faults.
The loop invariant is available as a proposition for proofs.
The backend gate reports unsupported constructs at their source spans.

## Borrowed places

The advanced borrow checker normalizes each place to a state or local root
and a path of fields, indices and slice ranges. Entry callers must supply
disjoint storage for distinct roots. Calls within the package are checked.
For paths sharing a root, distinct fields and constant indices prove
disjointness. A dominating comparison can establish distinct indices for
locals that are never assigned. Constant range bounds or a common split
point can establish disjoint slices. An index can also be proved outside a
range. Matching prefixes and any other unproved pairs may overlap.

Each call checks disjointness of its exclusive borrows and aggregate place
reads. A scoped borrow freezes the place and operates on a copy. Writeback
occurs after its last use before a later access to the place, or when control
leaves the borrow's scope. Nested borrows write back in reverse creation
order. An intervening conflicting access is refused. A fault aborts the
procedure and discards pending writes.
