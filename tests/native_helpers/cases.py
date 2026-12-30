"""Case table and seeded generators of the differential test.

A case gives the former Python argument list and the `raven` argument list for the
same work, the tree it starts from and the behaviour of the fake tools. Paths in a
setup entry are relative to the scratch directory W; commands run in W/p.
"""
import json
from pathlib import Path
import random
import re
import struct

ROOT = Path(__file__).resolve().parents[2]

CODEGEN = "quint-odin/codegen.py"
SHRINK = "quint-odin/shrink.py"
BINDINGS = "lean-odin/bindings.py"
AUDIT = "lean-odin/audit_axioms.py"
PATHS = "cli/build_paths.py"


def case(name, script, py, raven, setup=(), env=None, fake=None, rules=(), expect=None, tools="fake", projects=("p",), cwd="p"):
    return {"id": name, "script": script, "py": [str(a) for a in py], "raven": [str(a) for a in raven],
            "setup": list(setup), "env": env or {}, "fake": fake, "rules": list(rules), "expect": expect,
            "tools": tools, "projects": list(projects), "cwd": cwd}


def file(path, data, mode=0o644):
    return ("file", path, data.encode("utf-8") if isinstance(data, str) else data, mode)


def folder(path):
    return ("dir", path)


def link(path, target):
    return ("link", path, target)


def fifo(path):
    return ("fifo", path)


def refused(prefix_message):
    return {"exit": 1, "stdout": "", "stderr": prefix_message, "files": {}}


# ------------------------------------------------------------------- codegen
STR, INT, BOOL = {"kind": "str"}, {"kind": "int"}, {"kind": "bool"}


def q_row(fields, other=None):
    return {"kind": "row", "fields": [{"fieldName": n, "fieldType": t} for n, t in fields], "other": other or {"kind": "empty"}}


def q_rec(*fields, other=None):
    return {"kind": "rec", "fields": q_row(fields, other)}


def q_tup(*types_):
    return {"kind": "tup", "fields": q_row([(str(i), t) for i, t in enumerate(types_)])}


def q_sum(*variants):
    return {"kind": "sum", "fields": q_row(variants)}


def q_const(name):
    return {"kind": "const", "name": name}


def q_var(name, type_):
    return {"kind": "var", "name": name, "typeAnnotation": type_}


def q_typedef(name, type_):
    return {"kind": "typedef", "name": name, "type": type_}


def q_set(elem):
    return {"kind": "set", "elem": elem}


ACT = q_typedef("Act", q_sum(("Inc", q_tup()), ("Put", q_rec(("k", STR), ("v", INT))), ("Set", INT)))
BASE_DECLS = [ACT, q_var("last", q_const("Act")), q_var("count", INT), q_var("items", q_set(INT)),
              q_var("pairs", {"kind": "fun", "arg": STR, "res": q_tup(INT, BOOL)})]
BASE_MANIFEST = {"spec": "model/spec.qnt", "package": "main", "prefix": "m", "action": {"var": "last"}}
SPEC = "module m { var count: int }\n"
FILES = ["codegen.py"]


def codegen_case(name, decls=None, manifest=None, modules=None, manifest_text=None, ir_text=None,
                 mode="generate", quint=None, extra=(), rules=(), expect=None, manifest_path="model/raven.model.json", spec=SPEC):
    if manifest_text is None:
        manifest_text = json.dumps(BASE_MANIFEST if manifest is None else manifest)
    if ir_text is None:
        ir_text = json.dumps({"modules": modules if modules is not None else [{"name": "m", "declarations": BASE_DECLS if decls is None else decls}]})
    setup = [folder("p/.raven"), folder("p/model"), file("p/model/raven.model.json", manifest_text),
             file("p/ir.json", ir_text), *extra]
    if spec is not None:
        setup.append(file("p/model/spec.qnt", spec))
    argument = manifest_path
    verb = "codegen" if mode == "generate" else "check-codegen"
    return case("codegen/" + name, CODEGEN, [mode, argument], ["quint", verb, argument], setup,
                fake={"quint": quint or {}}, rules=rules, expect=expect)


