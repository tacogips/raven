---
name: raven-builds
description: Locate Raven verification outputs and create isolated run directories when writing tests, mise tasks, or agent workflows. Use for .raven links, per-checkout storage, temporary HOME overrides, and output migration.
---

# Raven verification directories

Run from the target checkout root. Use its pinned Raven executable when
available. Substitute `.raven/raven` or `bin/raven` for `raven` below if
the project builds a local CLI. Follow the project's bootstrap task first.
A standalone installation can use `raven builds prepare` before writing.

## Start a verification run

Resolve the active directory before changing HOME, XDG_CONFIG_HOME or
the working directory. Capture the command separately so a failed lookup
stops the script before mktemp runs. Quote each expansion, including paths
with spaces. Shell strict mode does not require an absolute path.

```sh
set -eu
output=$(raven home)
test -n "$output" && test -d "$output" || exit 1
run=$(mktemp -d "$output/verify.XXXXXXXX")
printf '%s\n' "$run"
```

Keep verification binaries, traces and logs in this run directory. Pass
the captured directory to child processes. For concurrent checkouts,
resolve each checkout separately. Use the project's Odin scratch helper
for compiler intermediates. Clean up only directories created by your run.

## Diagnose placement

- `raven home` reports the active directory. It follows an existing link,
  preserves a real local directory and reports the configured destination
  before setup. Lookup creates nothing. Investigate a dangling link or a
  failed lookup before writing anything.
- `raven builds path` reports the configured destination. It can differ
  from the active directory until migration. Let Raven apply RAVEN_BUILD_ROOT
  or the user config at `~/.config/raven/config.toml` and derive the checkout
  hash. Never hardcode a mount, home directory, project name or hash.
- Compare existing directories by filesystem identity, for example
  `test "$output" -ef .raven`. Keep machine-specific paths out of tracked
  tests and workflow definitions.
- Use `raven builds migrate` only for an intended migration with writers
  stopped. Recheck both paths afterward. Preserve existing evidence on
  conflicts and report the failure.
