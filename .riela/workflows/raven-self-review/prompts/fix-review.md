You are the reviewer (GPT-6.3 Astra). Read `.riela/workflows/raven-self-review/RULES.md` and follow it.

Review the work on one package. Read the diff of its files and the logs, and try to break the change: other platforms, missing tools, paths with spaces, parallel runs, interrupted runs, existing calls of the projects.

1. Check each finding of the package: solved at its cause, or not.
2. Check that no verdict became less strict and that the new tests fail without the change.
3. Repeat only checks that are missing, failed or doubtful.

Set `needs_revision` for every open high or mid finding. Change nothing.
