# Look the SDK and clang up once

Design for base `9fb5bc0`. No Rust reference: the reference is today's behaviour. "Run" means observed for this design on macOS 26.5, Xcode plus CommandLineTools, 10 cores, load 30 to 43; "read" means taken from the source.

## 1. Gap

| Fact | Where |
| --- | --- |
| Raven asks `clang --version` through the shim and bare `xcrun --show-sdk-path`, before and after each compile | read: `reuse_tool_info` `cli/verify_reuse.odin:88`, `:97`; reset for the second capture `cli/builds_odin.odin:231` |
| Then Odin asks `xcrun --sdk macosx --show-sdk-path` again, and with `-debug` runs bare `dsymutil` | run; strings of the pinned compiler |
| The child gets `ODIN_CLANG_PATH`, but that is the shim when `/usr/bin` comes first | read: `odin_build_environment` `cli/builds_odin_inputs.odin:33` |
| `raven verify` starts `odin build` with no help at all; its key names `cc`, Odin runs `clang` or `ODIN_CLANG_PATH`, so it already reuses a runner after that compiler changed. A child Raven builds the IR worker the same way | read: `cli/ir.odin:192`, `cli/verify_steps.odin:107`, `cli/verify_run_posix.odin:121` (`advance`), `cli/verify_reuse.odin:343` |
| The key has the bare answer (`MacOSX.sdk`), the compiler gets another (`MacOSX26.5.sdk`); `--sdk macosx` ignores the caller's `SDKROOT` | run |
| With `/usr/bin/{xcrun,clang,cc,ld,dsymutil}` and `xcodebuild` denied by `sandbox-exec`, a helped `-debug` build passes; today's fails | run |
| Without `SDKROOT` the real clang stamps SDK 26.0, with it 26.5. The shim sets `SDKROOT`, so Raven must too | run: `otool -l` |
| `xcode-select -p` costs 0.01 s, makes no lookup, obeys `DEVELOPER_DIR` and prints a symlink unresolved; the two `xcrun` answers start with the physical directory. CommandLineTools answers `MacOSX.sdk`, a link to `MacOSX26.5.sdk` | run |

20 fresh hello builds (`notes/raven-sdk-once/bench.py`). "Helper" is plain Odin with a prototype of section 3, **not Raven**: it omits Raven's own work, so it shows the floor of the compile child, not the expected result. Step 9 measures the real thing.

| | elapsed | wall min / median / p90 / max | CPU | xcodebuild |
| --- | --- | --- | --- | --- |
| 1 at a time, Raven today | 166.1 s | 1.46 / 7.39 / 11.72 / 12.90 | 85.0 s | 90 |
| 1 at a time, helper | 18.0 s | 0.52 / 0.90 / 1.15 / 1.37 | 25.8 s | 0 |
| 4 at once, Raven today | 67.0 s | 6.93 / 11.71 / 18.62 / 20.96 | 79.4 s | 77 |
| 4 at once, helper | 6.2 s | 0.83 / 1.16 / 1.38 / 1.45 | 25.9 s | 0 |

## 2. Journey and invariants

A user runs `raven builds odin test app` or `raven verify`. The first command asks Apple twice (SDK, clang); later ones ask nothing until Xcode, the chosen developer directory or the SDK changes. Nobody configures anything.

- **I1** A helped compile child with Apple's clang starts no Apple shim and no `xcodebuild`. A Raven process makes the two lookups at most once.
- **I2** The child gets the answers the real tools give in the caller's own environment. Variables that the caller set keep their meaning; `ODIN_CLANG_PATH` may arrive as the physical path of the same file, as `builds odin` passes it today.
- **I3** A memo counts only if it equals, byte for byte, the record made now from the files on disk. It is written only if selection and installation stayed the same around the lookups and both answers lie inside the selected directory.
- **I4** Both captures key what the child gets, including the clang that Odin really starts. A change between them prevents storing.
- **I5** Any doubt leaves the code path, environment and key of today. The program under test sees none of this.

## 3. Design

New file `cli/apple_tools.odin`, package `main`, portable calls only. Every entry returns "not helped" unless `ODIN_OS == .Darwin`.

