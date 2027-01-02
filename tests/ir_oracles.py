"""Exercise advanced fmt and JSON contracts against Odin, the evaluator, Veil and Lean."""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import time

from _lean_path import pin_lean_path

ROOT = Path.cwd()
IR = ROOT / "bin/raven-ir"
RAVEN = ROOT / "bin/raven"
WORKER = ROOT / ".raven/raven-ir"
LEAN = ROOT / "bin/raven-lean"
ADV = "--fragment=advanced"
ATTR = "-custom-attribute:raven_checked,raven_wrap"
SEED = 17
TIMEOUT = 1800

FIXTURE = """package fixture
import "core:encoding/json"
import out "core:fmt"

State :: struct { saved: bool }

apply :: proc(s: ^State, data: []u8) -> bool {
    p := new(u32)
    defer free(p)
    tmp: bool
    err := json.unmarshal(data, &tmp)
    if err != nil {
        return false
    }
    s.saved = tmp
    return true
}

Projection :: struct { b, matched, failed: bool }

parse_status :: proc(data: []u8) -> Projection {
    v, err := json.parse(data)
    defer json.destroy_value(v)
    b, matched := v.(json.Boolean)
    return Projection{b, matched, err != nil}
}

Marshal_Status :: struct { size: u64, failed: bool }

marshal_status :: proc(b: bool) -> Marshal_Status {
    buf, err := json.marshal(b)
    defer delete(buf)
    n := u64(len(buf))
    return Marshal_Status{n, err != nil}
}

log_plain :: proc(s: ^State) {
    out.println(s.saved)
}

log_checked :: proc(s: ^State, divisor: u32, enabled: bool) {
    if enabled {
        s.saved = !s.saved
        out.printf("%v %v", s.saved, u32(12) / divisor)
    }
}
"""

EXTRA = """package extra
import codec "core:encoding/json"
import "core:fmt"

Tag :: enum u8 { Zero, One }
Pair :: struct { first: i16, last: [2]u8 }
Decode_Result :: struct { post: Pair, failed: bool }

decode :: proc(data: []u8) -> Decode_Result {
    tmp: Pair
    err := codec.unmarshal(data, &tmp)
    return Decode_Result{tmp, err != nil}
}

decode_enum :: proc() -> Tag {
    data := [1]u8{'0'}
    tmp: Tag
    err := codec.unmarshal(data[:], &tmp)
    if err == nil { return tmp }
    return .Zero
}

decode_int :: proc(data: []u8) -> u64 {
    tmp: u64
    err := codec.unmarshal(data, &tmp)
    if err == nil { return tmp }
    return 0
}

parse_literal :: proc() -> bool {
    v, err := codec.parse("true")
    defer codec.destroy_value(v)
    b, matched := v.(codec.Boolean)
    return err == nil && matched && b
}

State :: struct { saved: bool }

log_index :: proc(s: ^State, i: u32) {
    a := [1]u32{42}
    s.saved = !s.saved
    fmt.println("log", a[i])
}

short_log :: proc(divisor: u32) {
    fmt.println(false && u32(12) / divisor == 1)
}

all_prints :: proc(s: ^State) {
    fmt.print()
    fmt.println(s.saved)
    fmt.printf("%v", s.saved)
    fmt.printfln("%v", s.saved)
    fmt.eprint(s.saved)
    fmt.eprintln(s.saved)
    fmt.eprintf("%v", s.saved)
    fmt.eprintfln("%v", s.saved)
}

temp :: proc() -> bool {
    t := fmt.tprintf("12345678901234567890123456789012")
    fmt.println(t)
    return len(t) == 32 && t == "12345678901234567890123456789012"
}
"""

MUTANTS = {
    "wrong_state": ("if err != nil {\n        return false",
                    "if err != nil {\n        s.saved = !s.saved\n        return false"),
    "leak": ("    defer free(p)\n    tmp: bool\n    err := json.unmarshal(data, &tmp)\n"
             "    if err != nil {\n        return false\n    }",
             "    tmp: bool\n    err := json.unmarshal(data, &tmp)\n"
             "    if err != nil {\n        return false\n    }\n    defer free(p)"),
}


def require(condition, detail):
    if not condition:
        raise RuntimeError(detail)


def run(directory, label, argv, *, codes=(0,), cwd=ROOT, env=None):
    command = [str(arg) for arg in argv]
    metadata = directory / f"{label}.log"
    stdout = directory / f"{label}.stdout"
    stderr = directory / f"{label}.stderr"
    start = time.monotonic()
    with metadata.open("w", encoding="utf-8") as log, stdout.open("wb") as out, stderr.open("wb") as err:
        log.write(f"{shlex.join(command)}\nseed {SEED}\nstdout {stdout}\nstderr {stderr}\n")
        log.flush()
        try:
            result = subprocess.run(command, cwd=cwd, stdout=out, stderr=err,
                                    env=env, timeout=TIMEOUT, check=False)
        except (OSError, subprocess.TimeoutExpired) as failure:
            log.write(f"no exit status ({time.monotonic() - start:.2f}s): {failure}\n")
            raise
        log.write(f"exit {result.returncode} ({time.monotonic() - start:.2f}s)\n")
    output = stdout.read_text()
    errors = stderr.read_text()
    require(result.returncode in codes, f"{metadata}: exit {result.returncode}\n{output[-2000:]}\n{errors[-4000:]}")
    return output, errors


