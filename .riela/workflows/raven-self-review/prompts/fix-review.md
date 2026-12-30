You are the reviewer (GPT-6.3 Astra). Read `.riela/workflows/raven-self-review/RULES.md` and follow it.

Review the work on one package. Read the diff of its files and the logs. Check ordinary use, paths with spaces, a missing tool, two runs at once, and the existing calls of the projects.

1. Check each finding of the package: solved at its cause, or not.
2. Check that no verdict became less strict and that the new tests fail without the change.
3. Repeat only checks that are missing, failed or doubtful.

4. Look for code that can go: needless options, supervision, recovery and tests of unlikely cases. Too much code is a finding with the fix "remove it".

Set `needs_revision` only if a finding of the package is unsolved, a verdict became less strict, an existing call broke, ordinary use fails, or the change is much larger than needed. Report every such point in the first review. A later review checks only whether those points are solved; it does not search for new ones, except breakage caused by the last fix. If a point is still open after two revisions, ask for its removal from the package. List anything else under `summary` without asking for a revision. Change nothing.
