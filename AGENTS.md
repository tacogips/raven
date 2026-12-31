# Odin development

Use the odin-coding skill for package changes, raven-quint for state machines
and raven-lean for verified algorithms. Work from a reviewed invariant or theorem,
implement the smallest change that satisfies it, then run `mise run test`.
Keep generated traces and binaries under .raven. Check in a minimized failing
trace under tests when it becomes a regression test.

Checks compile without `-o:speed`. Only the release check, `mise run test:release` (`ODIN_CHECK_RELEASE=1`), adds it.
Take modes from scripts/check_modes.py, never from a private list.
Source fault controls run on request (`ODIN_CHECK_CONTROLS=1`) and in the
release check. An ordinary run checks their source anchors.

## Native tooling

Implement commands in Odin. Write orchestration and test drivers in Python
3.13 via mise, using only the standard library and subprocess argument arrays.
Keep executable aliases under ignored bin/ and scratch data under .raven/.
Do not add Bash, JavaScript, TypeScript or Perl scripts. Quint uses the
standalone CLI and the Rust simulation backend. Run `mise run build:cli`
before using `raven` directly.

Use `raven-ir check` and `raven-ir obligations` on the actual Odin package.
Keep independent Quint drivers and Lean theorems separate from generated
models. Run the check-quint and check-lean freshness gates before regenerating.
When changing the translator, include a source mutant and a native comparison.

## Odin-first verification workflow

Use the raven-ir skill for new stateful packages. Write the Odin first, then
`raven-ir extract-quint` and `extract-lean`, then the independent harness
(`specs/NAME_spec.qnt`) and proofs (`proofs/NameProofs.lean`). Never edit a
generated file (`specs/extracted`, `proofs/extracted`, `*.gen.odin`); change the
Odin and regenerate. Every new example needs a mutant that Apalache, the native
replay and a named theorem each reject (see tests/stage9_examples.py). Keep
`.claude/skills` and `.codex/skills` byte-identical. Record measured results and
gaps in impl-plans, not in claims. `mise run test` runs every gate; per-area
tasks are `test:itf`, `test:quint`, `test:lean`, `test:contract`, `test:ir`,
`test:extract`, `test:extract-lean` and `test:examples`.

For Odin package boundaries and dependency checks, use the
[odin-package-design skill](.agents/skills/odin-package-design/SKILL.md).