def write_package(directory, name, source):
    package = directory / name
    package.mkdir()
    (package / "source.odin").write_text(source)
    return package


def fixture_paths(directory):
    paths = {"fixture": write_package(directory, "fixture", FIXTURE),
             "extra": write_package(directory, "extra", EXTRA)}
    for name, (original, replacement) in MUTANTS.items():
        require(FIXTURE.count(original) == 1, f"{name}: ambiguous source mutation")
        text = FIXTURE.replace(original, replacement, 1).replace("package fixture", f"package {name}", 1)
        paths[name] = write_package(directory, name, text)
    return paths


def extract(directory, fixture, backend):
    model, filename = ("oracle_model", "oracle_model.qnt") if backend == "quint" else ("OracleModel", "OracleModel.lean")
    output = directory / filename
    args = [ADV, fixture, "--module", model]
    run(directory, f"extract-{backend}", [IR, f"extract-{backend}", *args, "-o", output])
    run(directory, f"fresh-{backend}", [IR, f"check-{backend}", *args, output])
    return output


QUINT = """module oracle_spec {
  import oracle_model.* from "./oracle_model"

  var current: State
  var previous: State
  var operation: str
  var failed: bool
  var decoded: bool
  var returned: bool
  var fault: str

  action init = all {
    current' = { saved: false },
    previous' = { saved: false },
    operation' = "init",
    failed' = false,
    decoded' = false,
    returned' = false,
    fault' = "",
  }

  action advance = {
    nondet old = oneOf(Set(false, true))
    nondet bad = oneOf(Set(false, true))
    nondet payload = oneOf(Set(false, true))
    nondet op = oneOf(Set("apply", "divide", "skip", "observe"))
    val before = { saved: old }
    val outcome =
      if (op == "apply") apply(before, [116, 114, 117, 101], bad, payload)
      else {
        val logged =
          if (op == "observe") log_plain(before)
          else log_checked(before, 0, op == "divide")
        { st: logged.st, ret: false, fault: logged.fault }
      }
    all {
      current' = outcome.st,
      previous' = before,
      operation' = op,
      failed' = bad,
      decoded' = payload,
      returned' = outcome.ret,
      fault' = outcome.fault,
    }
  }

  action step = if (operation == "init") advance else all {
    current' = current,
    previous' = previous,
    operation' = operation,
    failed' = failed,
    decoded' = decoded,
    returned' = returned,
    fault' = fault,
  }

  val safe = all {
    operation != "apply" or all {
      fault == "",
      returned == not(failed),
      current.saved == (if (failed) previous.saved else decoded),
    },
    operation != "divide" or (fault == "Div_By_Zero" and current == previous),
    (operation != "skip" and operation != "observe") or (fault == "" and current == previous),
  }

  val unreachableSuccess = operation != "apply" or failed or fault != "" or not(returned)
  val unreachableFailure = operation != "apply" or not(failed) or fault != "" or returned
}
"""

PROOFS = """import OracleModel

open OracleModel

theorem apply_contract (s : State) (data : Array UInt8) (failed decoded : Bool) :
    OracleModel.apply s data failed decoded =
      .ok (if failed then s else ⟨decoded⟩, !failed) := by
  cases failed <;> rfl

theorem parse_projection (data : Array UInt8) (failed isBool payload : Bool) :
    parse_status data failed isBool payload =
      .ok ⟨if failed || !isBool then false else payload, !failed && isBool, failed⟩ := by
  cases failed <;> cases isBool <;> rfl

theorem marshal_status (b failed : Bool) (n : UInt64) :
    OracleModel.marshal_status b failed n = .ok ⟨if failed then 0 else n, failed⟩ := by
  rfl

def committed (s : State) (result : Except RavenFault State) : State :=
  match result with
  | .error _ => s
  | .ok next => next

theorem log_preserves (s : State) :
    log_plain s = .ok s ∧ log_checked s 0 false = .ok s :=
  ⟨rfl, rfl⟩

theorem log_fault (s : State) :
    log_checked s 0 true = .error .Div_By_Zero ∧ committed s (log_checked s 0 true) = s :=
  ⟨rfl, rfl⟩
"""


def verify_veil(directory, spec, *, failed=False, fault=""):
    stdout, stderr = run(directory, "veil-safe", [RAVEN, "quint", "verify", spec, "--backend",
                         "veil", "--invariant", "safe", "--verbosity", "2"], codes=(1,) if failed else (0,))
    result = stdout + stderr
    if not failed:
        explored = re.search(r"Explored (\d+) states and (\d+) transitions, with a diameter of 1\.", result)
        require(explored and int(explored[1]) >= 33 and int(explored[2]) >= 32
                and "No violation found" in result, f"Veil did not exhaust the graph\n{result}")
        return explored[0]
    require("[violation] Found an issue" in result and "found a counterexample" in result,
            f"safe: missing counterexample\n{result}")
    states = re.findall(r"\[State \d+\]\s*\{(.*?)\n\}", result, re.DOTALL)
    require(len(states) == 2, f"expected initial and violating states\n{result}")
    event = states[-1]
    require('operation: "apply"' in event and f'failed: {str(failed).lower()}' in event
            and f'fault: "{fault}"' in event, f"unexpected counterexample\n{result}")
    current = re.search(r"current: \{ saved: (true|false) \}", event)
    previous = re.search(r"previous: \{ saved: (true|false) \}", event)
    require(current and previous and (current[1] == previous[1]) == bool(fault) and
            "returned: false" in event, f"wrong committed state in {directory.name}\n{result}")
    return ""


