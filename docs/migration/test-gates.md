# Selecting standalone test gates

Stages 7–9 accept space-separated positional phase names or a comma-separated
value in the corresponding environment variable. Positional names take
precedence. With neither source supplied, the stage selects every phase in the
table. An empty name or an unknown name rejects the entire selection, including
selections that also contain valid names.

| Driver | Variable | Phases |
| --- | --- | --- |
| `tests/stage7_extract_quint.py` | `STAGE7_PHASES` | `unit`, `check`, `diff`, `verify`, `replay` |
| `tests/stage8_extract_lean.py` | `STAGE8_PHASES` | `unit`, `check`, `build`, `diff`, `prove`, `negative`, `mutants` |
| `tests/stage9_examples.py` | `STAGE9_PHASES` | `check`, `diff`, `verify`, `replay`, `prove`, `negative`, `mutants`, `skills` |

The aggregate test task runs the phase-selection regression. Run it directly
with `mise exec -- python -B tests/test_phase_selection.py`.

The [native helper runner](../../tests/native_helpers/run.py) sets umask `022`
before creating fixtures or starting workers. Both fixture creation and the
programs under test use that mask. Mode comparisons against the recorded
goldens remain exact.
