"""Quint x Lean x Odin transition contract (token-bucket rate limiter)."""

from __future__ import annotations

import json
import os
import shutil
from pathlib import Path

from _port_base_common import (
    ROOT,
    SKIP_MODEL_CHECK,
    Harness,
    TestFailure,
    checker_endpoint,
    eprint,
    load_states,
    main,
    raven,
    read_text,
)

QUINT = raven("raven-quint")
LEAN = raven("raven-lean")
U32_MAX = 4294967295
BINDINGS = "examples/rate_limiter/lean_bindings.gen.odin"
UPDATE_REGRESSION = os.environ.get("RAVEN_UPDATE_REGRESSION") == "1"

REFUTE = """module refute {
  import rate_limiter.* from "../../specs/rate_limiter"
  val never_rejects = rejected == 0
}
"""


def big(value) -> int:
    return int(value["#bigint"] if isinstance(value, dict) else value)


def run() -> None:
    # `rl` mirrors .raven/rl: a dot-free directory, because the CLI derives module paths from it.
    with Harness("stage5") as h, Harness("rlpy", dotless=True) as rl:
        d = h.dir
        rld = rl.dir

        def lean_env(out: str) -> dict[str, str]:
            return {
                "RAVEN_LEAN_OUT": out,
                "RAVEN_LEAN_LIB": "raven_rl",
                "RAVEN_LEAN_PACKAGE": "main",
                "RAVEN_LEAN_BINDINGS": BINDINGS,
                "RAVEN_LEAN_BIN": f"{out}/verify",
            }

        print("== Quint model: TLC (exhaustive, MAX=15 instance) and Apalache (bounded, real u32 width) ==", flush=True)
        h.run([QUINT, "check", "specs/rate_limiter.qnt"])
        original = read_text("specs/rate_limiter.qnt")
        # sed anchors the whole line (^...$)
        small = "".join(
            ("  val MAX = 15\n" if line.rstrip("\n") == "  val MAX = 4294967295" else line)
            for line in original.splitlines(keepends=True)
        )
        if small == original:
            raise TestFailure("scaling the model did not change it")
        Path(h.path("rate_limiter_small.qnt")).write_text(small, encoding="utf-8")
        Path(h.path("refute.qnt")).write_text(REFUTE, encoding="utf-8")
        if SKIP_MODEL_CHECK:
            print("SKIPPED TLC/Apalache/refute (RAVEN_PY_SKIP_MODEL_CHECK=1)", flush=True)
        else:
            tlc_log = h.path("tlc.log")
            if h.run_to_log(
                [QUINT, "verify", *checker_endpoint(), h.path("rate_limiter_small.qnt"), "--backend", "tlc", "--invariant", "safe"],
                log=tlc_log,
            ):
                eprint(read_text(tlc_log))
                raise TestFailure("TLC failed")
            print(read_text(tlc_log), end="")
            if "states generated" not in read_text(tlc_log) and "No violation found" not in read_text(tlc_log):
                raise TestFailure("TLC log lacks 'states generated|No violation found'")
            apalache_log = h.path("apalache.log")
            if h.run_to_log(
                [QUINT, "verify", *checker_endpoint(), "specs/rate_limiter.qnt", "--invariant", "safe", "--max-steps", "6"],
                log=apalache_log,
            ):
                eprint("\n".join(read_text(apalache_log).splitlines()[-30:]))
                raise TestFailure("Apalache failed")
            if "outcome" not in read_text(apalache_log) and "No violation found" not in read_text(apalache_log):
                raise TestFailure("Apalache log lacks 'outcome|No violation found'")
            # the invariant is not vacuous: a false claim about the same model is refuted
            h.expect_failure(
                "Invariant violated|violated|Found an issue",
                [QUINT, "verify", *checker_endpoint(), h.path("refute.qnt"), "--main", "refute", "--invariant", "never_rejects", "--max-steps", "6"],
            )  # fmt: skip

        print("== Lean semantics: universal proofs, zero sorry/custom axioms ==", flush=True)
        h.run([LEAN, "prove", "proofs/RateLimiter.lean"])
        proofs = read_text("proofs/RateLimiter.lean")
        for theorem in [
            "init_inv", "refill_inv", "consume_inv", "reset_inv", "step_inv", "consume_accepts",
            "consume_rejects", "consumed_increases_only_when_fits", "rejected_increases_only_when_not_fits",
            "satAdd_toNat",
        ]:  # fmt: skip
            if f"theorem {theorem}" not in proofs:
                raise TestFailure(f"missing theorem {theorem}")
        mutant_full = f"{rld}/MutantFull.lean"
        h.run(["python", "tests/rl_mutate.py", "lean-full", mutant_full])
        h.expect_failure("error", [LEAN, "prove", mutant_full])

        print("== codegen is current ==", flush=True)
        h.run([QUINT, "check-codegen", "examples/rate_limiter/raven.model.json"])

        print("== build the clean triple-oracle runner ==", flush=True)
        h.run([LEAN, "build", "proofs/RateLimiter.lean", "examples/rate_limiter"], env=lean_env(rld))
        verify = f"{rld}/verify"
        odin_mutant = f"{rld}/verify_odin_mutant"
        abs_rl = str((ROOT / rld).resolve())
        h.run(
            [
                "odin", "build", "examples/rate_limiter", f"-out:{odin_mutant}", "-define:RAVEN_RL_MUTANT=true",
                f'-extra-linker-flags:-L"{abs_rl}" -Wl,-rpath,"{abs_rl}"',
            ]
        )  # fmt: skip

        print("== real Quint traces: QUINT == LEAN == ODIN on every step ==", flush=True)
        h.run(
            [
                "quint", "run", "specs/rate_limiter.qnt", "--backend", "rust", "--invariant", "safe",
                "--max-samples", "40", "--n-traces", "40", "--max-steps", "25", "--seed", "7",
                "--out-itf", f"{d}/t_{{seq}}.itf.json", "--verbosity", "1",
            ]
        )  # fmt: skip
        traces = sorted(str(p) for p in Path(d).glob("t_*.itf.json"))
        if len(traces) != 40:
            raise TestFailure("Incomplete trace set")
        # Cover the u32 boundary independently of random sampling and simulator version.
        edge = h.path("boundary.itf.json")
        h.run([
            "quint", "run", "tests/rate_limit_boundary.qnt", "--backend", "rust",
            "--init", "start", "--step", "advance", "--invariant", "safe",
            "--max-samples", "1", "--n-traces", "1", "--max-steps", "4",
            "--out-itf", edge, "--verbosity", "1",
        ])
        observed = [(s["last_kind"], big(s["last_arg"]), big(s["consumed"]), big(s["rejected"]))
                    for s in load_states(edge)]
        if observed != [
            ("init", U32_MAX, 0, 0),
            ("consume", 1, 1, 0),
            ("refill", 1, 1, 0),
            ("consume", U32_MAX, U32_MAX, 0),
            ("consume", 1, U32_MAX, 1),
        ]:
            raise TestFailure(f"unexpected saturation trace: {observed}")
        traces.append(edge)
        h.run([verify, *traces])

        # the traces reach counter saturation at the u32 maximum, not just small values
        saturated = rejects = fits = 0
        for f in traces:
            for s in load_states(f):
                if s.get("last_kind") != "consume":
                    continue
                if big(s["last_arg"]) <= big(s["prev_tokens"]):
                    fits += 1
                    if big(s["prev_consumed"]) + big(s["last_arg"]) > U32_MAX and big(s["consumed"]) == U32_MAX:
                        saturated += 1
                else:
                    rejects += 1
        print(f"consume steps: fits={fits} rejected={rejects} saturating={saturated}", flush=True)
        if not (saturated and rejects and fits):
            raise TestFailure("traces do not cover saturation, rejection and fitting consumes")

        def shrink_and_check(name: str, bad: str, failing: str, regression: str, present: str, absent: str) -> None:
            short = h.path(f"{name}.short.json")
            h.run(["python", "quint-odin/shrink.py", failing, short, "--runner", bad])
            h.expect_failure(present, [bad, short])
            if absent:
                h.log_lacks(absent)
            h.run([verify, short])
            if UPDATE_REGRESSION:
                shutil.copyfile(short, regression)
            h.expect_failure(present, [bad, regression])
            if absent:
                h.log_lacks(absent)
            h.run([verify, regression])
            orig = len(load_states(failing))
            shrunk = len(load_states(short))
            print(f"{name}: shrunk {orig} -> {shrunk} states", flush=True)
            if not shrunk <= orig:
                raise TestFailure(f"{name}: shrinking grew the trace")

        print("== mutant: Odin-only (cost < tokens) ==", flush=True)
        failing = h.first_failing(odin_mutant, traces)
        if failing is None:
            raise TestFailure("no trace killed the Odin mutant")
        h.expect_failure("kind CONTRACT_DIVERGENCE", [odin_mutant, failing])
        h.require_log("oracles diverged: ODIN != QUINT, ODIN != LEAN$")
        h.log_lacks("LEAN != QUINT")
        print(h.log_text(), end="", flush=True)
        shrink_and_check(
            "odin", odin_mutant, failing, "tests/regression/rate_limiter_odin_mutant.itf.json",
            "oracles diverged: ODIN != QUINT, ODIN != LEAN$", "LEAN != QUINT",
        )  # fmt: skip

        print("== mutant: Lean-only (compiled separately, same proofs-free semantics) ==", flush=True)
        mutant_sem = f"{rld}/MutantSemantics.lean"
        h.run(["python", "tests/rl_mutate.py", "lean-semantics", mutant_sem])
        lean_mut_dir = f"{rld}/lean_mutant"
        Path(lean_mut_dir).mkdir(parents=True, exist_ok=True)
        h.run([LEAN, "build", mutant_sem, "examples/rate_limiter"], env=lean_env(lean_mut_dir))
        lean_mutant = f"{lean_mut_dir}/verify"
        failing = h.first_failing(lean_mutant, traces)
        if failing is None:
            raise TestFailure("no trace killed the Lean mutant")
        h.expect_failure("kind CONTRACT_DIVERGENCE", [lean_mutant, failing])
        h.require_log("oracles diverged: LEAN != QUINT, ODIN != LEAN$")
        h.log_lacks("ODIN != QUINT")
        print(h.log_text(), end="", flush=True)
        shrink_and_check(
            "lean", lean_mutant, failing, "tests/regression/rate_limiter_lean_mutant.itf.json",
            "oracles diverged: LEAN != QUINT, ODIN != LEAN$", "ODIN != QUINT",
        )  # fmt: skip

        print("== mutant: Quint-only (perturbed recorded trace) ==", flush=True)
        source_trace = edge
        quint_mutant = h.path("quint_mutant.json")
        h.run(["python", "tests/rl_mutate.py", "quint", source_trace, quint_mutant])
        h.run([verify, source_trace])
        quint_pat = "oracles diverged: ODIN != QUINT, LEAN != QUINT$"
        h.expect_failure("kind CONTRACT_DIVERGENCE", [verify, quint_mutant])
        h.require_log(quint_pat)
        h.log_lacks("ODIN != LEAN")
        print(h.log_text(), end="", flush=True)
        quint_short = h.path("quint.short.json")
        h.run(["python", "quint-odin/shrink.py", quint_mutant, quint_short, "--runner", verify])
        h.expect_failure(quint_pat, [verify, quint_short])
        quint_regression = "tests/regression/rate_limiter_quint_mutant.itf.json"
        if UPDATE_REGRESSION:
            shutil.copyfile(quint_short, quint_regression)
        h.expect_failure(quint_pat, [verify, quint_regression])

        print("== malformed traces still fail closed ==", flush=True)
        Path(h.path("empty.json")).write_text('{"states":[]}\n', encoding="utf-8")
        h.expect_failure("missing states", [verify, h.path("empty.json")])
        Path(h.path("dup.json")).write_text('{"states":[{"a":1,"a":2}]}\n', encoding="utf-8")
        h.expect_failure("kind PARSE", [verify, h.path("dup.json")])


if __name__ == "__main__":
    main(run, "stage5_contract")
