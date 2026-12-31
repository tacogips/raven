# Recorded Quint IR for the definedness tests

`definedness.qnt.txt` contains the source for these fixtures. Copy it to a
scratch file named `definedness.qnt` and use Quint 0.35.0:

```sh
quint compile definedness.qnt --invariant NAME[,NAME...] --out compiled.json
```

Use the properties from `veil_definedness_guards` in order for
`definedness.json`. Compile each `refused*` property on its own for the
corresponding fixture. The recordings keep the selected declarations and
their dependencies, the lookup IDs and qualifiers, the types of definitions
and parameters, and the concrete read and update effects of the two selected
actions.

`reviewed.qnt.txt` and `reviewed.json` record the additional guard positions
from the adversarial review. Compile the properties in
`veil_reviewed_guard_positions` in order to reproduce the recording.

For the two coverage recordings, copy `coverage.qnt.txt` to `coverage.qnt`.
Compile `safe` with the default selectors for `coverage-step.json`, or with
`--init incompleteInit --step completeStep` for `coverage-init.json`.

Copy `simulated.qnt.txt` to `simulated.qnt` and record the simulator's
violating run (exit 1) with Quint 0.35.0:

```sh
quint run simulated.qnt --main r --backend rust --invariant falseProperty --max-samples 1 --max-steps 2 --seed 42 --out simulated.json
```
