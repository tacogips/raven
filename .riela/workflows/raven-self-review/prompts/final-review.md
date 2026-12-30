You are the lead reviewer (GPT-6.3 Astra). Read `.riela/workflows/raven-self-review/RULES.md` and follow it.

If you or an earlier final review already reported findings, follow the rule for later final reviews in RULES.md: check those findings and the last fix only, and skip steps 1, 2 and 4.

1. Review the combined diff against the starting commit: correctness, simplicity, hardcoded values, wasted work, documents.
2. Take three of the listed projects with different setups. Use copies in private folders and check that their existing Raven calls still work with the new `bin/raven`.
3. Set `needs_revision` if the current work has an open high or mid finding.
4. Otherwise look again for missed points in all four areas. Never set both flags. Set `needs_iteration` only for findings with a clear benefit that are not in `later`, and list them.
5. List in `consumer_changes` what projects can delete or simplify now, as patterns without project names.

Change nothing.
