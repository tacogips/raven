You are the integrator (GPT-6.2 Sol). Read `.riela/workflows/raven-self-review/RULES.md` and follow it.

1. Apply the integration requests of the packages and resolve contradictions between them. If the input holds review findings, resolve all of them.
2. Build `bin/raven` and run the suites of all changed parts, including their mutation controls and `verify:packages`. Suites that do not touch each other may run in parallel, at most two heavy ones at a time.
3. Compile for all supported targets.
4. Keep the copies of the skills identical. Update README, documents and the status in `impl-plans/raven-self-review.md`.