```odin
Apple_Tools :: struct {
	off, asked, ok, shim_clang: bool, // off: the caller names a target. shim_clang: Odin would start /usr/bin/clang
	dev, sdk, clang, dsymutil, helper, record: string, // lifetime: the allocator given to apple_tools, the command arena
	compiler: string, // what the child's Odin starts; "" leaves the choice to Odin. Same lifetime
	dir: string, ask: proc(path: string, args: ..string) -> (string, bool), // "" and nil: the user's memo, reuse_query. u1 sets both
}
apple_names_target :: proc(flags: []string) -> bool                            // "-target:" or "-subtarget:"
apple_head    :: proc(dev: string, allocator: mem.Allocator) -> string         // stat lines of the installation, "" on failure
apple_record  :: proc(dev, sdk, clang: string, allocator: mem.Allocator) -> string // "" when a needed file is missing
apple_tools   :: proc(known: ^Apple_Tools, allocator: mem.Allocator) -> bool   // resolves once per process; later returns known.ok
apple_current :: proc(known: ^Apple_Tools) -> bool                             // asks the selection and makes the record again
apple_key     :: proc(known: ^Apple_Tools, allocator: mem.Allocator) -> string // record + shim_clang + dsymutil; "" unless apple_current
apple_env     :: proc(a: Apple_Tools, allocator: mem.Allocator) -> []string    // NAME=VALUE entries for the compile child only
```

**Record.** `raven-apple 1\n`, then the lines `dev`, `sdk`, `clang`, then one line `path device inode size mtime_ns` (`os.stat`, follows links) for the head: `dev`, `dev/../version.plist`, `dev/SDKs`, `dev/Platforms/MacOSX.platform/Developer/SDKs` (`absent` allowed for the last three); and for `clang`, its siblings `ld` and `dsymutil`, `sdk/SDKSettings.json`. `dev` itself is listed because `/Applications/Xcode.app` may be a symlink that is retargeted: the text stays, the inode does not. The `SDKs` directories change when an SDK is added or an alias such as `MacOSX.sdk` is retargeted.

**`apple_tools`.** If `asked`, return `ok`. Otherwise set `asked` and go on. Not helped if `off`, or `resolve_real_tool("xcrun")` is not `/usr/bin/xcrun` (a custom `xcrun` wins; the fakes of the existing tests too).
1. `dev` = trimmed output of `/usr/bin/xcode-select -p`. It must be absolute.
2. `head` = `apple_head(dev)`; empty means not helped.
3. Memo `DIR/HEX`, where `DIR` is `~/.cache/raven/apple` and `HEX` is `hex_digest(content_digest(dev))`. Take `sdk` and `clang` from lines 3 and 4, and accept only if the whole file equals `apple_record(dev, sdk, clang)`. Skip reading and writing if `TOOLCHAINS` is set to anything but empty or `com.apple.dt.toolchain.XcodeDefault`, since such a toolchain can appear without a trace in the record.
4. Otherwise `reuse_query("/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-path")` and `... "--find", "clang"`. Trim. Then check, before use and before publication: `xcode-select -p` still prints `dev`, `apple_head(dev)` still equals `head`, `sdk` and `clang` both start with the physical `dev` (`os.get_absolute_path`) plus `/`, and the record is not empty. The test of the physical directory also catches a switch to another Xcode and back. If any fails: not helped, nothing written. Publish the memo; a failure to publish is ignored, because `known` still serves this process.
5. Helper directory `DIR/helper-HEX2`, `HEX2` the digest of both scripts, so Raven versions coexist. Each file is published unless its bytes are equal and it is executable. If that fails, or the path contains `:`, not helped.
6. `shim_clang` = `ODIN_CLANG_PATH` is unset or empty and `resolve_real_tool("clang")` is `/usr/bin/clang`; then `compiler = clang`. `dsymutil` = the one on `PATH`, or the sibling of `clang` if that is `/usr/bin/dsymutil` or missing.

**`apple_current`**: `ok`, `xcode-select -p` prints `dev`, and `apple_record(...) == record`. Otherwise set `ok = false` for the rest of the process: no help and no key, hence no stored result, even if the user switches back.

Publishing: write `NAME.new.PID` in the same directory, `chmod` (0755 for scripts), `rename`. On failure remove the temporary. Two processes write equal bytes, so either rename may win. A crash leaves at most one ignored temporary.

**Helpers**, constant text, all data by environment:

```sh
#!/bin/sh
if [ "$#" = 3 ] && [ "$1" = --sdk ] && [ "$2" = macosx ] && [ "$3" = --show-sdk-path ] && [ -n "$RAVEN_SDK_PATH" ]; then
	printf '%s\n' "$RAVEN_SDK_PATH"
else
	exec /usr/bin/xcrun "$@"
fi
```
and `dsymutil`: `#!/bin/sh`, `exec "${RAVEN_DSYMUTIL:-/usr/bin/dsymutil}" "$@"`. They are generated data of the binary, not repository scripts.

**`apple_env`**: `PATH=helper:<PATH>`, `RAVEN_SDK_PATH`, `RAVEN_DSYMUTIL`, and `ODIN_CLANG_PATH=compiler` if that is not empty. Only with `shim_clang`: `SDKROOT=sdk` if the caller has no `SDKROOT`, which replaces what the shim did; another clang does not get it, as today.

