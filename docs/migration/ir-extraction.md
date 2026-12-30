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
