"""Builds mutants of the rate-limiter contract for tests/stage5_contract.

    python rl_mutate.py lean-full OUT.lean       mutated semantics, proofs kept
                                                 (the proof gate must reject it)
    python rl_mutate.py lean-semantics OUT.lean  mutated semantics only, cut at the
                                                 PROOFS marker (compiles, so the
                                                 oracle comparison can catch it)
    python rl_mutate.py quint TRACE OUT.json     perturb one recorded Quint state

Every mutation must actually change its input; otherwise this fails.
"""

import json
import re
import sys

MAX_SAFE_INTEGER = 2**53 - 1


def fail(message: str) -> None:
    print("rl_mutate: " + message, file=sys.stderr)
    sys.exit(1)


def reject_constant(name: str):
    fail("invalid JSON constant " + name)


def to_int(value) -> int:
    """BigInt semantics: an int or an ASCII decimal string, nothing else."""
    if isinstance(value, bool) or not isinstance(value, (int, str)):
        fail(f"not an integer: {value!r}")
    if isinstance(value, str) and not re.fullmatch(r"-?[0-9]+", value, re.ASCII):
        fail(f"not an integer: {value!r}")
    return int(value)


def read(path: str) -> str:
    with open(path, "rb") as handle:
        return handle.read().decode("utf-8", errors="replace")


def write(path: str, text: str) -> None:
    with open(path, "wb") as handle:
        handle.write(text.encode("utf-8"))


def main(argv: list[str]) -> None:
    mode, a, b = (argv + [None, None, None])[:3]
    if mode in ("lean-full", "lean-semantics"):
        source = read("proofs/RateLimiter.lean")
        marker = "\n-- PROOFS\n"
        at = source.find(marker)
        if at < 0:
            fail("PROOFS marker missing")
        original = "if cost ≤ s.tokens then"
        mutated = "if cost < s.tokens then"
        head = source[:at]
        if len(head.split(original)) != 2:
            fail("expected exactly one occurrence of the mutated line")
        if mode == "lean-full":
            out = source.replace(original, mutated, 1)
        else:
            out = head.replace(original, mutated, 1) + "\ntheorem mutant_placeholder : True := trivial\n"
        if out == source:
            fail("mutation did not change the file")
        write(a, out)
    elif mode == "quint":
        trace = json.loads(read(a), parse_constant=reject_constant)
        k = next(
            (i for i, s in enumerate(trace["states"]) if i > 0 and s.get("last_kind") == "consume"),
            -1,
        )
        if k < 0:
            fail("trace has no Consume step to perturb")
        value = trace["states"][k]["consumed"]
        big = to_int(value["#bigint"]) if isinstance(value, dict) else to_int(value)
        nxt = big + 1
        trace["states"][k]["consumed"] = nxt if nxt <= MAX_SAFE_INTEGER else {"#bigint": str(nxt)}
        write(b, json.dumps(trace, separators=(",", ":"), ensure_ascii=False, allow_nan=False))
        print("perturbed state", k)
    else:
        fail("unknown mode " + str(mode))


if __name__ == "__main__":
    main(sys.argv[1:])
