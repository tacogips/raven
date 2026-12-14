"""Checked text and trace edits for run.py. Every edit must change its input.

    python tools.py cut IN OUT MARKER          keep the text before the line MARKER
    python tools.py subst IN OUT FROM TO       replace FROM (must occur exactly once)
    python tools.py perturb IN OUT STATE FIELD add 1 to an integer state field
                                               (STATE is an index or "last")
    python tools.py nonrecord IN OUT           replace state 1 by {"#set":[]}
    python tools.py states IN                  print the number of states
"""

import json
import re
import sys


def fail(message: str) -> None:
    print("tools: " + message, file=sys.stderr)
    sys.exit(3)


def reject_constant(name: str):
    fail("invalid JSON constant " + name)


def load(text: str):
    return json.loads(text, parse_constant=reject_constant)


def to_int(value) -> int:
    """BigInt semantics: an int or an ASCII decimal string, nothing else."""
    if isinstance(value, bool) or not isinstance(value, (int, str)):
        fail(f"not an integer: {value!r}")
    if isinstance(value, str) and not re.fullmatch(r"-?[0-9]+", value, re.ASCII):
        fail(f"not an integer: {value!r}")
    return int(value)


def dump(trace) -> str:
    return json.dumps(trace, separators=(",", ":"), ensure_ascii=False, allow_nan=False)


def main(argv: list[str]) -> None:
    mode, inp, out, a, b = (argv + [None] * 5)[:5]
    with open(inp, "rb") as handle:
        text = handle.read().decode("utf-8", errors="replace")

    def write(content: str) -> None:
        with open(out, "wb") as handle:
            handle.write(content.encode("utf-8"))

    if mode == "cut":
        at = text.find("\n" + a + "\n")
        if at < 0:
            fail(f"marker {a} not found in {inp}")
        write(text[: at + 1])
    elif mode == "subst":
        if len(text.split(a)) != 2:
            fail(f"expected exactly one '{a}' in {inp}")
        write(text.replace(a, b, 1))
    elif mode == "perturb":
        trace = load(text)
        states = trace["states"]
        if a == "last":
            k = len(states) - 1
        elif a is not None and re.fullmatch(r"-?[0-9]+", a, re.ASCII):
            k = int(a)
        else:
            k = -1
        state = states[k] if 0 <= k < len(states) else None
        if not state or b not in state:
            fail(f"no field {b} in state {a}")
        value = state[b]
        big = to_int(value["#bigint"]) if isinstance(value, dict) else to_int(value)
        state[b] = {"#bigint": str(big + 1)}
        write(dump(trace))
    elif mode == "nonrecord":
        trace = load(text)
        if len(trace["states"]) < 2:
            fail("need two states")
        trace["states"][1] = {"#set": []}
        write(dump(trace))
    elif mode == "states":
        print(len(load(text)["states"]))
    else:
        fail("unknown mode " + str(mode))


if __name__ == "__main__":
    main(sys.argv[1:])
