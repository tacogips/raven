"""Check the Raven source identity and reuse across independent CLI builds."""
from __future__ import annotations

import json
import os
from pathlib import Path
import shutil

from verify_reuse import ALL, ROOT, RAVEN, Lab, command, expect, records, replace, require, shown, write

SOURCE_TREES = ("cli", "formal", "ir", "lean-odin", "quint-odin", "reuse", "support",
                "tests/parity_native/spec")


def copy_sources(directory):
    for name in SOURCE_TREES:
        shutil.copytree(ROOT / name, directory / name, ignore=shutil.ignore_patterns("raven-boot"))
    return directory


def build_cli(odin, tree, output, directory, mode="-o:none", flags=()):
    output.parent.mkdir(parents=True, exist_ok=True)
    command([odin, "check", "cli", "-vet"], tree, None, directory)
    command([odin, "build", "cli", "-vet", mode, f"-out:{output}", *flags],
            tree, None, directory)


def identity_probe(odin, tree, directory, *flags):
    # Compile the production manifest and hasher without linking the rest of the CLI
    # for each one-byte edit. Use the same two CLI config declarations.
    package = tree / "cli/identity_probe.odin"
    constants = [
        next(line for line in (tree / "cli" / file).read_text().splitlines()
             if line.startswith(name + " ::"))
        for file, name in (("alloc.odin", "RAVEN_TEST_FAULTS"), ("veil_cache.odin", "VEIL_CACHE_TICK"))
    ]
    source = (tree / "cli/reuse_identity.odin").read_text()
    source = source.replace('import "core:strings"',
                            'import "core:strings"\nimport "core:time"\nimport "core:mem/virtual"')
    write(package, source + "\n" + "\n".join(constants) + """
out_of_memory :: proc() -> ! {panic("out of memory")}
main :: proc() {
    arena: virtual.Arena
    if virtual.arena_init_growing(&arena) != nil {out_of_memory()}
    defer virtual.arena_destroy(&arena)
    // lifetime: main owns the arena through the end of the probe.
    context.allocator = virtual.arena_allocator(&arena)
    start := time.tick_now()
    files := raven_source_files()
    digest := raven_source_tree_hash(files)
    elapsed := time.tick_since(start)
    sample := transmute([]byte)string("Raven source identity\\x00")
    if raven_source_file_hash(sample) != support.hash_bytes(sample) {
        panic("platform and portable SHA-256 differ")
    }
    fmt.printfln("%x %.3f", digest, f64(elapsed) / f64(time.Millisecond))
    for f in files {fmt.println(f.path)}
}
""")
    binary = directory / "identity-probe"
    try:
        command([odin, "check", package, "-file", "-vet", *flags], tree, None, directory)
        command([odin, "build", package, "-file", "-vet", "-o:none", f"-out:{binary}", *flags],
                tree, None, directory)
    finally:
        package.unlink()
    result = command([binary], directory, None, directory)
    header, *paths = result.stdout.splitlines()
    digest, elapsed = header.rsplit(" ", 1)
    return digest, float(elapsed), set(paths)


def audit(odin, tree, logs, exported):
    _, elapsed, embedded = identity_probe(odin, tree, logs)
    # Resolve the same source spelling from either a plain or symlinked checkout.
    odin_root = Path(command([odin, "root"], tree, None, logs).stdout.strip()).resolve()
    tree = tree.resolve()
    deps = json.loads(exported.read_text())
    expected = set()
    for field in ("source_files", "load_files"):
        require(deps[field], f"compiler exported no {field}")
        for name in deps[field]:
            file = Path(name).resolve()
            if file.is_relative_to(tree):
                expected.add(file.relative_to(tree).as_posix())
            else:
                expected.add("odin/" + file.relative_to(odin_root).as_posix())
    require(expected <= embedded, f"Raven identity is missing {sorted(expected - embedded)}")
    print(f"Identity covers all {len(expected)} exported files; probe hash took {elapsed:.3f} ms", flush=True)


