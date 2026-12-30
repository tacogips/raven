"""Fail when a top-level Odin procedure of a production package is named nowhere else.

  python -B scripts/verify_tidy.py              the check
  python -B scripts/verify_tidy.py --self-test  the check on small fixtures with known answers
  python -B scripts/verify_tidy.py --report     line, length and duplicate counts, never a failure

A name counts when it stands in tracked or new .odin, .lean, .py, .toml or .c text outside its own
definition; Odin comments and documents do not count. A private procedure, and every procedure of
a package main, must be named in its own directory (a file-private one in its own file).
"""

from collections import Counter, defaultdict
import os
from pathlib import Path
import re
import subprocess
import sys

# (file, procedure): why it stays although nothing names it. An entry that is not needed fails.
EXCEPTIONS = {}

SUFFIXES = (".odin", ".lean", ".py", ".toml", ".c")
WORD = re.compile(r"\w+")
TOKEN = re.compile(r'"(?:\\.|[^"\\\n])*"|`[^`]*`|\'(?:\\.|[^\'\\\n])+\'|//[^\n]*|/\*.*?\*/', re.S)
PROC = re.compile(r"([A-Za-z_]\w*)\s*::\s*(?:#force_(?:no_)?inline\s+)?proc\b")
CALLED_BY_NAME = re.compile(r"@\(\s*(?:test|init|fini|export|link_name|raven_\w+)\b|[(,]\s*(?:export|link_name)\b")
WINDOW = 7
LONG = 150


def without_comments(text):
    # Keep line numbers: a comment becomes its own line ends.
    return TOKEN.sub(lambda m: "\n" * m[0].count("\n") + " " if m[0][0] == "/" else m[0], text)


def is_test(name):
    return name.startswith(("tests/", "examples/")) or name.endswith("_test.odin") or "/adv_tests/" in name


def procedures(text):
    """(line, name, attributes, line count, uses of the name inside its own definition)"""
    lines = text.split("\n")
    for i, line in enumerate(lines):
        match = PROC.match(line)
        if not match:
            continue
        first = i
        while first and lines[first - 1].startswith("@"):
            first -= 1
        last = i
        if not line.rstrip().endswith(("}", "---")):
            while last + 1 < len(lines) and not lines[last].startswith("}"):
                last += 1
        body = "\n".join(lines[i:last + 1])
        yield i + 1, match[1], " ".join(lines[first:i]), last - i + 1, WORD.findall(body).count(match[1])


def unused(sources):
    counts, found, mains = {}, [], set()
    for name, text in sources.items():
        if name.endswith(".odin"):
            text = without_comments(text)
            if re.search(r"^package main\b", text, re.M):
                mains.add(os.path.dirname(name))
        counts[name] = Counter(WORD.findall(text))
        if name.endswith(".odin"):
            for line, proc, attributes, _, own in procedures(text):
                counts[name][proc] -= own
                if not is_test(name) and proc != "main" and not CALLED_BY_NAME.search(attributes):
                    found.append((name, line, proc, attributes))
    total, local = Counter(), defaultdict(Counter)
    for name, words in counts.items():
        total.update(words)
        if name.endswith(".odin"):
            local[os.path.dirname(name)].update(words)
    dead = []
    for name, line, proc, attributes in found:
        directory = os.path.dirname(name)
        if re.search(r'private\s*=\s*"file"', attributes):
            uses = counts[name][proc]
        elif "private" in attributes or directory in mains:
            uses = local[directory][proc]
        else:
            uses = total[proc]
        if uses <= 0:
            dead.append((name, line, proc))
    return dead


def check(sources, exceptions):
    dead = unused(sources)
    problems = [f"{name}:{line}: nothing names {proc}; delete it or add a reasoned exception"
                for name, line, proc in dead if not exceptions.get((name, proc))]
    known = {(name, proc) for name, _, proc in dead}
    problems += [f"{name}: the exception for {proc} is not needed" for name, proc in exceptions if (name, proc) not in known]
    return problems


