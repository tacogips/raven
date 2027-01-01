# Shared pass implementation evidence

The performance comparison used two linked worktrees of a scratch Emaki clone
at `d8409834` and `94e61b5a`, with four jobs and a fresh build root for each
version of Raven. It selected 11 parts from the bento grid, chart view, charts,
code input, diagram, diagram catalog, diagram command, and diagram edit.
The Raven dependency was checked out at its pinned revision from a local clone.
The comparison covers a bounded selection of Emaki.

| Raven | Worktree | Ran | Reused | Wall time | Start load, 1 min |
| --- | --- | ---: | ---: | ---: | ---: |
| Base `9fb5bc0` | A | 11 | 0 | 164.70 s | 41.79 |
| Base `9fb5bc0` | B | 11 | 0 | 151.55 s | 35.99 |
| Shared passes | A | 11 | 0 | 109.12 s | 36.67 |
| Shared passes | B | 2 | 9 | 36.69 s | 31.77 |

All four measured commands exited 0. The second shared run built and ran the
bento grid replay. The eight Lean proofs and the Quint model reused passes.
The earlier broader selection failed because it needed uninitialized
submodules and an explicit Lean toolchain path. Load varied across the runs.