def check_quint(directory, fixture, mutant=None):
    extract(directory, fixture, "quint")
    spec = directory / "oracle_spec.qnt"
    spec.write_text(QUINT)
    if mutant is not None:
        verify_veil(directory, spec, failed=True, fault="Memory_Leak" if mutant == "leak" else "")
        return ""
    graph = verify_veil(directory, spec)
    vectors = directory / "oracle_vectors.qnt"
    run(directory, "model-vectors", [IR, "quint-vectors", ADV, fixture, "--module", "oracle_model",
                                    "--count", "2", "--seed", SEED, "-o", vectors])
    output, _ = run(directory, "quint-vector-tests", ["quint", "test", vectors, "--backend", "rust", "--match", "^vec_"])
    require("vec_apply_" in output and "vec_marshal_status_" in output, "Quint did not run the oracle vectors")
    for invariant, failed in (("unreachableSuccess", False), ("unreachableFailure", True)):
        witness = directory / f"{invariant}.itf.json"
        stdout, stderr = run(directory, f"witness-{invariant}", ["quint", "run", spec, "--backend", "rust",
                             "--invariant", invariant, "--seed", SEED, "--max-samples", "128", "--max-steps", "2",
                             "--out-itf", witness, "--verbosity", "2"], codes=(1,))
        require(invariant in stdout and "Invariant violated" in stderr, f"missing {invariant} violation")
        trace = json.loads(witness.read_text())
        states = trace["states"]
        require(trace["#meta"]["status"] == "violation" and len(states) == 2, f"invalid witness {witness}")
        last = states[-1]
        require(last["operation"] == "apply" and last["failed"] is failed and
                last["returned"] is not failed and last["fault"] == "", f"wrong witness {witness}")
    return graph


def check_lean(directory, fixture, mutant=None):
    model = extract(directory, fixture, "lean")
    proofs = directory / "OracleProofs.lean"
    proofs.write_text(PROOFS)
    env = {**os.environ, "LEAN_PATH": str(directory)}
    run(directory, "compile-lean", ["lean", "-DwarningAsError=true", "-o", "OracleModel.olean", model.name],
        env=env, cwd=directory)
    run(directory, "audit-defs", [LEAN, "audit-file", "defs", model.name], env=env, cwd=directory)
    output, errors = run(directory, "prove", [LEAN, "prove", proofs.name],
                         env=env, cwd=directory, codes=(1,) if mutant else (0,))
    if not mutant:
        vectors = directory / "OracleVectors.lean"
        run(directory, "model-vectors", [IR, "lean-vectors", ADV, fixture, "--module", "OracleModel",
                                        "--import", "OracleModel", "--count", "2", "--seed", SEED, "-o", vectors])
        require("OracleModel.apply" in vectors.read_text(), "Lean vectors omitted the oracle procedure")
        run(directory, "check-vectors", ["lean", "-DwarningAsError=true", vectors.name], env=env, cwd=directory)
    if mutant:
        start = next(i for i, line in enumerate(PROOFS.splitlines(), 1) if line.startswith("theorem apply_contract "))
        diagnostics = [line for line in (output + errors).splitlines() if "error:" in line]
        require(len(diagnostics) == 1 and
                (match := re.search(r"OracleProofs\.lean:(\d+):\d+: error: (.*)", diagnostics[0]))
                and start <= int(match[1]) <= start + 3
                and ("rfl" in match[2] or "not definitionally equal" in match[2]),
                f"{mutant}: expected a proof mismatch only at apply_contract\n{output}{errors}")


