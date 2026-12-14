"""replace_once.py IN OUT FROM TO

Writes OUT = IN with FROM replaced by TO. FROM must occur exactly once (literal text),
so a mutant that silently did not apply, or applied twice, fails the test run.
"""

import json
import sys


def main(argv: list[str]) -> int:
    if len(argv) < 4:
        print("usage: replace_once.py IN OUT FROM TO", file=sys.stderr)
        return 2
    input_path, output_path, old, new = argv[:4]
    with open(input_path, "rb") as handle:
        text = handle.read().decode("utf-8", errors="replace")
    count = text.count(old) if old else -1
    if count != 1:
        print(
            f"replace_once: expected exactly one occurrence of {json.dumps(old, ensure_ascii=False)} in {input_path}, found {count}",
            file=sys.stderr,
        )
        return 1
    with open(output_path, "wb") as handle:
        handle.write(text.replace(old, new, 1).encode("utf-8"))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
