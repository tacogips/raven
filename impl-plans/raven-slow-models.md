# Slow Quint model verification

Raven enforces 1,000 retried combinations by default. The terminal-state
check combines typechecked Quint JSON with a bounded probe. The guard check
counts independent choices above a guard and reports the cost if it rejects,
including when an idle action can run. Unknown products fall back to the
simulation rate and time safety net. See the [design](../docs/migration/raven-slow-models.md).

The original audit recorded 1,239 seconds for the terminating pattern and
1.6 seconds after repair, and 592 seconds for the guard pattern and 2.7
seconds after repair. Each used 1,000 samples of up to 60 steps. The focused
tests use small fixtures and measure detection and cleanup.

| Fixture | Base | With the change |
| --- | --- | --- |
| Terminal model, 20 samples of up to 60 steps | Full simulation passed in 0.3 s | A one-sample probe stopped after two steps. Raven reported 20,736 combinations and skipped the full simulation. The repaired model and the terminal idle template passed. |
| Guard model, four samples of up to three steps | Full simulation passed in 0.4 s | Raven reported 1,331 combinations above the guard before starting a model simulation. The repaired guard model passed in 0.4 s. |
| Sleeping simulator and child | The simulator returned success after 16 s | The 12 s elapsed backstop stopped both processes. TERM to Raven also removed both processes. |
| Reuse | No combination policy | The same effective limit reused a pass. Tightening the limit from 1,331 to 1,330 rejected the formerly passing model. The rate warning and time safety net settings preserved reuse. |

The focused task ran four Odin unit tests and 16 integration cases in 21.75 s
on macOS. With source controls enabled, it rejected six mutants in 39.91 s.
Five selected integration assertions rejected the base build. The Quint
launch-sharing task passed 53 Odin tests, ten integration cases, and seven
source controls. Seven targeted project verification cases passed. The
safety checker reported zero findings. The formal package still owns the analysis
and budget calculations. The CLI owns the child process, temporary
typecheck output, log, and diagnostics. The change adds no package
dependency or thread.

The CLI task passed with the caller's Odin override set. Four fixture scripts
now drop that override in child environments that select an Odin shim through
`PATH`. The real replay integration uses the caller's compiler selection.

The guard check establishes dependencies and sizes from supported typed IR.
It does not determine how often a guard rejects. The terminal probe samples
one trace and can miss a rare end. The CPU cap is per process and the elapsed
cap covers a waiting process group. Linux runtime verification and D6 through
D10 remain open. The wider repository gate is independent.