def self_test():
    base = {"p/a.odin": "package p\nused :: proc() {\n}\n", "c/main.odin": 'package main\nimport "../p"\nmain :: proc() {p.used()}\n'}
    dead = "package p\ngone :: proc(n: int) {\n\tif n > 0 {gone(n - 1)}\n}\n"
    at = [("p/b.odin", 2, "gone")]
    cases = [
        ("all used", {}, []),
        ("only itself", {"p/b.odin": dead}, at),
        ("a comment and a document are no use", {"p/b.odin": dead + "// gone\n/* gone\n*/\n", "docs/x.md": "gone"}, at),
        ("a test, a proof or a script is a use", {"p/b.odin": dead, "proofs/X.lean": "theorem t : gone = 1"}, []),
        ("a proc group is a use", {"p/b.odin": dead + "group :: proc{gone}\n", "tests/t.odin": "package t\nx := p.group\n"}, []),
        ("private: another package does not count", {"p/b.odin": dead.replace("gone ::", "@(private)\ngone ::"), "q/q.odin": "package q\nx := gone\n"}, [("p/b.odin", 3, "gone")]),
        ("file: another file does not count", {"p/b.odin": dead.replace("gone ::", '@(private = "file")\ngone ::'), "p/c.odin": "package p\nx := gone\n"}, [("p/b.odin", 3, "gone")]),
        ("package main: a script does not count", {"c/b.odin": dead.replace("package p", "package main"), "tests/t.py": "gone"}, [("c/b.odin", 2, "gone")]),
        ("exported", {"p/b.odin": dead.replace("gone ::", "@(export)\ngone ::")}, []),
        ("a test package is not judged", {"tests/p/b.odin": dead}, []),
    ]
    for label, extra, expected in cases:
        sources = {name: text for name, text in {**base, **extra}.items() if name.endswith(SUFFIXES)}
        if unused(sources) != expected:
            sys.exit(f"verify:tidy self-test: {label}: {unused(sources)} instead of {expected}")
    sources = {**base, "p/b.odin": dead}
    if len(check(sources, {})) != 1 or check(sources, {("p/b.odin", "gone"): "kept"}) or \
       len(check(sources, {("p/b.odin", "gone"): ""})) != 1 or len(check(base, {("p/a.odin", "used"): "kept"})) != 1:
        sys.exit("verify:tidy self-test: exceptions")
    print(f"verify:tidy self-test: {len(cases) + 4} cases")


def report(sources):
    production = {name: text for name, text in sources.items() if name.endswith(".odin") and not is_test(name) and ".gen." not in name}
    lengths = [(count, name, line, proc) for name, text in production.items()
               for line, proc, _, count, _ in procedures(without_comments(text))]
    kept, places = {}, defaultdict(list)
    for name, text in production.items():
        stripped = [(i, re.sub(r"\s", "", line)) for i, line in enumerate(without_comments(text).split("\n"), 1)]
        kept[name] = [item for item in stripped if len(item[1]) > 1 and not item[1].startswith("import")]
        for i in range(len(kept[name]) - WINDOW + 1):
            places[tuple(line for _, line in kept[name][i:i + WINDOW])].append((name, i))
    repeated = {(name, i + k) for found in places.values() if len(found) > 1 for name, i in found for k in range(WINDOW)}
    print(f"{len(production)} production files, {sum(text.count(chr(10)) for text in production.values())} lines, {len(lengths)} procedures")
    print(f"{sum(n > LONG for n, *_ in lengths)} procedures over {LONG} lines, {len(repeated)} lines in repeated blocks of {WINDOW} or more")
    for count, name, line, proc in sorted(lengths, reverse=True)[:12]:
        print(f"{count:5} {name}:{line} {proc}")


def main(argv):
    if argv == ["--self-test"]:
        return self_test()
    if argv not in ([], ["--report"]):
        sys.exit("usage: verify_tidy.py [--self-test | --report]")
    listed = subprocess.run(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"], check=True, capture_output=True, timeout=1800)
    names = sorted(set(os.fsdecode(listed.stdout).split("\0")) - {""})
    sources = {name: Path(name).read_text(encoding="utf-8", errors="replace") for name in names
               if name.endswith(SUFFIXES) and not name.startswith("vendor/") and Path(name).is_file()
               and name != "scripts/verify_tidy.py"}
    if argv:
        return report(sources)
    problems = check(sources, EXCEPTIONS)
    if problems:
        sys.exit("\n".join(problems))
    print(f"verify:tidy: every production procedure is named; {len(EXCEPTIONS)} exceptions")


if __name__ == "__main__":
    main(sys.argv[1:])