RUNNER = r"""package main

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import ir "repo:ir"
import clean "cases:fixture"
import extra "cases:extra"
import wrong "cases:wrong_state"
import leak "cases:leak"

Options :: ir.Options{fragment = .Advanced}

byte_values :: proc(data: []u8) -> ir.Value {
    // lifetime: the runner's temporary allocator owns the modeled byte input.
    values, err := make([]ir.Value, len(data), context.temp_allocator)
    assert(err == nil)
    for byte, i in data do values[i] = ir.value_int(i128(byte))
    return ir.value_slice(values)
}

evaluate :: proc(m: ^ir.Module, name: string, args: []ir.Value, state: ^ir.Value = nil,
                 expected_fault := ir.Fault_Kind.None) -> ir.Value {
    value, fault, ok := ir.call_proc(m, name, state, args, context.temp_allocator)
    assert(ok && fault.kind == expected_fault, fmt.tprintf("%s: %v %v", name, ok, fault))
    return value
}

same_bool :: proc(value: ir.Value, expected: bool) -> bool {
    return value.kind == .Bool && value.i == (1 if expected else 0)
}

call_apply :: proc(m: ^ir.Module, old, bad, decoded: bool, data: ir.Value,
                   saved, returned: bool, expected_fault := ir.Fault_Kind.None) {
    fields := [1]ir.Value{ir.value_bool(old)}
    state := ir.Value{kind = .Struct, fields = fields[:]} // lifetime: current call owns fields
    answer := evaluate(m, "apply", {data, ir.value_bool(bad), ir.value_bool(decoded)}, &state, expected_fault)
    assert(same_bool(state.fields[0], saved))
    if expected_fault == .None do assert(same_bool(answer, returned))
}

malformed_choices :: proc(m: ^ir.Module, data: ir.Value) {
    fields := [1]ir.Value{ir.value_bool(true)}
    state := ir.Value{kind = .Struct, fields = fields[:]} // lifetime: current call owns fields
    b := ir.value_bool(false)
    invalid := [?][4]ir.Value{
        {data, b, b, b},
        {data, b, {kind = .Bool, i = 2}, b},
        {data, ir.value_int(0), b, b},
    }
    for i in 0 ..< len(invalid) {
        args := invalid[i]
        _, fault, ok := ir.call_proc_with(m, "apply", &state, args[:4 if i == 0 else 3], {})
        assert(!ok && fault.kind == .None && state.fields[0].i == 1)
        _, _, fault, ok = ir.call_proc_borrows(m, "apply", &state, args[:4 if i == 0 else 3], {})
        assert(!ok && fault.kind == .None && state.fields[0].i == 1)
    }
    _, fault, ok := ir.call_proc(m, "apply", &state, {data, b})
    assert(!ok && fault.kind == .None && state.fields[0].i == 1)
}

request_allocator :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int,
                         old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
    // Free is a logical release. The request owner reclaims the actual bytes at arena destruction.
    if mode == .Free do return nil, nil
    return mem.dynamic_arena_allocator_proc(data, mode, size, alignment, old_memory, old_size, loc)
}

native_apply :: proc(variant: int, old: bool, data: []u8) -> (saved, returned: bool, live: int) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena, context.allocator, context.allocator)
    defer mem.dynamic_arena_destroy(&arena)
    tracker: mem.Tracking_Allocator
    mem.tracking_allocator_init(&tracker, {request_allocator, &arena}) // lifetime: this call owns the request arena
    defer mem.tracking_allocator_destroy(&tracker)
    context.allocator = mem.tracking_allocator(&tracker) // lifetime: this call owns tracker and arena
    switch variant {
    case 0:
        s := clean.State{old}
        returned = clean.apply(&s, data)
        saved = s.saved
    case 1:
        s := wrong.State{old}
        returned = wrong.apply(&s, data)
        saved = s.saved
    case 2:
        s := leak.State{old}
        returned = leak.apply(&s, data)
        saved = s.saved
    case:
        panic("invalid fixture")
    }
    for _, entry in tracker.allocation_map {
        if entry.size == size_of(u32) do live += 1
    }
    return
}

probe_bool :: proc(data: []u8) -> (payload, failed: bool) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena, context.allocator, context.allocator)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena) // lifetime: this call owns the request arena
    tmp: bool
    err := json.unmarshal(data, &tmp)
    return tmp, err != nil
}

observe_decode :: proc(m: ^ir.Module) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena, context.allocator, context.allocator)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena) // lifetime: this call owns the request arena
    text := "{\"first\":12,\"last\":[5,\"bad\"]}"
    data := transmute([]u8)text // lifetime: bytes borrow the immutable literal
    partial: extra.Pair
    err := json.unmarshal(data, &partial)
    assert(err != nil && partial.first == 12 && partial.last[0] == 5 && partial.last[1] == 0)
    actual := extra.decode(data)
    assert(actual.failed && actual.post == partial)
    elements := [2]ir.Value{ir.value_int(i128(partial.last[0])), ir.value_int(i128(partial.last[1]))}
    fields := [2]ir.Value{ir.value_int(i128(partial.first)), {kind = .Array, elems = elements[:]}}
    // lifetime: the current call owns the aggregate choice storage.
    choice := ir.Value{kind = .Struct, fields = fields[:]}
    args := [3]ir.Value{byte_values(data), ir.value_bool(err != nil), choice}
    result := evaluate(m, "decode", args[:])
    assert(result.fields[0].fields[0].i == i128(actual.post.first) && result.fields[1].i == 1)
    for i in 0 ..< 2 do assert(result.fields[0].fields[1].elems[i].i == i128(actual.post.last[i]))
    args[2].fields[1].elems = elements[:1]
    _, _, ok := ir.call_proc(m, "decode", nil, args[:])
    assert(!ok)
    args[2] = choice
    fields[0] = ir.value_int(i128(max(i16)) + 1)
    _, _, ok = ir.call_proc(m, "decode", nil, args[:])
    assert(!ok)
    tag := evaluate(m, "decode_enum", {ir.value_bool(false), ir.value_enum(1)})
    assert(tag.kind == .Enum && tag.i == 1)
    _, _, ok = ir.call_proc(m, "decode_enum", nil, {ir.value_bool(false), ir.value_enum(2)})
    assert(!ok)
    for n in ([2]i128{0, i128(max(u64))}) {
        assert(evaluate(m, "decode_int", {byte_values(data), ir.value_bool(false), ir.value_int(n)}).i == n)
    }
    assert(evaluate(m, "parse_literal", {ir.value_bool(false), ir.value_bool(true), ir.value_bool(true)}).i == 1)
}

observe_parse_marshal :: proc(m: ^ir.Module) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena, context.allocator, context.allocator)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena) // lifetime: this call owns the request arena
    for text in ([3]string{"true", "[false]", "{"}) {
        data := transmute([]u8)text // lifetime: bytes borrow the immutable literal
        tree, err := json.parse(data)
        defer json.destroy_value(tree)
        b, matched := tree.(json.Boolean)
        actual := clean.parse_status(data)
        assert(actual.b == b && actual.matched == matched && actual.failed == (err != nil))
        result := evaluate(m, "parse_status", {byte_values(data), ir.value_bool(err != nil),
                          ir.value_bool(matched), ir.value_bool(b)})
        assert(same_bool(result.fields[0], actual.b) &&
               same_bool(result.fields[1], actual.matched) &&
               same_bool(result.fields[2], actual.failed))
    }
    failed_parse := evaluate(m, "parse_status", {byte_values(nil), ir.value_bool(true),
                             ir.value_bool(true), ir.value_bool(true)})
    assert(failed_parse.fields[0].i == 0 && failed_parse.fields[1].i == 0 && failed_parse.fields[2].i == 1)
    for b in ([2]bool{false, true}) {
        native_bytes, err := json.marshal(b)
        defer delete(native_bytes)
        actual := clean.marshal_status(b)
        assert(err == nil && !actual.failed && actual.size == u64(len(native_bytes)))
        result := evaluate(m, "marshal_status", {ir.value_bool(b), ir.value_bool(false), ir.value_int(i128(len(native_bytes)))})
        assert(result.fields[0].i == i128(actual.size) && result.fields[1].i == 0)
    }
    for length in ([2]i128{0, i128(max(u64))}) {
        for failed in ([2]bool{false, true}) {
            result := evaluate(m, "marshal_status", {ir.value_bool(true), ir.value_bool(failed), ir.value_int(length)})
            assert(result.fields[0].i == (0 if failed else length) && same_bool(result.fields[1], failed))
        }
    }
}

observe_fmt :: proc(m, more: ^ir.Module) {
    fields := [1]ir.Value{ir.value_bool(true)}
    state := ir.Value{kind = .Struct, fields = fields[:]} // lifetime: the current call owns fields
    native := clean.State{true}
    native_extra := extra.State{true}
    clean.log_plain(&native)
    extra.all_prints(&native_extra)
    assert(native.saved && native_extra.saved && extra.temp())
    evaluate(m, "log_plain", nil, &state)
    evaluate(more, "all_prints", nil, &state)
    evaluate(more, "short_log", {ir.value_int(0)})
    assert(state.fields[0].i == 1)
    evaluate(m, "log_checked", {ir.value_int(0), ir.value_bool(false)}, &state)
    assert(state.fields[0].i == 1)
    evaluate(m, "log_checked", {ir.value_int(0), ir.value_bool(true)}, &state, .Div_By_Zero)
    assert(state.fields[0].i == 1)
    evaluate(more, "log_index", {ir.value_int(1)}, &state, .Index_OOB)
    assert(state.fields[0].i == 1)
    evaluate(m, "log_checked", {ir.value_int(3), ir.value_bool(true)}, &state)
    clean.log_checked(&native, 3, true)
    assert(same_bool(state.fields[0], native.saved))
    assert(evaluate(more, "temp", nil).i == 1)
}

Refusal :: struct { count, nth: int }

deny :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int,
             loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
    refusal := cast(^Refusal)data // lifetime: the caller owns this synchronous allocation counter
    #partial switch mode {
    case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
        refusal.count += 1
        if refusal.count == refusal.nth do return nil, .Out_Of_Memory
    }
    heap := runtime.heap_allocator()
    return heap.procedure(heap.data, mode, size, alignment, old_memory, old_size, loc)
}

refusals :: proc(path: string, baseline: ^ir.Module) {
    counter: Refusal
    allocator := runtime.Allocator{deny, &counter} // lifetime: this call owns counter
    module := ir.load_path(path, Options, allocator)
    assert(ir.module_ok(module))
    ir.destroy_module(module)
    requests := counter.count
    assert(requests > 0)
    reference := ir.module_to_json(baseline, context.temp_allocator)
    assert(len(reference) > 0)
    rejected := 0
    for nth in 1 ..= requests {
        counter = {nth = nth}
        candidate := ir.load_path(path, Options, allocator)
        if ir.module_ok(candidate) {
            // Some preparatory allocations can retry. No successful retry may lose a site or argument.
            assert(ir.module_to_json(candidate, context.temp_allocator) == reference)
        } else {
            rejected += 1
        }
        ir.destroy_module(candidate)
    }
    assert(rejected > 0)
    obligations, err := ir.collect_obligations(baseline, mem.nil_allocator())
    assert(err != nil && len(obligations) == 0)
    fmt.println("refused allocation requests:", rejected)
}

main :: proc() {
    assert(len(os.args) == 5)
    model := ir.load_path(os.args[1], Options)
    defer ir.destroy_module(model)
    more := ir.load_path(os.args[2], Options)
    defer ir.destroy_module(more)
    wrong_model := ir.load_path(os.args[3], Options)
    defer ir.destroy_module(wrong_model)
    leak_model := ir.load_path(os.args[4], Options)
    defer ir.destroy_module(leak_model)
    assert(ir.module_ok(model) && ir.module_ok(more) && ir.module_ok(wrong_model) && ir.module_ok(leak_model))
    for old in ([2]bool{false, true}) {
        for bad in ([2]bool{false, true}) {
            for decoded in ([2]bool{false, true}) {
                call_apply(model, old, bad, decoded, byte_values(nil), old if bad else decoded, !bad)
            }
        }
        for text in ([3]string{"true", "false", "{"}) {
            data := transmute([]u8)text // lifetime: bytes borrow the immutable literal
            decoded, bad := probe_bool(data)
            expected := old if bad else decoded
            saved, returned, live := native_apply(0, old, data)
            assert(saved == expected && returned == !bad)
            values := byte_values(data)
            call_apply(model, old, bad, decoded, values, saved, returned)
            if bad {
                wrong_saved, wrong_returned, wrong_live := native_apply(1, old, data)
                leak_saved, leak_returned, leak_live := native_apply(2, old, data)
                assert(wrong_saved != saved && !wrong_returned && wrong_live == live)
                assert(leak_saved == saved && !leak_returned && leak_live == live + 1)
                call_apply(wrong_model, old, bad, decoded, values, wrong_saved, wrong_returned)
                call_apply(leak_model, old, bad, decoded, values, saved, returned, .Memory_Leak)
            }
        }
    }
    malformed_choices(model, byte_values(nil))
    observe_decode(more)
    observe_parse_marshal(model)
    observe_fmt(model, more)
    refusals(os.args[1], model)
    fmt.println("oracle replay passed")
}
"""


