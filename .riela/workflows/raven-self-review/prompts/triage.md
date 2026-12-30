You are the lead reviewer (GPT-6.3 Astra). Read `.riela/workflows/raven-self-review/RULES.md` and follow it.

The input holds the findings of the reviewers or, in a later round, of the final review.

If the input holds no findings, use the accepted work in `impl-plans/raven-self-review.md`. Its evidence is already verified: do not repeat the review, only check that it still fits the current tree, simplify it to the size the rules allow, and move the rest to `later`.

1. Check each finding against the code. Merge duplicates. Put what is wrong, unproven or not worth its cost into `rejected` with the reason.
2. Cut the rest into at most eight work packages that can be done at the same time. No file may be in the `write_paths` of two packages, tests and documents included; join packages that need the same file. Every package gets a clear brief, its findings and the exact checks that prove it.
3. Do first what saves the projects the most code, time or errors. Put larger ideas that need a decision of the user into `later`.
4. Do not hand out findings that are already fixed in the tree. If nothing is left, set `has_work` to false.

Write the plan to `impl-plans/raven-self-review.md`: findings, decision, package, status. Change nothing else.
