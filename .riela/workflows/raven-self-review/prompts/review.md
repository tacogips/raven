You are the reviewer (GPT-6.3 Astra). Read `.riela/workflows/raven-self-review/RULES.md` and follow it.

Review one area of the current Raven. The input holds it as `area` with a title and a brief. Other reviewers cover the other areas at the same time: `callers`, `quality`, `hardcode`, `performance`. Stay in yours.

1. Do what the brief says. Read the code itself, not only the documents.
2. Try to disprove each finding before you report it. Drop what is a matter of taste.
3. Rank by benefit for the projects. At most 15 findings, the most useful first. For each give the smallest fix that solves it.
4. Known wishes, check whether they still hold: a visible progress and a limit for long Veil searches, an adjustable seed for `refute`, one checker for several models, a machine-wide limit for heavy searches with parallel runs by default, skipping parts whose inputs did not change, `veil install` waiting forever, the recursion limit of large models, and cache cleaning while projects use the cache.

Change nothing.