def native_check(directory, paths):
    runner = write_package(directory, "runner", RUNNER)
    args = [ATTR, f"-collection:repo={ROOT}", f"-collection:cases={directory}"]
    run(directory, "native-check", ["odin", "check", runner, "-vet", *args])
    binary = directory / "native"
    run(directory, "native-build", ["odin", "build", runner, "-o:none", f"-out:{binary}", *args])
    stdout, stderr = run(directory, "native-replay", [binary, *paths.values()])
    require("oracle replay passed" in stdout and stderr, "missing native result or stderr observations")
    allocation_count = re.search(r"refused allocation requests: (\d+)", stdout)
    require(allocation_count, "missing native allocation refusal count")
    return allocation_count[1]


REFUSALS = {
    "fmt_buffer": ("E_UNSUPPORTED_SYNTAX", 'b: [4]u8; s := fmt.bprintf(b[:], "x"); _ = s'),
    "fmt_alloc": ("E_UNSUPPORTED_SYNTAX", 's := fmt.aprintf("x"); delete(s)'),
    "fmt_count": ("E_UNSUPPORTED_SYNTAX", 'n := fmt.println("x"); _ = n'),
    "fmt_dynamic": ("E_UNSUPPORTED_SYNTAX", 's := "%v"; fmt.printf(s, true)'),
    "fmt_options": ("E_UNSUPPORTED_SYNTAX", 'fmt.println(true, sep = ",")'),
    "fmt_pointer": ("E_BORROW_ESCAPE", 'v: u32; fmt.println(&v)'),
    "fmt_any": ("E_ANY", 'v: any = true; fmt.println(v)'),
    "fmt_defer": ("E_DEFER", 'defer fmt.println("later")'),
    "fmt_temp_percent": ("E_UNSUPPORTED_SYNTAX", 's := fmt.tprintf("%%"); fmt.println(s)'),
    "fmt_temp_long": ("E_STRING", 's := fmt.tprintf("123456789012345678901234567890123"); fmt.println(s)'),
    "fmt_temp_escape": ("E_BORROW_ESCAPE", 's := fmt.tprintf("x"); t := s; fmt.println(t)'),
    "json_options": ("E_UNSUPPORTED_SYNTAX", 'tmp: bool; err := json.unmarshal(data, &tmp, allocator = context.allocator); _ = err'),
    "json_callback": ("E_UNSUPPORTED_SYNTAX", 'buf, err := json.marshal(true, {}); delete(buf); _ = err'),
    "json_foreign_target": ("E_BORROW_ESCAPE", 'err := json.unmarshal(data, &s.saved); _ = err'),
    "json_inferred_target": ("E_BORROW_ESCAPE", 'tmp := false; err := json.unmarshal(data, &tmp); _ = err'),
    "json_tree": ("E_BORROW_ESCAPE", 'v, err := json.parse(data); defer json.destroy_value(v); _ = v; _ = err'),
    "json_bytes": ("E_BORROW_ESCAPE", 'buf, err := json.marshal(true); defer delete(buf); _ = buf[0]; _ = err'),
    "json_missing_defer": ("E_DEFER", 'v, err := json.parse(data); _ = err; json.destroy_value(v)'),
    "json_twice_defer": ("E_DEFER", 'buf, err := json.marshal(true); defer delete(buf); defer delete(buf); _ = err'),
    "json_nested": ("E_UNSUPPORTED_SYNTAX", 'if s.saved { tmp: bool; err := json.unmarshal(data, &tmp); _ = err }'),
    "json_twice": ("E_UNSUPPORTED_SYNTAX", 'a: bool; b: bool; e := json.unmarshal(data, &a); if e != nil { return };'
                   ' f := json.unmarshal(data, &b); if f != nil { return }'),
    "json_other": ("E_UNSUPPORTED_SYNTAX", 'v, err := json.parse_string("true"); defer json.destroy_value(v); _ = err'),
    "json_address_twice": ("E_BORROW_ESCAPE", 'tmp: bool; p := &tmp; _ = p; err := json.unmarshal(data, &tmp); _ = err'),
    "json_owning_target": ("E_STRING", 'tmp: string; err := json.unmarshal(data, &tmp); _ = err'),
    "json_shadow_status": ("E_BORROW_ESCAPE", 'tmp: bool; err := json.unmarshal(data, &tmp);'
                           ' if s.saved { err := true; _ = err }; if err != nil { return }'),
    "json_mutable_input": ("E_BORROW_ESCAPE", 'tmp: bool; err := json.unmarshal(data, &tmp);'
                           ' if err != nil { return }; data[0] = 42'),
    "json_capture_choice": ("E_DUPLICATE_DECL", 'rvnFailed := true; s.saved = rvnFailed'),
    "fmt_spread": ("E_UNSUPPORTED_SYNTAX", 'fmt.println(..items)'),
}


