# Rules for every step

- Work only in this Raven worktree. Read `AGENTS.md`, `README.md` and the
  odin-coding skill first.
- `.raven/self-review/projects.txt` lists the projects that use Raven. Read them,
  never write to them, never run their complete tests and never stop their
  processes. Some are private: do not put project names, their code or local
  paths into tracked files. Describe the pattern instead.
- `~/.builds/veil` or the folder named in the Raven configuration is shared by
  all projects. Never install into it, clean it or change it. Never write to
  `~/.quint` or `~/.elan`. Use private folders for experiments and delete them.
- The machine is shared: at most two heavy processes per step. Never stop a
  process you did not start.
- No verdict may become less strict. Never delete or weaken a check, invariant,
  bound or mutant. An intended behaviour change needs a test and a line in the
  documents.
- Supported targets are Linux (amd64, arm64) and macOS arm64. Run checks on macOS
  arm64 only and compile for the others.
- Raven is a developer tool on one user's machine. Solve what happens in ordinary
  use: normal runs, wrong input, Ctrl-C, a failing or missing tool, two runs at
  once. Do not add code for processes suspended or killed at a chosen instant,
  blocked output pipes, hostile file changes during a run, or similar cases.
- The simplest change that solves the finding wins. A package normally adds at
  most 300 lines outside tests. If a finding needs new supervision, journals,
  locks or recovery steps beyond that, leave it out and report it as `later`.
- Prefer removing code to adding it. A new command or option needs at least two
  projects that would use it. Existing calls keep working, or the message says
  what to use instead.
- Run the checks of the changed part, not the complete `mise run test`. Read the
  complete log and exit code of each check. Never report a check that did not run
  or did not finish as passed.
- Report only what you verified. Every finding names file and line and has
  evidence: a reproduction, a measurement or the exact code.
- No commit, push or tag. English, no emojis.
- The first final review reports everything it finds. Every later one checks only
  whether the open points are solved and whether the last fix broke something.
  Points that need unusual input, such as different Unicode forms, other letter
  case or paths that leave and re-enter the checkout, go to `later` in the plan
  and never need a revision. If their fix takes more than a few lines, drop it.