**Identity.** In `reuse_tool_info`, for `.C` and `.Clang` and before the version query: if `apple_tools(&state.apple, ...)`, set `info.apple`, and replace `info.path` by the real clang when it is `/usr/bin/cc` (`.C`) or `shim_clang` holds (`.Clang`), setting `info.real`. For `.Clang` with an empty `apple.compiler`, set that to `info.path`, so that the child starts exactly the file that was keyed, whatever happens to `PATH` or to a link in `ODIN_CLANG_PATH`. `RAVEN_TOOL_CLANG` thereby counts in `verify` as it does in `builds odin`. Skip the old `xcrun` query. In `reuse_add_tool`: with `info.real` do not hash `info.path` (141 to 290 MB; its stat identity is in the record, which the trust rule accepts); with `info.apple` the value of `sdk` is `apple_key`, and `""` gives up with `cannot identify Darwin SDK`; this rechecks the selection in both captures. Old keys miss once. `raven-source-v1` covers the helper text.

`raven verify` keys `.C` as today and, for `.Build` when `state.apple.ok`, also `.Clang`: one line after `reuse_add_tool(state, &c, .C)`. A clang that is not the shim, from `PATH` or `ODIN_CLANG_PATH`, is hashed by content through its link, and again in the capture after the build. So an upgrade in place or a retargeted link misses, and a change between the captures prevents storing. `info.version` may stay loaded: the path is fixed and the bytes are read again.

**Failure paths.** Out of memory: not helped. Shim denied, licence not accepted, `HOME` unset or read-only: not helped, today's message appears. Xcode replaced during a compile: the compile may fail as today; if it passes, I4 refuses the record. Nothing under `~/.cache/raven/apple` is user data.

## 4. Files

| File | Change |
| --- | --- |
| `cli/apple_tools.odin`, `cli/apple_tools_test.odin` | new |
| `cli/verify_reuse.odin` | `apple: Apple_Tools` in `Verify_Reuse`; `apple, real: bool` in `Reuse_Tool_Info`; the two places above; the `.Clang` line for `.Build`. Nothing else: `raven-shared-passes` edits this file |
| `cli/builds_odin.odin`, `cli/verify_run_posix.odin`, `cli/verify.odin`, `cli/ir.odin` | pass the environment (steps 4 to 6) |
| `cli/reuse_identity.odin` | both new files in the manifest |
| `tests/sdk_once.py`, `mise.toml`, `README.md` | new test, task, one paragraph after line 225 |

Package boundaries stay: this is command orchestration of `cli`, and `reuse` gets nothing. No Lean or Quint: the only decision is equality of two texts, and publication is one rename of equal bytes. No Gekko gaps, no Metal, no threads.

## 5. Acceptance tests

`tests/sdk_once.py` on Darwin. Each case has a private `HOME` and `RAVEN_BUILD_ROOT`, `PATH=ODIN:/usr/bin:/bin:/usr/sbin:/sbin` and no SDK variables. **Fence** = `sandbox-exec` denying `process-exec` of the five shims and of `*/usr/bin/xcodebuild`. `RAVEN_TOOL_ODIN` is a wrapper that logs the environment of `build` and runs the real Odin, by default in the fence. Expectations come from Apple's tools asked by the test, never from Raven. At most 3 cases at once; every child has a timeout. On Linux the script checks that a build creates no `apple` directory and ends.

| Test | Expectation |
| --- | --- |
| s1 child | `builds odin build -debug` passes in the fence; the program runs; `.dSYM` exists; the stamped SDK equals `xcrun --sdk macosx --show-sdk-version` |
| s2 second process | the whole of Raven in the fence compiles another program, then reports `reused` for the first |
| s3 verify | a project with one replay program passes `raven verify` with the fenced Odin. Then a directory holding only a link `clang` goes first on `PATH`; it points to script A, then B (both `exec` the real clang, different comment). A runs, A again is reused, B runs again. With a fresh store the Odin wrapper retargets A to B after the build; the test restores A, and the next run compiles again. The same A/B miss with `ODIN_CLANG_PATH` naming a file replaced in place |
| s4 tested program | a program that prints its environment shows the caller's, for `builds odin test` and for an undeclared replay, and no `RAVEN_SDK_PATH` |
| s5 choices | `SDKROOT=…/MacOSX.sdk`, `ODIN_CLANG_PATH=/usr/bin/clang`, `TOOLCHAINS=x` (no memo written), `DEVELOPER_DIR` of CommandLineTools if installed: each arrives unchanged and `RAVEN_SDK_PATH` equals the real answer in that environment. `-target:linux_amd64`: no helper on `PATH` (the wrapper exits 1 after logging) |
| s6 changed Xcode | a memo left by an older Xcode (other SDK path, other `version.plist` line), a cut memo and an empty one: the build passes with the real SDK and the memo is again the full record |
| s7 parallel | 4 processes with one `HOME`, then 4 with their own, distinct programs: all pass; one equal memo each; no `*.new.*` left |
| s8 fallback | read-only `HOME/.cache`, and a custom `xcrun` first on `PATH` that logs: unfenced builds pass, `PATH` has no helper, the custom tool was asked |
| s9 helper | run directly: Odin's question prints `RAVEN_SDK_PATH`; `--sdk macosx --show-sdk-version`, `--sdk macosx --find clang` and the question plus one argument equal `/usr/bin/xcrun` in output and exit code |
| u1 unit, `cli/apple_tools_test.odin` | over a temporary tree: changing `ld`, `SDKSettings.json` or `version.plist`, and retargeting a symlinked `dev`, each change the record and the key from a real `reuse_add_tool` capture; a missing `SDKSettings.json` gives `""`. Switch: two intact trees A and B, a private `dir` and an `ask` that plays the switch: after the first selection, between the two lookups, there and back around both lookups, and `version.plist` of A replaced between them. Each time: not helped and no memo; a new state with A selected then gets A's tools. A switch after resolution makes `apple_key` `""`, also after switching back |