def check_cli(directory, paths):
    for name in ("fixture", "extra"):
        run(directory, f"ir-check-{name}", [RAVEN, "ir", "check", ADV, paths[name]])
    run(directory, "ir-check-single-file", [RAVEN, "ir", "check", ADV, paths["fixture"] / "source.odin"])
    obligations, _ = run(directory, "ir-obligations", [RAVEN, "ir", "obligations", ADV, paths["fixture"]])
    for kind, procedure, count in (
        ("Json_Unmarshal_Arbitrary_Post", "apply", 1), ("Json_Arena_Reclaimed", "apply", 1),
        ("Json_Parse_Arbitrary_Value", "parse_status", 1), ("Json_Opaque_Released", "parse_status", 1),
        ("Json_Marshal_Arbitrary_Bytes", "marshal_status", 1), ("Json_Opaque_Released", "marshal_status", 1),
        ("Fmt_No_State_Write", "log_checked", 1), ("Div_Nonzero", "log_checked", 1),
    ):
        require(obligations.count(f"{kind} {procedure} (") == count, f"wrong {procedure} {kind} count")
    fmt, _ = run(directory, "fmt-obligations", [IR, "obligations", ADV, paths["extra"]])
    require(fmt.count("Fmt_No_State_Write all_prints (") == 8 and
            fmt.count("Fmt_Temp_Valid temp (") == 1 and "Index_In_Bounds log_index (" in fmt,
            "wrong print, temporary or index obligations")
    raw, _ = run(directory, "ir-dump", [IR, "dump", ADV, paths["fixture"]])
    model = json.loads(raw)
    apply = next(proc for proc in model["procs"] if proc["name"] == "apply")
    require([par["name"] for par in apply["params"]] == ["data", "rvnFailed", "rvnDecoded"]
            and "Json_Unmarshal_Arbitrary_Post" in {ob["kind"] for ob in apply["obligations"]},
            "dump lost choices or assumption")
    for backend in ("quint", "lean"):
        artifacts = [directory / f"{backend}-refused{suffix}" for suffix in (".odin", ".expected", "")]
        _, errors = run(directory, f"native-refusal-{backend}",
                        [IR, f"{backend}-vectors", ADV, paths["fixture"], "--count", "2", "--seed", SEED,
                         "-o", artifacts[2], "--native", directory / f"{backend}-refused",
                         "--native-import", "cases:fixture"], codes=(1,))
        require("cannot generate" in errors and not any(path.exists() for path in artifacts),
                f"{backend}: native oracle vectors escaped refusal")
    for name, (code, body) in REFUSALS.items():
        source = directory / f"{name}.odin"
        parameters = "s: ^State, data: []u8" if name != "fmt_spread" else "items: []u8"
        source.write_text('package refusal\nimport "core:fmt"\nimport "core:encoding/json"\n'
                          "State :: struct { saved: bool }\n"
                          f"f :: proc({parameters}) {{ {body} }}\n")
        out, err = run(directory, name, [WORKER, "check", ADV, source], codes=(1,))
        require(f"[{code}]" in out + err, f"{name}: expected {code}\n{out}{err}")
    return len(REFUSALS)


