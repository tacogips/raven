"""Source mutants of the Odin helpers. Each must be rejected by a named check.

Started by ``run.py --mutants``. A copy of cli/ (with what it imports and loads) gets
one defect, is built, and must fail the golden case or check named beside it. The
unchanged copy passes the same checks first. Each replaced text occurs exactly once.
"""
from __future__ import annotations

import shutil
from pathlib import Path

PARTIAL = "partial-writes"

# (name, defect, [(file, old, new)], golden case id or PARTIAL)
MUTANTS = [
    ("M1", "a set takes its number before its element", [(
        "cli/codegen_types.odin",
        '\t\telement := info(g, elem, strings.concatenate({path, "[]"})) or_return\n'
        '\t\tfn := fmt.aprintf("decode_%s_%d", kind, next_counter(g))\n',
        '\t\tnumber := next_counter(g)\n'
        '\t\telement := info(g, elem, strings.concatenate({path, "[]"})) or_return\n'
        '\t\tfn := fmt.aprintf("decode_%s_%d", kind, number)\n')], "codegen/nested-sets"),
    ("M2", "upper case sorts before lower case", [(
        "cli/codegen_types.odin", "if au != bu {return bu}", "if au != bu {return au}")], "codegen/sort-order"),
    ("M3", "the fingerprint loses the separating zero byte", [(
        "cli/codegen.odin", "\tappend(&digest_input, 0)\n", "")], "codegen/base"),
    ("M4", "the memo key of a set loses the path", [(
        "cli/codegen_types.odin",
        'key := strings.concatenate({structure, "@", path}) // int widths may differ by path',
        "key := structure // int widths may differ by path")], "codegen/width-by-path"),
    ("M5", "the scope of an imported module is not restored", [(
        "cli/codegen_types.odin", "\tg.scope = saved_scope\n", "\t_ = saved_scope\n")], "codegen/imported-scope"),
    ("M6", "an unknown int_types key is accepted", [(
        "cli/codegen.odin", 'if pair.key != "default" && !g.used_paths[pair.key] {',
        'if false && pair.key != "default" && !g.used_paths[pair.key] {')], "codegen/int-types-typo"),
    ("M7", "a lasso with loop equal to the length is kept", [(
        "cli/shrink.odin", "!decimal_below(raw, n)", "!decimal_below(raw, n + 1)")], "shrink/minimal"),
    ("M8", "the second probe is skipped", [(
        "cli/shrink.odin", "\tb := probe_once(s, n) or_return\n", "\tb := a\n")], "shrink/random"),
    ("M9", "the token limit is removed", [(
        "cli/shrink.odin", "for _ in 0 ..< SHRINK_TOKEN_LIMIT {", "for {")], "shrink/token-4097"),
    ("M10", "offsets count bytes", [(
        "cli/shrink.odin", "utf8.rune_count_in_string(s.text[:i])))", "len(s.text[:i])))")], "shrink/unicode-offset"),
    ("M11", "an existing new file is replaced", [
        ("cli/publish_posix.odin",
         "\tif posix.lstat(destination, &info) == .OK {return os_error(int(posix_errno_value(.EEXIST)), path)}\n", "\t_ = info\n"),
        ("cli/publish_posix.odin", "\tcode = rename_exclusive_errno(temporary, destination)\n",
         "\tif posix.rename(temporary, destination) != 0 {code = last_errno()}\n"),
    ], "shrink/existing-output"),
    ("M12", "Int32 is treated as unsigned", [(
        "cli/bindings.odin", '{"Int32", "uint32_t", "u32", "i32", "signed"},',
        '{"Int32", "uint32_t", "u32", "i32", "unsigned"},')], "bindings/good"),
    ("M13", "the C result type is not compared", [(
        "cli/bindings.odin", "if proto.result != r.c {", "if false && proto.result != r.c {")], "bindings/result-differs"),
    ("M14", "a prototype may not span two lines", [(
        "cli/bindings.odin", "\tend := close + 2\n",
        "\tif strings.index_byte(text[at:close], '\\n') >= 0 {return}\n\tend := close + 2\n")], "bindings/two-lines"),
    ("M15", "an audit of zero theorems passes", [(
        "cli/audit.odin", 'if text == "0" {return nil, audit_fail(',
        'if false && text == "0" {return nil, audit_fail(')], "audit/no-theorems"),
    ("M16", "the problems of an audit are ignored", [(
        "cli/audit.odin", 'return nil, audit_fail(label, " audit failed:\\n  ", joined)',
        'if false {return nil, audit_fail(label, " audit failed:\\n  ", joined)}')], "audit/problems"),
    ("M17", "the platform call replaces realpath", [
        ("cli/compat_fs.odin", 'import "core:strings"\n', 'import "core:os"\nimport "core:strings"\n'),
        ("cli/compat_fs.odin", "\tif strings.index_byte(filename, 0) >= 0 {\n",
         "\tif absolute, e := os.get_absolute_path(filename, context.allocator); e == nil {return absolute, true}\n"
         "\tif strings.index_byte(filename, 0) >= 0 {\n"),
    ], "paths/upper-case/path"),
    ("M18", "a destination is opened with truncation", [
        ("cli/publish_posix.odin", "if exists && !posix.S_ISREG(info.st_mode) {", "if true {"),
        ("cli/publish_posix.odin", "fd := posix.open(s.target, {.WRONLY, .CLOEXEC})",
         "fd := posix.open(s.target, {.WRONLY, .CREAT, .TRUNC, .CLOEXEC}, posix.mode_t{.IRUSR, .IWUSR})"),
    ], PARTIAL),
]


