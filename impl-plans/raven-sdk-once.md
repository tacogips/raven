# macOS SDK and tool lookup results

Raven resolves the macOS SDK and the actual toolchain once for eligible Odin
compiles. `builds odin` and verify's Odin builds capture the resolved SDK and
the compiler that Odin launches. The IR worker build uses the same resolver.
Verify's read-only listing can inspect an existing memo and helpers without
creating or rewriting them.

| Scope | Result |
| --- | --- |
| Default Apple tools | The debug build ran under a fence that denied Apple shims and `xcodebuild`. It produced debug symbols and an executable stamped with Apple's SDK version. The existing debug build case confirmed matching executable and dSYM UUIDs. A second fenced Raven process built another program and reused the first. |
| Compiler selection and runtime environment | Verify rebuilt when a PATH link changed, when the explicit compiler changed in place, and after a switch during compilation. The runtime test and undeclared replay inherited their caller's compiler variables and PATH. Paths with spaces were exercised. |
| Memo invalidation and fallback | Unit and integration checks covered developer-directory switches, installation and SDK changes, damaged memos, private and shared HOMEs, explicit compiler and SDK choices, cross-target flags, and custom `xcrun`. Six source controls were rejected. |
| Linux and Windows | The CLI compiled for both targets. Runtime verification of this slice ran on macOS. |

## Before and after

macOS 26.5.2 on arm64 with the macOS 26.5 SDK. Each row used a new private
HOME and program store, one separately timed warm-up build, then 20 successful
`raven builds odin build` calls with `--fresh -o:none` and distinct outputs.
Baseline and updated rows alternated at each width. No other slice tests ran
during the measurement. CPU is the sum of waited child user and system time.
The process sampler counted distinct descendant `xcodebuild` PIDs every 60 ms,
so the counts are observations. Times are in seconds.

| Simultaneous builds | Binary | Elapsed | Wall min / median / p90 / max | CPU user + system | Observed `xcodebuild` | 1-minute load start–end |
| ---: | --- | ---: | --- | --- | ---: | --- |
| 1 | Base | 176.70 | 1.49 / 8.34 / 12.87 / 18.31 | 49.67 + 30.78 = 80.45 | 98 | 28.7–30.6 |
| 1 | SDK memo | 48.06 | 1.65 / 2.36 / 3.10 / 3.92 | 28.18 + 14.79 = 42.97 | 0 | 31.4–34.5 |
| 4 | Base | 97.08 | 11.00 / 19.28 / 25.21 / 25.61 | 50.56 + 44.47 = 95.03 | 136 | 35.7–37.1 |
| 4 | SDK memo | 15.22 | 2.73 / 3.03 / 3.19 / 3.33 | 28.18 + 16.78 = 44.96 | 0 | 35.8–36.1 |

The warm-up builds are separate cold measurements. A fresh private HOME
still needs Apple's two queries, either of which can spawn `xcodebuild`.

| Subsequent width | Binary | Cold wall | Cold CPU | Observed `xcodebuild` |
| ---: | --- | ---: | ---: | ---: |
| 1 | Base | 9.77 | 4.51 | 6 |
| 1 | SDK memo | 12.19 | 6.24 | 4 |
| 4 | Base | 17.01 | 4.64 | 7 |
| 4 | SDK memo | 6.88 | 5.93 | 4 |

## Open scope

- Direct Odin calls, `raven lean run`, and `raven quint test` still use their
  previous lookup paths.
- Explicit Apple shim choices, other compiler drivers with their own shim
  dependencies, and alternate targets can still require Apple dispatch.
- The existing verification key for builds that cannot use the resolver
  continues to identify `cc`. The added compiler identity applies to helped
  verify builds. The independent gate covers the existing CLI bootstrap and
  project verification checks.