def check_binding(directory):
    cases = {
        "fmt_core": (None, "E_IMPORT", 'import "core:fmt"\nf :: proc() { fmt.println() }'),
        "json_core": (None, "E_IMPORT", 'import "core:encoding/json"\nf :: proc() {}'),
        "aliases": (ADV, "E_IMPORT", 'import x "core:fmt"\nimport x "core:encoding/json"\nf :: proc() {}'),
        "spec_first": (ADV, "E_IMPORT", 'import "raven:spec"\nimport spec "core:fmt"\nf :: proc() {}'),
        "spec_last": (ADV, "E_IMPORT", 'import spec "core:fmt"\nimport "raven:spec"\nf :: proc() {}'),
        "blank": (ADV, "E_IMPORT", 'import _ "core:fmt"\nf :: proc() {}'),
        "duplicate": (ADV, "E_IMPORT", 'import "core:fmt"\nimport other "core:fmt"\nf :: proc() {}'),
        "using": (ADV, "E_IMPORT", 'using import "core:fmt"\nf :: proc() {}'),
        "shadow": (ADV, None, 'import "core:fmt"\nBox :: struct { value: bool }\nf :: proc(fmt: Box) -> bool { return fmt.value }'),
        "incoming": (ADV, "E_UNSUPPORTED_SYNTAX", 'import "core:encoding/json"\n'
                     'f :: proc(a: []u8) -> bool { tmp: bool; err := json.unmarshal(a, &tmp); return err == nil }\n'
                     'g :: proc(a: []u8) -> bool { return f(a) }'),
    }
    for name, (fragment, code, body) in cases.items():
        source = directory / f"binding_{name}.odin"
        source.write_text(f"package binding\n{body}\n")
        args = [ADV] if fragment else []
        out, err = run(directory, f"binding-{name}", [WORKER, "check", *args, source],
                       codes=(1,) if code else (0,))
        if code:
            require(f"[{code}]" in out + err, f"{name}: expected {code}\n{out}{err}")
    package = write_package(directory, "isolation", 'package isolation\nimport log "core:fmt"\nf :: proc() { log.println() }\n')
    other = package / "other.odin"
    other.write_text("package isolation\ng :: proc() { log.println() }\n")
    out, err = run(directory, "binding-isolation", [WORKER, "check", ADV, package], codes=(1,))
    require("E_UNKNOWN_CALL" in out + err and "other.odin" in out + err, "oracle alias crossed file boundary")
    write_package(directory, "sibling", "package sibling\nconstant :: true\n")
    for first in (True, False):
        fmt_import = 'import x "core:fmt"'
        local_import = 'import x "../sibling"'
        order = (fmt_import, local_import) if first else (local_import, fmt_import)
        case = write_package(directory, f"order_{str(first).lower()}",
                             "package binding\n" + "\n".join(order) + "\nf :: proc() {}\n")
        out, err = run(directory, f"binding-order-{first}",
                       [WORKER, "check", ADV, "--workspace-root", directory, case], codes=(1,))
        require("[E_IMPORT]" in out + err and "duplicate or invalid binding 'x'" in out + err,
                f"did not catch stdlib/local import collision\n{out}{err}")
    return len(cases) + 3