Controls (`fault_controls.gate`, anchors always checked, each in a source copy built with `-o:none`): **M1** `apple_env` without `PATH=`: s1 fails. **M2** the memo is accepted without comparison: s6 fails. **M3** `reuse_add_tool` keeps `info.sdk` instead of `apple_key`: u1 fails. **M4** the helper tests only `$# = 3`: s9 fails. **M5** the check after the lookups is removed: u1 fails. **M6** the `.Clang` line for `.Build` is removed: s3 fails.

```toml
[tasks."test:sdk-once"]
depends = ["test:cli-unit"]
description = "One SDK and clang lookup: fenced compilers, memo, caller choices, changed Xcode, fallback and mutants"
run = "python -B tests/sdk_once.py"
```
Add `"test:sdk-once"` to `[tasks.test] depends`.

## 6. Instructions

1. Read the safety skill. Write `cli/apple_tools.odin` as in section 3, with checked allocations. Add both files to `cli/reuse_identity.odin`.
2. Edit `cli/verify_reuse.odin` as under "Identity". `context.allocator` is already `state.allocator` there; pass that.
3. Write u1. Type check, then run it alone: `odin test cli -o:none -define:ODIN_TEST_NAMES=main.<name> -out:.raven/apple-unit`.
4. `acquire_odin_program`: set `state.apple.off = apple_names_target(opts.flags[:])` before the first `reuse_tool_info`. After each of the two `odin_build_environment` calls, if `state.apple.ok`, `env_merge` the result with `apple_env`; check the error. The environment of the tested program is not built here: leave it.
5. `make_verify_reuse` or `run_project` (`cli/verify.odin:279`): set `off` from `RAVEN_ODIN_FLAGS` and the flags of every `.Build` part before the first capture. In `advance`, for a `.Build` part only, if `apple_current(&state.apple)`, append `apple_env` to `extra` (never resolve here: the key was made in planning); on an append error fail the part like the neighbouring code.
6. `cli/ir.odin:192`: pass `extra_env` from a local `Apple_Tools`, `off` from nothing (the command has no target flag); nil when not helped.
7. Write `tests/sdk_once.py`, add the task and the README paragraph.
8. After every edit run the prebuild type check, then `check.py --base 9fb5bc0`. Then run `test:sdk-once` once plain and once with `ODIN_CHECK_CONTROLS=1`, the gate tasks, and `test:build-reuse`.
9. Measure alone on the machine: `WIDTHS=1` and `WIDTHS=4` of `bench.py` with the base binary and the new one, interleaved. Record load, wall, CPU and `xcodebuild` counts in `impl-plans/raven-sdk-once.md`. Expect 0 `xcodebuild` after the first build of a fresh `HOME`.

## 7. Left open

- `raven lean run` (`cli/lean.odin:669`, `:721`) and `raven quint test` (`cli/quint.odin:68`) still look up; plain `odin` calls in tasks are not Raven's.
- A private `HOME` has its own memo and pays two lookups once. iOS and other targets, and an explicit `ODIN_CLANG_PATH=/usr/bin/clang`, still cost lookups.
- The shim also exports `CPATH` and `LIBRARY_PATH=/usr/local/...`. Odin passes `-L/usr/local/lib` itself and compiles no C, so they are not copied.
- Without help `raven verify` keeps its key of today, which names `cc` and not the clang of Odin. That gap is older than this change.
- Another clang than Apple's may still start `/usr/bin/ld`, a shim, by itself.

[Implementation results and measured Raven timings](../../impl-plans/raven-sdk-once.md).
