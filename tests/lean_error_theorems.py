"""lean_error_theorems.py LOG PROOF_FILE

Prints, one per line, the declarations of PROOF_FILE that contain an error reported in LOG
(a Lean compiler log). An error is attributed to the last `theorem` / `def` / `structure` /
`inductive` that starts at or before its line, so a mutation test can say *which* proved
statement a mutant broke instead of only that something failed.
"""

import os
import re
import sys


def read_text(path: str) -> str:
    with open(path, "rb") as handle:
        return handle.read().decode("utf-8", errors="replace")


def main(argv: list[str]) -> int:
    if len(argv) < 2 or not argv[0] or not argv[1]:
        print("usage: lean_error_theorems.py LOG PROOF_FILE", file=sys.stderr)
        return 2
    log, proof = argv[0], argv[1]
    start_re = re.compile(r"(?:theorem|lemma|def|structure|inductive)\s+([A-Za-z0-9_.']+)")
    err_re = re.compile(r"(\S[^\r\n]*\.lean):(\d+):\d+: error", re.ASCII)
    starts = []
    for i, text in enumerate(read_text(proof).split("\n")):
        m = start_re.match(text)
        if m:
            starts.append((i + 1, m.group(1)))
    failed = set()
    for text in read_text(log).split("\n"):
        m = err_re.match(text)
        if not m or os.path.basename(m.group(1)) != os.path.basename(proof):
            continue
        line = int(m.group(2))
        owner = None
        for start_line, name in starts:
            if start_line <= line:
                owner = name
        failed.add(owner if owner is not None else "(header)")
    for name in sorted(failed):
        print(name)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