def main():
    if sys.version_info[:2] != (3, 13):
        require("--pinned-python" not in sys.argv, "mise did not select Python 3.13")
        argv = ["mise", "exec", "--", "python3", "-B", __file__, "--pinned-python"]
        os.execvp(argv[0], argv)
    start = time.monotonic()
    directory = Path(tempfile.mkdtemp(prefix="ir-oracles-", dir=ROOT / ".raven")).resolve(strict=True)
    print(f"oracle verification logs: {directory}", flush=True)
    distribution, _ = run(directory, "lean-toolchain", ["mise", "where", "github:leanprover/lean4"])
    pin_lean_path(os.environ, distribution.strip(), ROOT)
    run(directory, "existing-quint", [IR, "check-quint", "examples/bounded_layout", "specs/extracted/bounded_layout.qnt"])
    run(directory, "existing-lean", [IR, "check-lean", "ir/kernel", "--module", "IrKernel", "proofs/self/IrKernelExtracted.lean"])
    paths = fixture_paths(directory)
    model_dirs = {name: directory / f"formal-{name}" for name in ("fixture", *MUTANTS)}
    for model_dir in model_dirs.values():
        model_dir.mkdir()

    with ThreadPoolExecutor(max_workers=3) as pool:
        native = pool.submit(native_check, directory, paths)
        lean_baseline = pool.submit(check_lean, model_dirs["fixture"], paths["fixture"])
        quint_baseline = pool.submit(check_quint, model_dirs["fixture"], paths["fixture"])
        lean_baseline.result()
        quint_controls = [pool.submit(check_quint, model_dirs[name], paths[name], name) for name in MUTANTS]
        lean_controls = [pool.submit(check_lean, model_dirs[name], paths[name], name) for name in MUTANTS]
        cli = pool.submit(check_cli, directory, paths)
        bindings = pool.submit(check_binding, directory)
        allocations = native.result()
        graph = quint_baseline.result()
        for result in (*quint_controls, *lean_controls):
            result.result()
        count = cli.result() + bindings.result()

    elapsed = time.monotonic() - start
    require(elapsed < 120, f"oracle verification took {elapsed:.2f}s (budget 120s)")
    print(f"oracle verification passed in {elapsed:.2f}s. {graph} "
          f"Five audited theorems, two source mutants, {count} CLI cases, "
          f"and {allocations} refused loader allocation requests.")


if __name__ == "__main__":
    main()