def source_edits(directory, odin):
    directory.mkdir()
    tree = copy_sources(directory / "source")
    digest, _, _ = identity_probe(odin, tree, directory)
    for name in (
        "cli/main.odin", "cli/audit_program.odin", "cli/audit_results.odin",
        "cli/verify_budget.odin", "cli/verify_slots_posix.odin",
        "cli/process_limit_posix.odin", "cli/verify_models.odin",
        "formal/closure.odin", "formal/schedule_ready_test.odin",
        "ir/types.odin", "ir/args/args.odin",
        "ir/cmd/main.odin", "ir/kernel/kernel.odin", "lean-odin/Audit.lean",
        "lean-odin/runtime.c", "quint-odin/itf.odin", "reuse/capture.odin",
        "reuse/slots.odin", "reuse/slots_posix.odin", "reuse/slots_windows.odin", "reuse/slots_test.odin",
        "reuse/rule/program.odin", "support/files.odin", "tests/parity_native/spec/spec.odin",
    ):
        file = tree / name
        original = file.read_bytes()
        require(original.endswith(b"\n"), f"expected trailing newline in {name}")
        file.write_bytes(original[:-1] + b" ")
        try:
            changed, _, _ = identity_probe(odin, tree, directory)
            require(changed != digest, f"one-byte edit in {name} kept the Raven identity")
        finally:
            file.write_bytes(original)
    for flag in ("-debug", "-no-bounds-check", "-disable-assert",
                 "-define:COMPRESS_MEMORY_MAX=1048576", "-define:JSON_MAX_DEPTH=129", "-define:RAVEN_VEIL_CACHE_TICK=21",
                 "-define:ODIN_REGEX_MAX_CAPTURE_GROUPS=11", "-define:ODIN_DEBUG_REGEX=true",
                 "-define:RAVEN_TEST_TIME_LIMIT=2"):
        changed, _, _ = identity_probe(odin, tree, directory, flag)
        require(changed != digest, f"{flag} kept the Raven identity")
    print("Identity changes on each one-byte Raven source edit and on behavioral compiler flags", flush=True)


def reuse_across_builds(directory, odin):
    directory.mkdir()
    tree = copy_sources(directory / "other checkout")
    exported = directory / "compiled.json"
    sized = directory / "size/raven"
    build_cli(odin, tree, sized, directory, "-o:size",
              ("-export-dependencies:json", f"-export-dependencies-file:{exported}"))
    audit(odin, tree, directory, exported)

    # Restore the former key fact to write valid records in the unchanged store format.
    new_fact = 'reuse.add_value(&c, "raven-source-v1", string(state.raven_source[:]))'
    old_fact = "raven, _ := os.get_executable_path(context.allocator)\n\treuse.add_required_file(&c, raven, tool = true)"
    for name in ("verify_reuse.odin", "builds_odin_inputs.odin"):
        replace(tree / "cli" / name, new_fact, old_fact)
    legacy = directory / "legacy/raven"
    build_cli(odin, tree, legacy, directory)
    shutil.rmtree(tree)

    lab = Lab(directory / "verify", legacy)
    lab.setup()
    expect(lab.run(), ALL, set())
    expect(lab.run(), set(), ALL)
    old = {p.name: p.read_bytes() for p in records(lab)}
    prior_descriptions = {p.name: p.read_bytes() for p in lab.store.glob("last.*")}
    require(old, "legacy verify wrote no records")

    project = directory / "program"
    write(project / "app/main.odin", 'package main\nimport "core:fmt"\nmain :: proc() {fmt.println("shared program")}\n')
    command([odin, "check", "app", "-vet"], project, None, directory)
    env = {key: value for key, value in os.environ.items() if not key.startswith("RAVEN_")}
    env |= {"RAVEN_BUILD_ROOT": str(directory / "program-out"),
                        "RAVEN_COMPILE_SLOT_DIR": str(directory / "slots"),
                        "RAVEN_TOOL_ODIN": str(odin)}

    def program(binary, verb):
        result = command([binary, "builds", "odin", "build", "app", "-o:none", "--verbose"],
                         project, env, directory)
        require(f"raven: {verb} " in result.stderr, shown(result))
        return Path(result.stdout.strip())

    legacy_program = program(legacy, "compiled")
    require(program(legacy, "reused") == legacy_program, "legacy program was never reused")
    lab.binary = RAVEN
    expect(lab.run(), ALL, set())
    normal_program = program(RAVEN, "compiled")
    require(normal_program != legacy_program, "new Raven reused a legacy program")
    require(all((lab.store / name).read_bytes() == data for name, data in old.items()),
            "new Raven disturbed legacy pass records")
    require(len(prior_descriptions) == len(ALL) and
            all((lab.store / name).read_bytes() != data for name, data in prior_descriptions.items()),
            "latest descriptions did not advance to the new passes")

    lab.binary = sized
    expect(lab.run(), set(), ALL)
    require(program(sized, "reused") == normal_program, "size build did not reuse the stored program")
    result = command([normal_program], project, env, directory)
    require(result.stdout.strip() == "shared program", shown(result))
    print("Verify and Odin builds reuse across -o:none and -o:size; legacy records are harmless", flush=True)