def copy_sources(root: Path, target: Path) -> None:
    shutil.copytree(root / "cli", target / "cli", ignore=shutil.ignore_patterns("raven-boot"))
    # The binary embeds these (support/files.odin).
    for name in ("support", "formal", "reuse", "ir", "quint-odin", "tests/parity_native/spec"):
        shutil.copytree(root / name, target / name)
    (target / "lean-odin").mkdir(parents=True)
    for name in ("Audit.lean", "runtime.c"):
        shutil.copy(root / "lean-odin" / name, target / "lean-odin" / name)


def apply(target: Path, edits: list) -> None:
    for relative, old, new in edits:
        path = target / relative
        source = path.read_text(encoding="utf-8")
        if source.count(old) != 1:
            raise ValueError(f"{relative}: {old!r} occurs {source.count(old)} times")
        path.write_text(source.replace(old, new), encoding="utf-8")


def problem(module, context, table: dict, golden: dict, check: str) -> str | None:
    """What the named check reports; None when it passes."""
    if check == PARTIAL:
        return "\n".join(module.check_partial_writes(context)) or None
    return module.compare(table[check], golden[check], module.run_one(context, table[check], True))


def context_for(module, scratch: Path, name: str, edits: list, base=None):
    home = scratch / "mutants" / name
    copy_sources(module.ROOT, home / "source")
    apply(home / "source", edits)
    binary = module.build_raven(home, source=home / "source")
    return module.Context(home, binary, base)


def run(module, scratch: Path, base: Path | None) -> int:
    table = {item["id"]: item for item in module.all_golden_cases()}
    golden = module.load_golden()
    checks = sorted({check for *_, check in MUTANTS})
    unchanged = context_for(module, scratch, "unchanged", [])
    broken = [f"{check}: {found}" for check in checks if (found := problem(module, unchanged, table, golden, check))]
    if broken:
        print("\n".join("FAIL unchanged build: " + line for line in broken))
        return 1

    def one(mutant):
        name, defect, edits, check = mutant
        try:
            context = context_for(module, scratch, name, edits, base)
        except (ValueError, SystemExit) as error:
            return f"FAIL {name} ({defect}): not built: {error}"
        if problem(module, context, table, golden, check) is None:
            return f"FAIL {name} ({defect}): survives {check}"
        if name == "M3" and base is not None:
            failures, _, references = module.live_comparison(
                context, module.live_probe_cases(), module.read_live_golden(), False)
            if (len(failures) != 1 or not failures[0].startswith(module.LIVE_PROBE + "\n")
                    or references != {module.LIVE_PROBE}):
                return f"FAIL H2: mutant digest comparison {failures}, {references}"
            print(f"H2: {module.LIVE_PROBE} rejected M3; the unaffected case used its digest", flush=True)
        return f"ok {name} ({defect}): rejected by {check}"

    lines = module.parallel(one, MUTANTS)
    print("\n".join(lines))
    survivors = sum(line.startswith("FAIL") for line in lines)
    print(f"source mutants: {len(MUTANTS) - survivors} of {len(MUTANTS)} rejected")
    return 1 if survivors else 0