def codegen_cases():
    def with_var(type_, *typedefs):
        return [ACT, *typedefs, q_var("last", q_const("Act")), q_var("x", type_)]

    def dropped(key):
        return {k: v for k, v in BASE_MANIFEST.items() if k != key}

    out = [codegen_case("base"), codegen_case("check-missing", mode="check")]
    out.append(codegen_case("check-stale", mode="check", extra=[file("p/model/m_types.gen.odin", "old\n"), file("p/model/m_adapter.gen.odin", b"\xff\xfe bad")]))
    out.append(codegen_case("overwrite-mode", extra=[file("p/model/m_types.gen.odin", "old\n", 0o600)]))
    out.append(codegen_case("overwrite-link", extra=[file("p/target.odin", "old\n"), link("p/model/m_types.gen.odin", "../target.odin")]))
    out.append(codegen_case("readonly-output", extra=[file("p/model/m_types.gen.odin", "old\n", 0o400)]))
    out.append(codegen_case("int-types", manifest=dict(BASE_MANIFEST, int_types={"Expected.count": "u8", "Act_Put.v": "i32", "default": "i16"})))
    out.append(codegen_case("flat-action", [q_var("op", STR), q_var("amount", INT), q_var("total", INT)], dict(BASE_MANIFEST, action={"vars": ["op", "amount"]})))
    out.append(codegen_case("flat-empty-action", [q_var("total", INT)], dict(BASE_MANIFEST, action={"vars": []})))
    refusals = [
        ("keyword-var", [ACT, q_var("last", q_const("Act")), q_var("proc", INT)], None),
        ("bad-ident", [ACT, q_var("last", q_const("Act")), q_var("a-b", INT)], None),
        ("newline-ident", [ACT, q_var("last", q_const("Act")), q_var("ab\n", INT)], None),
        ("unicode-ident", [ACT, q_var("last", q_const("Act")), q_var("é", INT)], None),
        ("number-ident", [ACT, q_var("last", q_const("Act")), q_var(7, INT)], None),
        ("keyword-field", with_var(q_const("R"), q_typedef("R", q_rec(("defer", INT)))), None),
        ("keyword-variant", [q_typedef("Act", q_sum(("nil", q_tup()))), q_var("last", q_const("Act")), q_var("x", INT)], None),
        ("reserved-rec", with_var(q_const("Rec_0"), q_typedef("Rec_0", q_rec(("a", INT)))), None),
        ("reserved-tuple", with_var(q_const("Tuple_12"), q_typedef("Tuple_12", INT)), None),
        ("action-collision", with_var(q_const("Action"), q_typedef("Action", q_rec(("a", INT)))), dict(BASE_MANIFEST, action={"vars": ["last"]})),
        ("reserved-expected", with_var(q_const("Expected"), q_typedef("Expected", q_rec(("a", INT)))), None),
        ("recursive", with_var(q_const("L"), q_typedef("L", q_rec(("next", q_const("L"))))), None),
        ("type-variable", with_var({"kind": "var", "name": "a"}), None),
        ("open-row", with_var(q_rec(("a", INT), other={"kind": "var", "name": "r"})), None),
        ("malformed-row", with_var({"kind": "rec", "fields": {"kind": "list"}}), None),
        ("unknown-type", with_var(q_const("Nope")), None),
        ("oper", with_var({"kind": "oper"}), None),
        ("anonymous-sum", with_var(q_sum(("A", q_tup()))), None),
        ("unknown-kind", with_var({"kind": "real"}), None),
        ("no-kind", with_var({}), None),
        ("variant-collision", with_var(q_const("Act_Inc"), q_typedef("Act_Inc", q_rec(("a", INT)))), None),
        ("int-types-typo", BASE_DECLS, dict(BASE_MANIFEST, int_types={"Expected.cuont": "i32"})),
        ("int-width", BASE_DECLS, dict(BASE_MANIFEST, int_types={"Expected.count": "i7"})),
        ("int-width-number", BASE_DECLS, dict(BASE_MANIFEST, int_types={"Expected.count": 8})),
        ("int-default", BASE_DECLS, dict(BASE_MANIFEST, int_types={"default": "f64"})),
        ("action-undeclared", BASE_DECLS, dict(BASE_MANIFEST, action={"var": "nope"})),
        ("action-unnamed-sum", BASE_DECLS, dict(BASE_MANIFEST, action={"var": "count"})),
        ("action-flat-undeclared", BASE_DECLS, dict(BASE_MANIFEST, action={"vars": ["count", "nope"]})),
        ("no-state-left", [ACT, q_var("last", q_const("Act"))], None),
        ("no-action", BASE_DECLS, dropped("action")),
        ("no-prefix", BASE_DECLS, dropped("prefix")),
        ("empty-package", BASE_DECLS, dict(BASE_MANIFEST, package="")),
        ("no-variables", [ACT], None),
    ]
    out += [codegen_case(name, decls, manifest) for name, decls, manifest in refusals]
    for name, value in [("null", None), ("zero", 0), ("false", False), ("list", []), ("object", {})]:
        out.append(codegen_case("falsy-spec-" + name, manifest=dict(BASE_MANIFEST, spec=value)))
    out.append(codegen_case("scalar-package", manifest=dict(BASE_MANIFEST, package=1.5e300, prefix=12345678901234567890)))
    out.append(codegen_case("manifest-list", manifest_text="[1]"))
    two = [{"name": "a", "declarations": BASE_DECLS}, {"name": "b", "declarations": BASE_DECLS}]
    out.append(codegen_case("ambiguous-module", modules=two))
    out.append(codegen_case("missing-module", modules=two, manifest=dict(BASE_MANIFEST, module="zz")))
    out.append(codegen_case("named-module", modules=two, manifest=dict(BASE_MANIFEST, module="b")))
    imported = [{"name": "m", "declarations": [{"kind": "import", "qualifiedName": "q", "protoName": "lib"}, ACT, q_var("last", q_const("Act")),
                                               q_var("x", q_const("q::Outer")), q_var("y", q_const("q::Inner"))]},
                {"name": "lib", "declarations": [q_typedef("Inner", q_rec(("a", INT))), q_typedef("Outer", q_rec(("in", q_const("Inner")), ("b", INT))),
                                                 ]}]
    out.append(codegen_case("imported", modules=imported, manifest=dict(BASE_MANIFEST, module="m")))
    imported_ok = json.loads(json.dumps(imported))
    imported_ok[1]["declarations"][1] = q_typedef("Outer", q_rec(("v", q_const("Inner")), ("b", INT)))
    imported_ok[0]["declarations"].append(q_var("z", q_const("Inner")))
    imported_ok[0]["declarations"].append(q_typedef("Inner", q_rec(("own", STR))))
    out.append(codegen_case("imported-scope", modules=imported_ok, manifest=dict(BASE_MANIFEST, module="m")))
    missing = json.loads(json.dumps(imported))
    del missing[1]
    out.append(codegen_case("imported-missing", modules=missing, manifest=dict(BASE_MANIFEST, module="m")))
    # Order, counters and memo keys.
    order = [ACT, q_var("last", q_const("Act")),
             *[q_var(n, q_const(n)) for n in ("Ab", "aB", "AB", "ab", "a_", "a0", "abc", "B", "_z")],
             *[q_typedef(n, q_rec(("a", INT))) for n in ("Ab", "aB", "AB", "ab", "a_", "a0", "abc", "B", "_z")]]
    out.append(codegen_case("sort-order", order))
    nested = [ACT, q_var("last", q_const("Act")), q_var("deep", q_set(q_set(q_set(INT)))), q_var("lists", {"kind": "list", "elem": q_tup(q_set(INT), q_rec(("s", q_set(INT))))}),
              q_var("same", q_set(q_set(INT))), q_var("a", q_set(INT)), q_var("b", q_set(INT))]
    out.append(codegen_case("nested-sets", nested))
    out.append(codegen_case("width-by-path", nested, dict(BASE_MANIFEST, int_types={"Expected.a[]": "u8", "Expected.b[]": "i32"})))
    # Text: keys, encodings, surrogates, numbers.
    ir = json.dumps({"modules": [{"name": "m", "declarations": BASE_DECLS}]}, indent=1)
    out.append(codegen_case("ir-crlf", ir_text=ir.replace("\n", "\r\n")))
    out.append(codegen_case("ir-cr", ir_text=ir.replace("\n", "\r")))
    out.append(codegen_case("ir-bom", ir_text="\ufeff" + ir))
    out.append(codegen_case("ir-truncated", ir_text=ir[:len(ir) // 2]))
    out.append(codegen_case("ir-empty", ir_text=""))
    out.append(codegen_case("ir-repeated-keys", ir_text='{"modules":[],"modules":' + json.dumps([{"name": "m", "declarations": BASE_DECLS}]) + "}"))
    out.append(codegen_case("ir-no-result", quint={"write": False}))
    out.append(codegen_case("ir-shape-modules", ir_text="{}", rules=["N2"], expect=refused("codegen: unexpected shape of the typechecked IR\n")))
    out.append(codegen_case("ir-shape-type", [q_var("last", None)], dict(BASE_MANIFEST, action={"var": "last"}), rules=["N2"],
                            expect=refused("codegen: unexpected shape of a type\n")))
    out.append(codegen_case("manifest-crlf", manifest_text=json.dumps(BASE_MANIFEST, indent=1).replace("\n", "\r\n")))
    out.append(codegen_case("manifest-bom", manifest_text="\ufeff" + json.dumps(BASE_MANIFEST)))
    bad_utf8 = json.dumps(BASE_MANIFEST).encode() + b"\xe2\x82"
    out.append(codegen_case("manifest-utf8", manifest_text=bad_utf8))
    out.append(codegen_case("manifest-unicode", manifest=dict(BASE_MANIFEST, package="pkg_é 😀", prefix="préfix")))
    out.append(codegen_case("manifest-surrogate", manifest_text='{"spec":"model/spec.qnt","package":"\\udcff","prefix":"m","action":{"var":"last"}}', rules=["N3"], expect={"files": {}}))
    out.append(codegen_case("manifest-huge-integer", manifest_text='{"spec":' + "9" * 5000 + "}"))
    out.append(codegen_case("manifest-huge", manifest=dict(BASE_MANIFEST, note="x" * 3_000_000)))
    errors = '{"errors":[{"a":1.0,"b":1e300,"c":' + "7" * 80 + ',"d":"\\u0001\\u007f\\b\\f\\n\\r\\t é \\ud800 \\ud83d\\ude00","e":[NaN,Infinity,-Infinity,1e400,-0,-0.0,5e-324,1e16,1e15,0.00001,0.0001,true,null,{},[]]}]}'
    out.append(codegen_case("ir-errors", ir_text=errors))
    for name, quint in [("quint-status", {"status": 1}), ("quint-killed", {"kill": True}), ("quint-output", {"stdout": "a\r\n", "stderr": "b"})]:
        out.append(codegen_case(name, quint=quint))
    out.append(codegen_case("no-spec", spec=None))
    out.append(codegen_case("no-manifest", manifest_path="model/absent.json"))
    for name, path in [("relative-dot", "./model/raven.model.json"), ("not-normal", "model/../model//raven.model.json")]:
        out.append(codegen_case(name, manifest_path=path))
    spaced = codegen_case("spaces", manifest_path="a b/raven.model.json")
    spaced["setup"] += [folder("p/a b"), file("p/a b/raven.model.json", json.dumps(BASE_MANIFEST))]
    out.append(spaced)
    for depth, rules, expect in [(1, (), None), (100, (), None), (399, (), None), (401, ["N5"], None)]:
        type_ = INT
        for _ in range(depth - 1):
            type_ = q_set(type_)
        item = codegen_case(f"depth-{depth}", [ACT, q_var("last", q_const("Act")), q_var("x", type_)])
        if rules:
            item["rules"] = list(rules)
            item["expect"] = refused("codegen: type: Quint type nested deeper than 400\n")
        out.append(item)
    out.append(codegen_case("many-variables", [ACT, q_var("last", q_const("Act")), *[q_var(f"v{i}", INT) for i in range(5000)]]))
    return out


# -------------------------------------------------------------------- shrink
TRACE = ('{ "#meta": {"a": 12345678901234567890123, "f": 5.0},\n "vars": ["i"], "states": [ {"i":0,"big":99999999999999999999, "d":1,"d":2} ,'
         ' {"i":1,"x":5.0},{"i":2,"s":"}],\\"é"},{"i":3} ], "loop": 2 }\n')


def shrink_case(name, trace, runner=None, args=None, extra=(), rules=(), expect=None):
    setup = [folder("p/.raven"), file("p/in.json", trace), *extra]
    args = ["in.json", "out.json", "--runner", "runner"] if args is None else args
    return case("shrink/" + name, SHRINK, args, ["quint", "shrink", *args], setup, fake={"runner": runner or {}}, rules=rules, expect=expect)


def shrink_cases():
    out = [
        shrink_case("minimal", TRACE, {"first": 2, "kind": "STATE"}),
        shrink_case("full-length", TRACE, {"first": 4}),
        shrink_case("first-state", TRACE, {"first": 1, "step": 0}),
        shrink_case("passes", TRACE, {"pass": True}),
        shrink_case("random", TRACE, {"first": 1, "step": 0, "random": True}),
        shrink_case("parse-kind", TRACE, {"first": 1, "step": 0, "kind": "PARSE"}),
        shrink_case("bad-trace-kind", TRACE, {"first": 1, "step": 0, "kind": "BAD_TRACE"}),
        shrink_case("crash", TRACE, {"status": 2, "first": 1}),
        shrink_case("killed", TRACE, {"kill": True}),
        shrink_case("no-diagnostic", TRACE, {"line": "boom"}),
        shrink_case("other-file", TRACE, {"line": "other.json step 1 action A"}),
        shrink_case("unparseable", TRACE, {"line": "{case} step x action A"}),
        shrink_case("tab-diagnostic", TRACE, {"line": "{case} step 1\taction A"}),
        shrink_case("kind-without-word", TRACE, {"first": 2, "line": "{case} step {step} action {action} kind "}),
        shrink_case("elsewhere", TRACE, {"first": 1, "last": True, "step": 0}),
        shrink_case("late-step", TRACE, {"first": 2, "step": 3}),
        shrink_case("huge-step", TRACE, {"first": 1, "line": "{case} step 000123456789012345678901234567890 action A"}),
        shrink_case("leading-zero-step", TRACE, {"first": 2, "line": "{case} step 001 action A kind X rest"}),
        shrink_case("differs", TRACE, {"first": 2, "by_count": 4}),
        shrink_case("unicode-action", TRACE, {"first": 2, "action": "é\"\\😀", "random": True}),
        shrink_case("bad-utf8-stderr", TRACE, {"first": 2, "before": "\udcff\udcfe\r\n", "action": "A\udce2\udc82"}),
        shrink_case("large-stderr", TRACE, {"first": 2, "noise": 2_000_000}),
        shrink_case("crlf-stderr", TRACE, {"first": 2, "line": "{case} step {step} action A\r"}),
        shrink_case("existing-output", TRACE, {"first": 2}, extra=[file("p/out.json", "keep")]),
        shrink_case("dangling-output", TRACE, {"first": 2}, extra=[link("p/out.json", "nowhere")]),
        shrink_case("directory-output", TRACE, {"first": 2}, extra=[folder("p/out.json")]),
        shrink_case("readonly-output", TRACE, {"first": 2}, args=["in.json", "ro/out.json", "--runner", "runner"], extra=[("dir", "p/ro", 0o500)]),
        shrink_case("missing-parent", TRACE, {"first": 2}, args=["in.json", "no/out.json", "--runner", "runner"]),
        shrink_case("missing-runner", TRACE, args=["in.json", "out.json", "--runner", "absent-runner"]),
        shrink_case("runner-not-executable", TRACE, args=["in.json", "out.json", "--runner", "./r"], extra=[file("p/r", "x")]),
        shrink_case("missing-trace", TRACE, args=["absent.json", "out.json", "--runner", "runner"]),
        shrink_case("directory-trace", TRACE, args=[".", "out.json", "--runner", "runner"]),
        shrink_case("output-unicode", TRACE, {"first": 2}, args=["in.json", "sortie é.json", "--runner", "runner"]),
    ]
    edits = [
        ("duplicate-key", TRACE.replace('"vars"', '"states"')),
        ("duplicate-escaped-key", TRACE.replace('"vars"', '"\\u0073tates"')),
        ("trailing", TRACE + "{}"),
        ("states-object", '{"states": {"i":0}}'),
        ("no-states", '{"vars": ["i"]}'),
        ("empty-states", '{"states": []}'),
        ("empty-object", "{}"),
        ("array", '[{"i":0}]'),
        ("empty", ""),
        ("unterminated-string", '{"states": [{"i":0,"s":"abc}]}'),
        ("missing-colon", '{"states" [{"i":0}]}'),
        ("unterminated-array", '{"states": [{"i":0}'),
        ("deep", '{"states": [' + "[" * 300 + "]" * 300 + "]}"),
        ("depth-255", '{"states": [' + "[" * 254 + "]" * 254 + ",1,2,3]}"),
        ("bad-key", '{"sta\\qtes": [1]}'),
        ("control-key", '{"a\tb": 1, "states": [1,2,3,4]}'),
        ("token-4096", '{"states": [' + "1" * 4096 + ",2,3,4]}"),
        ("token-4097", '{"states": [' + "1" * 4097 + ",2,3,4]}"),
        ("unicode-offset", '{"é": "é😀", "states": [1 é]}'),
        ("invalid-utf8", b'{"n":"\xff\xe2\x82", "states": [1,2,3,4]}'),
        ("feff-space", '{"states": [1\ufeff,2,3,4]}'),
        ("mongolian", '{"states": [1\u180e2,2,3,4]}'),
        ("loop-huge", '{"states": [1,2,3,4], "loop": 1000000000000000000000000000000}'),
        ("loop-negative", '{"states": [1,2,3,4], "loop": -1000000000000000000000000000000}'),
        ("loop-zeros", '{"states": [1,2,3,4], "loop": 0000001}'),
        ("loop-text", '{"states": [1,2,3,4], "loop": "3", "z": 1.5}'),
        ("loop-plus", '{"states": [1,2,3,4], "loop": +3}'),
        ("loop-arabic", '{"states": [1,2,3,4], "loop": \u0663}'),
        ("crlf", TRACE.replace("\n", "\r\n")),
    ]
    out += [shrink_case(name, text, {"first": 2}) for name, text in edits]
    for path in sorted((ROOT / "tests/itf").glob("*.json")) + sorted((ROOT / "tests/regression").glob("*.itf.json")):
        out.append(shrink_case("repository-" + path.stem, path.read_bytes(), {"first": 2}))
    big = '{"states": [' + ",".join('{"i":%d,"pad":"%s"}' % (i, "x" * 500_000) for i in range(100)) + "]}"
    out.append(shrink_case("huge-trace", big, {"first": 2}))
    return out


# ------------------------------------------------------------------ bindings
GOOD_C = ("#include <lean/lean.h>\nLEAN_EXPORT uint8_t raven_add8(uint8_t, uint8_t);\nLEAN_EXPORT uint32_t raven_neg(uint32_t);\n"
          "LEAN_EXPORT uint8_t raven_is_ok(uint64_t);\nLEAN_EXPORT uint8_t raven_add8(uint8_t x_1, uint8_t x_2) {\n}\n")
GOOD = [{"export": "raven_neg", "lean": "M.neg", "params": ["Int32"], "result": "Int32"},
        {"export": "raven_add8", "lean": "M.add8", "params": ["UInt8", "UInt8"], "result": "UInt8"},
        {"export": "raven_is_ok", "lean": "M.isOk", "params": ["UInt64"], "result": "Bool"}]


def bindings_case(name, c_text=GOOD_C, exports=GOOD, names=(), rules=(), expect=None, args=None):
    text = exports if isinstance(exports, (str, bytes)) else json.dumps(exports)
    args = ["Module.c", "exports.json", *names] if args is None else args
    return case("bindings/" + name, BINDINGS, args, ["lean", "bindings-file", *args],
                [file("p/Module.c", c_text), file("p/exports.json", text)], rules=rules, expect=expect)


def bindings_cases():
    def edited(index, **changes):
        rows = json.loads(json.dumps(GOOD))
        rows[index].update(changes)
        return rows

    out = [bindings_case("good"), bindings_case("names", names=["pkg_x", "Lib9"])]
    out += [
        bindings_case("result-differs", GOOD_C.replace("uint32_t raven_neg", "uint64_t raven_neg")),
        bindings_case("param-differs", GOOD_C.replace("raven_neg(uint32_t)", "raven_neg(uint64_t)")),
        bindings_case("arity", GOOD_C.replace("raven_neg(uint32_t)", "raven_neg(uint32_t, uint32_t)")),
        bindings_case("lean-type-differs", exports=edited(0, result="UInt64")),
        bindings_case("no-prototype", GOOD_C.replace("LEAN_EXPORT uint32_t raven_neg(uint32_t);\n", "")),
        bindings_case("extra-prototype", GOOD_C + "LEAN_EXPORT uint8_t raven_hidden(uint8_t);\n"),
        bindings_case("extra-prototype-crlf", GOOD_C + "LEAN_EXPORT uint8_t raven_hidden(uint8_t);\r\n"),
        bindings_case("duplicate-prototype", GOOD_C + "LEAN_EXPORT uint32_t raven_neg(uint32_t);\n"),
        bindings_case("duplicate-export", exports=GOOD + [GOOD[0]]),
        bindings_case("nat", exports=edited(0, params=["Nat"])),
        bindings_case("float", exports=edited(0, result="Float")),
        bindings_case("constructor", exports=edited(0, result="constructor")),
        bindings_case("non-scalar", exports=edited(0, params=["?Array UInt8"])),
        bindings_case("zero-params", exports=edited(0, params=[])),
        bindings_case("reserved", exports=edited(0, export="raven_initialize_x")),
        bindings_case("reserved-exact", exports=edited(0, export="raven_is_initialized")),
        bindings_case("reserved-final", exports=edited(0, export="raven_initialize_")),
        bindings_case("not-reserved", GOOD_C.replace("raven_neg", "raven_initializer"), edited(0, export="raven_initializer")),
        bindings_case("bad-name", exports=edited(0, export="Raven_neg")),
        bindings_case("name-stem", exports=edited(0, export="raven_")),
        bindings_case("name-upper", exports=edited(0, export="raven_A")),
        bindings_case("name-newline", exports=edited(0, export="raven_neg\n")),
        bindings_case("no-exports", exports=[]),
        bindings_case("not-a-list", exports={"export": "raven_neg"}),
        bindings_case("truncated", exports="[{"),
        bindings_case("utf8", exports=b"[\xff]"),
        bindings_case("c-utf8", b"\xc3"),
        bindings_case("c-empty", "", rules=["N4"],
                      expect=refused("Lean ABI error: Lean exports raven_neg but Module.c has no LEAN_EXPORT prototype for it\n")),
        bindings_case("crlf", GOOD_C.replace("\n", "\r\n")),
        bindings_case("cr", GOOD_C.replace("\n", "\r")),
        bindings_case("unicode-lean-name", exports=edited(0, lean="M.né 😀")),
        bindings_case("two-spaces", GOOD_C.replace("uint32_t raven_neg", "uint32_t  raven_neg")),
        bindings_case("nbsp-type", GOOD_C.replace("uint32_t raven_neg", "uint32_t\u00a0x raven_neg")),
        bindings_case("space-semicolon", GOOD_C.replace("raven_neg(uint32_t);", "raven_neg(uint32_t) ;")),
        bindings_case("comment-after", GOOD_C.replace("raven_neg(uint32_t);", "raven_neg(uint32_t); // c")),
        bindings_case("two-lines", GOOD_C.replace("raven_add8(uint8_t, uint8_t)", "raven_add8(uint8_t,\nuint8_t)")),
        bindings_case("no-final-newline", GOOD_C.split("LEAN_EXPORT uint8_t raven_add8(uint8_t x_1")[0].rstrip("\n")),
        bindings_case("spaced-params", GOOD_C.replace("raven_neg(uint32_t)", "raven_neg(\u00a0uint32_t )")),
        bindings_case("space-param", GOOD_C.replace("raven_neg(uint32_t)", "raven_neg( )")),
        bindings_case("void", GOOD_C.replace("raven_neg(uint32_t)", "raven_neg(void)")),
        bindings_case("surrogate-name", exports=edited(0, lean="x\udcff")),
        bindings_case("usage", args=["Module.c"]),
        bindings_case("usage-none", args=[]),
        bindings_case("missing-exports", args=["Module.c", "absent.json"]),
        bindings_case("missing-c", args=["absent.c", "exports.json"]),
    ]
    out += [bindings_case("bad-package-" + str(i), names=names) for i, names in enumerate([["Bad"], ["pkg\n"], ["pkg", "9x"], [""], ["_a"], ["pkg", "_x"]])]
    out.append(bindings_case("shape-entry", exports=[1], rules=["N2"], expect=refused("Lean ABI error: export table entry 0 is malformed\n")))
    out.append(bindings_case("shape-missing", exports=[{"export": "raven_a"}], rules=["N2"], expect=refused("Lean ABI error: export table entry 0 is malformed\n")))
    missing = GOOD_C.replace("raven_neg(uint32_t);", "x;").replace("raven_is_ok(uint64_t);", "x;")
    out.append(bindings_case("two-missing", missing, rules=["N4"],
                             expect=refused("Lean ABI error: Lean exports raven_neg but Module.c has no LEAN_EXPORT prototype for it\n")))
    many = [{"export": f"raven_f{i}", "lean": f"M.f{i}", "params": ["UInt8", "Int64", "Bool"], "result": "USize"} for i in range(2000)]
    c_many = "".join(f"LEAN_EXPORT size_t raven_f{i}(uint8_t, uint64_t, uint8_t);\n" for i in range(2000))
    out.append(bindings_case("many", c_many, many))
    return out


# --------------------------------------------------------------------- audit
CLEAN = {"mode": "axioms", "declarations": 3, "theorems": 2, "problems": [],
         "exports": [{"export": "raven_f", "lean": "f é", "params": ["UInt8"], "result": "UInt8"}]}
SOURCE = "theorem t : True := trivial\n"


def audit_case(name, mode="axioms", result=CLEAN, lean=None, args=None, extra=(), env=None, rules=(), expect=None):
    text = result if isinstance(result, (str, bytes)) else json.dumps(result)
    args = ([mode, "Input.lean"] + (["out.json"] if mode == "exports" else [])) if args is None else args
    storage = [] if any(item[1] == "p/.raven" for item in extra) else [folder("p/.raven")]
    return case("audit/" + name, AUDIT, args, ["lean", "audit-file", *args],
                [*storage, file("p/Input.lean", SOURCE), file("p/result.json", text), *extra], env=env, fake={"lean": lean or {}}, rules=rules, expect=expect)


def audit_cases():
    out = [
        audit_case("clean"),
        audit_case("problems", result=dict(CLEAN, problems=["t depends on sorryAx", "x is a custom axiom é"])),
        audit_case("no-theorems", result=dict(CLEAN, theorems=0)),
        audit_case("float-theorems", result=dict(CLEAN, theorems=0.0)),
        audit_case("defs", "defs", dict(CLEAN, theorems=0)),
        audit_case("defs-problems", "defs", dict(CLEAN, problems=["f is marked @[extern]"])),
        audit_case("exports", "exports"),
        audit_case("exports-problems", "exports", dict(CLEAN, problems=["p"])),
        audit_case("exports-empty", "exports", dict(CLEAN, exports=[])),
        audit_case("exports-floats", "exports", dict(CLEAN, exports=[{"a": 1.5, "b": {}, "c": [], "d": [[1], {"e": None}]}])),
        audit_case("exports-directory", "exports", args=["exports", "Input.lean", "."]),
        audit_case("exports-existing", "exports", extra=[file("p/out.json", "old", 0o600)]),
        audit_case("exports-without-out", args=["exports", "Input.lean"]),
        audit_case("unknown-mode", args=["bogus", "Input.lean"]),
        audit_case("no-file", args=["axioms"]),
        audit_case("no-arguments", args=[]),
        audit_case("empty-file-name", args=["axioms", ""]),
        audit_case("missing-file", args=["axioms", "absent.lean"]),
        audit_case("unparseable-result", result='{"problems":[],}'),
        audit_case("empty-result", result=""),
        audit_case("rejects", lean={"compile": {"status": 1, "stdout": "out\r\n", "stderr": "err é\n"}}),
        audit_case("no-olean", lean={"compile": {"write": False}}),
        audit_case("audit-fails", lean={"audit": {"status": 1, "stdout": "a-out\n", "stderr": "a-err\n"}}),
        audit_case("no-result", lean={"audit": {"write": False}}),
        audit_case("compiler-killed", lean={"compile": {"kill": True}}),
        audit_case("output-not-utf8", lean={"compile": {"stderr": "\udcff"}}),
        audit_case("missing-compiler", env={"RAVEN_TOOL_LEAN": "absent-lean"}),
        audit_case("audit-is-file", extra=[file("p/.raven/audit", "x")], rules=["N9"],
                   expect={"stderr": "FileExistsError: [Errno 17] File exists: '<W>/p/.raven/audit'\n"}),
        audit_case("raven-is-file", extra=[file("p/.raven", "x")], rules=["N9"],
                   expect={"stderr": "ValueError: expected a directory at <W>/p/.raven\n"}),
    ]
    for name, result in [("missing-problems", {"declarations": 1, "theorems": 1}), ("missing-theorems", {"declarations": 1, "problems": []}),
                         ("null-result", None)]:
        out.append(audit_case(name, result=result, rules=["N2"],
                              expect={"exit": 1, "stdout": "", "stderr": "audit: the audit result is malformed\n"}))
    return out


# --------------------------------------------------------------------- paths
FILLED = [file("sentinel", "keep")]


def path_layouts():
    """60 layouts of .raven, _apalache-out, the target and the policy."""
    rng = random.Random(20261227)
    local = ["none", "dir", "dir-full", "dir-carried", "link-target", "link-other", "link-broken", "link-loop", "file", "link-parent"]
    paired = ["none", "dir", "link-paired", "link-other", "link-broken", "file", "link-loop"]
    target = ["none", "dir", "filled", "file", "link"]
    policy = ["root", "fallback", "template", "parent"]
    chosen = [(l, "none", "none", p) for l, p in zip(local, policy * 3)]
    chosen += [("none", a, "none", p) for a, p in zip(paired[1:], policy * 2)]
    chosen += [("none", "none", t, p) for t, p in zip(target[1:], policy)]
    chosen += [("dir-full", "dir", "none", p) for p in policy]
    chosen += [("link-target", "link-paired", "dir", p) for p in policy]
    while len(chosen) < 60:
        item = (rng.choice(local), rng.choice(paired), rng.choice(target), rng.choice(policy))
        if item not in chosen:
            chosen.append(item)
    return chosen[:60]


def layout_setup(local, paired, target, policy, digest):
    """The setup entries; digest is the placeholder for the checkout's digest."""
    env, setup = {}, [folder("p"), folder("home"), folder("other")]
    if policy == "root":
        env["RAVEN_BUILD_ROOT"] = "<W>/root"
        where = f"root/p-{digest}"
    elif policy == "fallback":
        where = f"home/.builds/raven/p-{digest}"
    elif policy == "template":
        setup.append(file("home/.config/raven/config.toml", '[build]\nbuild-dir = "~/templ/{workspace-name}-{workspace-path-hash}"\n'))
        where = f"home/templ/p-{digest}"
    else:
        setup.append(file("home/.config/raven/config.toml", '[build]\nbuild-dir = "~/parent"\n'))
        where = f"home/parent/p-{digest}"
    if target == "dir":
        setup.append(folder(where))
    elif target == "filled":
        setup += [file(where + "/old", "o"), folder(where + "/_apalache-out")]
    elif target == "file":
        setup.append(file(where, "keep"))
    elif target == "link":
        setup.append(link(where, "<W>/other"))
    if local == "dir":
        setup.append(folder("p/.raven"))
    elif local == "dir-full":
        setup += [file("p/.raven/a", "1", 0o600), folder("p/.raven/sub"), file("p/.raven/sub/b", "2", 0o755), link("p/.raven/l", "a"), fifo("p/.raven/fifo")]
    elif local == "dir-carried":
        setup.append(file("p/.raven/_apalache-out/c", "3"))
    elif local == "link-target":
        setup.append(link("p/.raven", "<W>/" + where))
    elif local == "link-other":
        setup.append(link("p/.raven", "../other"))
    elif local == "link-broken":
        setup.append(link("p/.raven", "<W>/missing"))
    elif local == "link-loop":
        setup.append(link("p/.raven", ".raven"))
    elif local == "file":
        setup.append(file("p/.raven", "keep"))
    elif local == "link-parent":
        setup.append(link("p/.raven", ".."))
    if paired == "dir":
        setup.append(file("p/_apalache-out/t", "t"))
    elif paired == "link-paired":
        setup.append(link("p/_apalache-out", "<W>/" + where + "/_apalache-out"))
    elif paired == "link-other":
        setup.append(link("p/_apalache-out", "../other"))
    elif paired == "link-broken":
        setup.append(link("p/_apalache-out", "<W>/missing"))
    elif paired == "file":
        setup.append(file("p/_apalache-out", "keep"))
    elif paired == "link-loop":
        setup.append(link("p/_apalache-out", "_apalache-out"))
    return setup, env


PATH_ACTIONS = {"home": ["--print-home"], "path": ["--print-path"], "prepare": [], "migrate": ["--migrate"]}


def path_case(name, action, setup, env=None, project=".", projects=("p",), cwd="p", words=None):
    py = ["--project", project, *PATH_ACTIONS[action]]
    raven = words if words is not None else (["home"] if action == "home" else ["builds", action])
    return case(f"paths/{name}/{action}", PATHS, py, [*raven, "--project", project], setup, env=env, projects=projects, cwd=cwd)


def path_cases():
    out = []
    for index, (local, paired, target, policy) in enumerate(path_layouts()):
        setup, env = layout_setup(local, paired, target, policy, "<D>")
        for action in PATH_ACTIONS:
            out.append(path_case(f"layout-{index:02d}-{local}-{paired}-{target}-{policy}", action, setup, env))
    for action in PATH_ACTIONS:
        base = [folder("p"), folder("home")]
        out.append(path_case("upper-case", action, base, project="../P", projects=("p", "P")))
        out.append(path_case("linked-checkout", action, base + [link("alias", "p")], project="../alias"))
        long_name = "n" * 100
        out.append(path_case("long-name", action, base + [folder(long_name)], project="../" + long_name, projects=(long_name,)))
        out.append(path_case("unicode-name", action, base + [folder(".-é 😀 x-.")], project="../.-é 😀 x-.", projects=(".-é 😀 x-.",)))
        out.append(path_case("symbols-name", action, base + [folder("é")], project="../é", projects=("é",)))
        out.append(path_case("missing-project", action, base, project="../absent"))
        out.append(path_case("file-project", action, base + [file("f", "x")], project="../f/x"))
        for label, root in [("tilde", "~/r"), ("tilde-only", "~"), ("tilde-user", "~no-such-user/r"), ("slashes", "//<W>/r"),
                            ("dots", "<W>/a/../r/./x"), ("relative", "rel"), ("inside", "<W>/p/.raven"), ("ancestor", "<W>"), ("file", "<W>/f/r")]:
            out.append(path_case("root-" + label, action, base + [file("f", "x")], env={"RAVEN_BUILD_ROOT": root}))
    for name, text in toml_documents():
        setup = [folder("p"), file("home/.config/raven/config.toml", text)]
        out.append(path_case("toml-" + name, "path", setup))
    out.append(path_case("xdg", "path", [folder("p"), file("xdg/raven/config.toml", '[build]\nbuild-dir="/x"\n')], env={"XDG_CONFIG_HOME": "<W>/xdg"}))
    out.append(path_case("config-directory", "path", [folder("p"), folder("home/.config/raven/config.toml")]))
    out.append(path_case("config-loop", "path", [folder("p"), link("home/.config/raven/config.toml", "config.toml")]))
    out.append(path_case("config-unreadable", "path", [folder("p"), file("home/.config/raven/config.toml", "", 0o000)]))
    out.append(path_case("builds-home", "home", [folder("p")], words=["builds", "home"]))
    return out


# ---------------------------------------------------------------------- TOML
VALID_TOML = [
    "", "# c\n", "a=1", "a = 1\nb = 2\n", "a.b.c = 1", '"a b".\'c\' = 1', "[t]\na=1", "[ t . u ]\n", "[[x]]\na=1\n[[x]]\na=2", "a = []", "a = [1,]", "a = [\n1, # c\n2\n]",
    "a = {}", "a = {b=1, c.d=2}", 'a = "\\b\\t\\n\\f\\r\\"\\\\ \\u00e9 \\U0001F600"', "a = 'l\\n'", 'a = """\nx\\\n   y"""', "a = '''\n''x'''", 'a = """"q"""""',
    "a = 0x1F_f", "a = 0o7_1", "a = 0b1_0", "a = +1_000", "a = -0", "a = 1.5e+10", "a = 1e10", "a = inf", "a = -nan", "a = +inf",
    "a = 1979-05-27", "a = 1979-05-27T07:32:00Z", "a = 1979-05-27 07:32:00.999999999-07:00", "a = 1979-05-27t07:32:00", "a = 07:32:00.5", "a = 2024-02-29", "a = 2000-02-29",
    "a = true\nb = false", "a = 1\r\nb = 2\r\n", "\t[t]\t# c\n", "[a.b]\n[a]\nc=1", "[[a.b]]\n[a]\nc=1", "a=1979-05-27 # c", "a = [ {b = 1}, [2] ]", "1234 = 1", "- = 1", "_ = 1",
    "[build]\n", "[build]\nother = 1\n", "[other]\nbuild-dir = 1\n", "[[build]]\n", "build = 1", "build = []", "build = {}", 'build = {build-dir = "/abs"}', 'build.build-dir = "~/x"',
    '[build]\nbuild-dir = "/abs/{workspace-path-hash}"', '[build]\nbuild-dir = """\n/abs"""', "[build]\nbuild-dir = '  '", '[build]\nbuild-dir = "\\u00a0"', "[build]\nbuild-dir = 1",
    "[build]\nbuild-dir = []", "[build]\nbuild-dir = {}", "[build]\nbuild-dir = false", "[build]\nbuild-dir = 1979-05-27", '[build]\nbuild-dir = "relative"', '[build]\nbuild-dir = "/a/../b"',
    '[build]\nbuild-dir = "/a/{workspace-name}"', '[build]\nbuild-dir = "/a/{unknown}-{workspace-path-hash}"', '[build]\nbuild-dir = "/{x}/{workspace-path-hash}"',
    '[build]\nbuild-dir = "/a/{workspace-path-hash}/"', '[build]\nbuild-dir = "~nobody-such/a"', '[build]\nbuild-dir = "~"', '[build]\nbuild-dir = "//x//./y"', '[build]\nbuild-dir = "/é 😀"',
]
INVALID_TOML = [
    "a", "a=", "=1", "a==1", "a=1 b=2", "a=1\na=2", "[t]\n[t]", "[t", "[[t]", "[[t]]\n[t]", "a.b=1\na=2", "a=1\na.b=2", "a={}\n[a.b]", "a=[]\n[[a]]", "a={b=1}\na.c=2", "[a]\n[b]\n[a]",
    "a.b=1\n[a]", "[t]\na=1\n[t.a]", "a={b=1,b=2}", "a={b=1,}", "a={b=1", "a={b={},b.c=1}", "a=[1", "a=[1 2]", "a=[,]", 'a="x', "a='x", "a='''x", 'a="""x', 'a="\\q"', 'a="\\u12"',
    'a="\\ud800"', 'a="\\U00110000"', 'a="x\ny"', "a='x\ny'", 'a="\x01"', "a='\x7f'", "# \x01", 'a="""\\ x"""', 'a="""\x00"""', "a='''\x00'''", "a=01", "a=1__0", "a=1_", "a=_1",
    "a=0x_1", "a=1.", "a=.1", "a=+0x1", "a=24:00:00", "a=2023-02-29", "a=1900-02-29", "a=0000-01-01", "a=2023-13-01", "a=2023-01-01T25:00:00", "a=tru", "a=fals", "a=nul", "a=@",
    "\ufeffa=1", "a\u00e9=1", "a=1\rb=2", "[a]\n[a.b]\n[a]", "[[a]]\n[a.b]\n[[a]]\n[a.b]\n[a.b]", "a=1\n[a]", "a=1\n[[a]]", "a=1\n[a.b]", "[a.b]\n[[a]]", "a = [1]\n[a.b]", "  ?", "[]", "[[]]",
    "[a.]", "a..b=1", "a.=1", 'a."b=1', "a=1 # ok\nb", "a=" + "9" * 4301, "a." * 1001 + "a = 1", "a=\x0c1", "[build]\nbuild-dir = \"unterminated", "a=1979-05-27Tx", "a=07:32", "a=1e", "a=--1",
    'a="""x"""""" ', "a=[\n", "a={\n}", "[build]\na.b=1\n[build.a]", '"""k""" = 1', "a=1\n\"a\"=2", "a='1'\n'a'=2", "a={x.y=1,x.z=2}\na.x.w=1",
]


def toml_documents():
    out = [(f"valid-{i:03d}", text) for i, text in enumerate(VALID_TOML)]
    out += [(f"invalid-{i:03d}", text) for i, text in enumerate(INVALID_TOML)]
    out.append(("not-utf8", b"a = \"\xff\""))
    out.append(("huge", "".join(f"k{i} = {i}\n" for i in range(20000))))
    return out


def golden_cases():
    return codegen_cases() + shrink_cases() + bindings_cases() + audit_cases() + path_cases()


# ------------------------------------------------------ generated, live only
def random_text(rng, alphabet, limit):
    return "".join(rng.choice(alphabet) for _ in range(rng.randrange(limit)))


JSON_ALPHABET = ['"', "\\", "{", "}", "[", "]", ",", ":", " ", "\n", "\r", "\t", "a", "b", "u", "0", "1", "9", ".", "e", "E", "+", "-",
                 "n", "t", "f", "I", "N", "é", "😀", "\x01", "\ud800", "d", "8", "c"]


def random_value(rng, depth=0):
    kind = rng.randrange(9 if depth < 4 else 7)
    if kind == 0:
        return rng.choice([None, True, False])
    if kind == 1:
        return rng.randrange(-10 ** rng.randrange(1, 40), 10 ** rng.randrange(1, 40))
    if kind in (2, 3):
        return struct.unpack("<d", struct.pack("<Q", rng.getrandbits(64)))[0]
    if kind in (4, 5, 6):
        return "".join(chr(rng.choice([rng.randrange(32), rng.randrange(32, 127), rng.randrange(128, 0x3000), rng.randrange(0x1F300, 0x1F400)])) for _ in range(rng.randrange(8)))
    if kind == 7:
        return [random_value(rng, depth + 1) for _ in range(rng.randrange(5))]
    return {random_value(rng, 9) if False else f"k{rng.randrange(4)}": random_value(rng, depth + 1) for _ in range(rng.randrange(5))}


def live_json(seed):
    """2,000 documents, valid and broken, and 20,000 floats through `errors`."""
    rng = random.Random(seed)
    out = []
    for batch in range(20):
        values = [random_value(rng) for _ in range(50)]
        out.append(codegen_case(f"live-json-{batch}", ir_text=json.dumps({"errors": values}, ensure_ascii=batch % 2 == 0)
                                if batch % 2 == 0 else json.dumps({"errors": values})))
    for batch in range(20):
        floats = [struct.unpack("<d", struct.pack("<Q", rng.getrandbits(64)))[0] for _ in range(500)]
        floats += [rng.uniform(-1, 1) * 10.0 ** rng.randrange(-25, 25) for _ in range(500)]
        out.append(codegen_case(f"live-floats-{batch}", ir_text=json.dumps({"errors": floats})))
    for index in range(1000):
        if index % 2:
            text = random_text(rng, JSON_ALPHABET, 30)
        else:
            text = json.dumps(random_value(rng), ensure_ascii=rng.random() < 0.5)
            at = rng.randrange(len(text) + 1)
            text = text[:at] + rng.choice(JSON_ALPHABET) + text[at + rng.randrange(2):]
        # A broken manifest: the parser's message and position are compared.
        out.append(codegen_case(f"live-broken-{index}", manifest_text=text.encode("utf-8", "surrogatepass")))
    return out


TOML_PIECES = ["a", "b", ".", "=", " ", "\n", "[", "]", "{", "}", ",", '"', "'", "\\", "#", "1", "0", "_", "-", "+", ":", "T", "x", "e", "u", "true", "inf",
               "build", "build-dir", '"/p"', "1979-05-27", "07:32:00", '"""', "'''", "é", "\r\n", "\t", "\x01"]


def live_toml(seed):
    rng = random.Random(seed)
    out = []
    for index in range(2000):
        if index % 2:
            text = random_text(rng, TOML_PIECES, 16)
        else:
            lines = [rng.choice(VALID_TOML) for _ in range(rng.randrange(1, 5))]
            text = "\n".join(lines)
        setup = [folder("p"), file("home/.config/raven/config.toml", text)]
        out.append(path_case(f"live-toml-{index}", "path", setup))
    return out


def random_type(rng, names, depth=0):
    kind = rng.randrange(8 if depth < 3 else 4)
    if kind < 3:
        return [INT, BOOL, STR][kind]
    if kind == 3:
        return q_const(rng.choice(names)) if names else INT
    if kind == 4:
        return {"kind": rng.choice(["set", "list"]), "elem": random_type(rng, names, depth + 1)}
    if kind == 5:
        return {"kind": "fun", "arg": random_type(rng, names, depth + 1), "res": random_type(rng, names, depth + 1)}
    if kind == 6:
        return q_tup(*[random_type(rng, names, depth + 1) for _ in range(rng.randrange(3))])
    fields = rng.sample(["a", "b", "c", "D", "e_1", "f"], rng.randrange(4))
    return q_rec(*[(f, random_type(rng, names, depth + 1)) for f in fields])


def live_schemas(seed):
    rng = random.Random(seed)
    out = []
    for index in range(500):
        names, typedefs = [], []
        for name in rng.sample(["A", "a", "Bb", "bB", "Z_1", "z1", "Kind", "kind", "Act_X"], rng.randrange(5)):
            if rng.random() < 0.3:
                variants = [(v, rng.choice([q_tup(), random_type(rng, names)])) for v in rng.sample(["X", "Y", "Z"], rng.randrange(1, 4))]
                typedefs.append(q_typedef(name, q_sum(*variants)))
            else:
                typedefs.append(q_typedef(name, random_type(rng, names)))
            names.append(name)
        variables = [q_var(f"v{i}", random_type(rng, names)) for i in range(rng.randrange(1, 6))]
        manifest = dict(BASE_MANIFEST, action={"var": "last"} if rng.random() < 0.7 else {"vars": ["last"]})
        if rng.random() < 0.2:
            manifest["int_types"] = {"default": rng.choice(["u8", "int", "uint"])}
        out.append(codegen_case(f"live-schema-{index}", [ACT, *typedefs, q_var("last", q_const("Act")), *variables], manifest))
    return out


def live_traces(seed):
    rng = random.Random(seed)
    pieces = ["1", "-2.5e3", '"s"', '"\\""', "{}", "[]", "true", "null", '{"a":[1,{"b":2}]}', " ", "é", ",", ":", "}", "]", '"', "\\", "\n"]
    out = []
    for index in range(500):
        states = [rng.choice(pieces[:9]) for _ in range(rng.randrange(6))]
        members = ['"states":[' + ",".join(states) + "]"]
        for key in rng.sample(["#meta", "vars", "loop", "x"], rng.randrange(4)):
            members.append(f'"{key}": {rng.choice(pieces[:9])}' if key != "loop" else f'"loop": {rng.randrange(-2, 7)}')
        rng.shuffle(members)
        text = "{" + ", ".join(members) + "}" + rng.choice(["", "\n", " "])
        if rng.random() < 0.3:
            at = rng.randrange(len(text))
            text = text[:at] + rng.choice(pieces) + text[at + rng.randrange(2):]
        runner = {"first": rng.randrange(1, 6)}
        if rng.random() < 0.3:
            runner["kind"] = rng.choice(["STATE", "PARSE", "REJECT"])
        out.append(shrink_case(f"live-{index}", text, runner))
    return out


def live_c_files(seed):
    rng = random.Random(seed)
    lean = ["UInt8", "UInt16", "UInt32", "UInt64", "USize", "Int8", "Int16", "Int32", "Int64", "Bool"]
    c = dict(zip(lean, ["uint8_t", "uint16_t", "uint32_t", "uint64_t", "size_t", "uint8_t", "uint16_t", "uint32_t", "uint64_t", "uint8_t"]))
    noise = ["LEAN_EXPORT ", "uint8_t", " ", "raven_", "x", "(", ")", ";", "\n", ",", "void", "\r", "\t", "é", "/*", "{"]
    out = []
    for index in range(500):
        exports, lines = [], []
        for i in range(rng.randrange(1, 6)):
            params = [rng.choice(lean) for _ in range(rng.randrange(1, 4))]
            result = rng.choice(lean)
            name = f"raven_{rng.choice('abcz')}{i}"
            exports.append({"export": name, "lean": f"M.f{i}", "params": params, "result": result})
            lines.append(f"LEAN_EXPORT {c[result]} {name}({rng.choice([', ', ',', ' , ']).join(c[p] for p in params)});")
        text = rng.choice(["\n", "\r\n"]).join(lines) + rng.choice(["", "\n"])
        if rng.random() < 0.5:
            at = rng.randrange(len(text))
            text = text[:at] + rng.choice(noise) + text[at + rng.randrange(3):]
        item = bindings_case(f"live-{index}", text, exports)
        out.append(item)
    return out


def live_cases(seed):
    return live_json(seed) + live_toml(seed + 1) + live_schemas(seed + 2) + live_traces(seed + 3) + live_c_files(seed + 4)


# ------------------------------------------------- real tools, repository files
def repository_cases():
    """check-codegen with the real Quint and the audit with the real Lean."""
    out = []
    specs = {}
    for directory in ("specs", "specs/extracted"):
        for path in sorted((ROOT / directory).glob("*.qnt")):
            specs[f"{directory}/{path.name}"] = path.read_bytes()
    for name in ("rich.qnt", "collide.qnt"):
        specs["fixtures/" + name] = (ROOT / "tests/adversarial/itf/fixtures" / name).read_bytes()
    for path in sorted((ROOT / "tests/codegen_negative").glob("*.qnt")):
        specs["negative/" + path.name] = path.read_bytes()
    shared = [file("p/" + rel, data) for rel, data in specs.items()]
    for rel, data in specs.items():
        found = re.search(r"^\s*var\s+(\w+)", data.decode("utf-8"), re.M)
        variable = found.group(1) if found else "none"
        manifest = {"spec": rel, "package": "main", "prefix": "g", "action": {"var": variable}}
        setup = [folder("p/.raven"), *shared, file("p/raven.model.json", json.dumps(manifest))]
        out.append(case("real-quint/" + rel, CODEGEN, ["generate", "raven.model.json"], ["quint", "codegen", "raven.model.json"], setup, tools="quint"))
    for manifest in sorted((ROOT / "examples").rglob("raven.model.json")):
        relative = manifest.relative_to(ROOT).as_posix()
        out.append(case("real-quint/" + relative, CODEGEN, ["check", relative], ["quint", "check-codegen", relative], tools="quint", cwd="<ROOT>"))
    lean_files = [p for directory in ("tests/lean_negative", "tests/adversarial/bridge/fixtures", "proofs", "proofs/extracted")
                  for p in sorted((ROOT / directory).glob("*.lean"))]
    for path in lean_files:
        data = path.read_bytes()
        if re.search(rb"^\s*(public\s+|meta\s+)*import\s+(tests|proofs|lean)", data, re.M) or b"import Mod" in data:
            continue
        relative = path.relative_to(ROOT).as_posix()
        for mode in ("axioms", "defs", "exports"):
            args = [mode, "Input.lean"] + (["out.json"] if mode == "exports" else [])
            out.append(case(f"real-lean/{relative}/{mode}", AUDIT, args, ["lean", "audit-file", *args], [folder("p/.raven"), file("p/Input.lean", data)], tools="lean"))
    return out
