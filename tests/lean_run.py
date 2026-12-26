"""Managed Lean roots and native builds work through spaced scratch paths."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RAVEN = ROOT / 'bin' / 'raven'

if len(sys.argv) > 1:
    run = Path(os.environ['RAVEN_RUN_DIR'])
    if sys.argv[1] == 'fail':
        (run / 'Core.lean').write_text('def retained : Nat := 1\n')
        subprocess.run([str(RAVEN), 'lean', 'olean', str(run / 'Core.lean')], check=True)
        (run / 'Bad.lean').write_text('theorem bad : False := by trivial\n')
        status = subprocess.run([str(RAVEN), 'lean', 'prove', str(run / 'Bad.lean')]).returncode
        (run.parent / 'proof-status').write_text(str(status))
        print(run, flush=True)
        sys.exit(status)
    (run / 'Core.lean').write_text('def answer : Nat := 42\n')
    (run / 'Checked.lean').write_text('import Core\ntheorem answer_ok : answer = 42 := rfl\n')
    for args in [('olean', str(run / 'Core.lean')),
                 ('prove', str(run / 'Checked.lean'))]:
        subprocess.run([str(RAVEN), 'lean', *args], check=True)
    assert (run / 'olean' / 'Core.olean').is_file()
    (run / 'Sub').mkdir()
    (run / 'Sub' / 'Nested.lean').write_text('def nested : Nat := 7\n')
    subprocess.run([str(RAVEN), 'lean', 'olean', str(run / 'Sub' / 'Nested.lean')], check=True)
    assert (run / 'olean' / 'Sub' / 'Nested.olean').is_file()
    alias = ROOT / 'bin' / 'raven-lean'
    subprocess.run([str(alias), 'prove', str(Path('.raven') / run.name / 'Checked.lean')], check=True)
    no_prepare = {**os.environ, 'RAVEN_TOOL_PYTHON3_13': '/nonexistent/preparation'}
    # A publication parent is irrelevant to private proof compilation.
    shutil.rmtree(run / 'olean' / 'Sub')
    (run / 'olean' / 'Sub').symlink_to(run / 'Sub', target_is_directory=True)
    (run / 'UsesNested.lean').write_text('import Sub.Nested\ntheorem nested_ok : nested = 7 := rfl\n')
    subprocess.run([str(RAVEN), 'lean', 'prove', str(run / 'UsesNested.lean')], check=True)
    (run / 'Entry.lean').write_text('import Core\nimport Sub.Nested\ndef entry := nested\n')
    prior = (run / 'olean' / 'Core.olean').read_bytes()
    (run / 'Core.lean').write_text('def answer : Nat := 43\n')
    rejected = subprocess.run([str(RAVEN), 'lean', 'olean', str(run / 'Entry.lean')], env=no_prepare)
    assert (run / 'olean' / 'Core.olean').read_bytes() == prior
    assert rejected.returncode == 2
    assert not (run / 'Sub' / 'Nested.olean').exists()
    (run / 'Bad.lean').write_text('theorem bad : False := by trivial\n')
    assert subprocess.run([str(RAVEN), 'lean', 'prove', str(run / 'Bad.lean')]).returncode != 0
    assert (run / 'Core.lean').exists() and (run / 'olean' / 'Core.olean').exists()
    # Each override is independent of the other default.
    custom = run / 'custom'
    subprocess.run([str(RAVEN), 'lean', 'olean', str(run / 'Core.lean')],
                   env={**os.environ, 'RAVEN_LEAN_OLEAN': str(custom)}, check=True)
    assert (custom / 'Core.olean').is_file()
    subprocess.run([str(RAVEN), 'lean', 'olean', str(run / 'Sub' / 'Nested.lean')],
                   env={**os.environ, 'RAVEN_LEAN_SRC': str(run / 'Sub'), 'RAVEN_LEAN_OLEAN': str(custom)}, check=True)
    assert (custom / 'Nested.olean').is_file()
    # A source override independently controls module names, with the run output default.
    subprocess.run([str(RAVEN), 'lean', 'olean', str(run / 'Sub' / 'Nested.lean')],
                   env={**os.environ, 'RAVEN_LEAN_SRC': str(run / 'Sub')}, check=True)
    assert (run / 'olean' / 'Nested.olean').is_file()
    legacy = Path('.raven/Legacy')
    legacy.mkdir(exist_ok=True)
    (legacy / 'Core.lean').write_text('def legacy : Nat := 1\n')
    subprocess.run([str(RAVEN), 'lean', 'olean', '.raven/Legacy/Core.lean'], check=True)
    other = run.with_name('run.0000000000000000')
    other.mkdir(exist_ok=True)
    (other / 'Outside.lean').write_text('def outside : Nat := 1\n')
    assert subprocess.run([str(RAVEN), 'lean', 'olean', str(other / 'Outside.lean')], env=no_prepare).returncode == 2
    (run / 'AliasDir').mkdir()
    (run / 'AliasDir' / 'escape').symlink_to(legacy.resolve(), target_is_directory=True)
    Path('.raven/alias').symlink_to(run / 'AliasDir', target_is_directory=True)
    escaped = '.raven/alias/escape/Core.lean'
    assert subprocess.run([str(RAVEN), 'lean', 'olean', escaped], env=no_prepare).returncode == 2
    subprocess.run([str(RAVEN), 'lean', 'olean', escaped], env={**os.environ, 'RAVEN_LEAN_SRC': str(legacy.resolve())}, check=True)
    foreign = run.parent.parent / 'foreign storage' / 'run.2222222222222222'
    foreign.mkdir(parents=True)
    (foreign / 'Outside.lean').write_text('def outside : Nat := 1\n')
    foreign_env = {**no_prepare, 'RAVEN_RUN_DIR': str(foreign)}
    assert subprocess.run([str(RAVEN), 'lean', 'olean', str(foreign / 'Outside.lean')], env=foreign_env).returncode == 2
    unrelated = {**os.environ, 'RAVEN_RUN_DIR': str(other)}
    assert subprocess.run([str(RAVEN), 'lean', 'olean', str(run / 'Core.lean')], env=unrelated).returncode == 2
    link = run.with_name('run.1111111111111111')
    link.symlink_to(run, target_is_directory=True)
    assert subprocess.run([str(RAVEN), 'lean', 'olean', str(run / 'Core.lean')], env={**os.environ, 'RAVEN_RUN_DIR': str(link)}).returncode == 2
    # A sibling with a shared prefix and a symlink escape cannot become sources.
    sibling = run.with_name(run.name + 'suffix')
    sibling.mkdir()
    (sibling / 'Outside.lean').write_text('def outside : Nat := 1\n')
    (run / 'Escape.lean').symlink_to(sibling / 'Outside.lean')
    for source in (sibling / 'Outside.lean', run / 'Escape.lean'):
        rejected = subprocess.run([str(RAVEN), 'lean', 'olean', str(source)], env=no_prepare)
        assert rejected.returncode == 2
    # Transitive imports must not follow a source symlink out of the run.
    (run / 'Leaked.lean').symlink_to(sibling / 'Outside.lean')
    (run / 'Middle.lean').write_text('import Leaked\ndef middle := outside\n')
    (run / 'Top.lean').write_text('import Middle\ndef top := middle\n')
    for executable, command in ((RAVEN, 'olean'), (alias, 'prove')):
        result = subprocess.run([str(executable), command, str(run / 'Top.lean')], env=no_prepare)
        assert result.returncode == 2
    (Path('Proof.lean')).write_text('theorem checkout_ok : True := trivial\n')
    subprocess.run([str(RAVEN), 'lean', 'prove', 'Proof.lean'], check=True)
    shutil.rmtree(sibling)
    print(run, flush=True)
    sys.exit(0)

with tempfile.TemporaryDirectory(prefix='lean run ', dir=ROOT / '.raven') as tmp:
    base = Path(tmp)
    checkout = base / 'checkout space'
    checkout.mkdir()
    output = base / 'output space'
    output.mkdir()
    (checkout / '.raven').symlink_to(output, target_is_directory=True)
    shutil.copytree(ROOT / 'lean-odin', checkout / 'lean-odin')
    env = os.environ.copy()
    env.update(HOME=str(base), XDG_CONFIG_HOME=str(base / 'config'), TMPDIR=str(base))
    for key in ('RAVEN_BUILD_ROOT', 'RAVEN_LEAN_SRC', 'RAVEN_LEAN_OLEAN', 'RAVEN_KEEP_TEST_SCRATCH'):
        env.pop(key, None)
    (output / 'sentinel').write_text('keep')
    (output / 'olean').mkdir()
    (output / 'olean' / 'shared').write_text('keep')
    result = subprocess.run([str(RAVEN), 'builds', 'run', '--', sys.executable,
                             str(Path(__file__).resolve()), 'child'], cwd=checkout,
                            env=env, text=True, capture_output=True)
    assert result.returncode == 0, result.stdout + result.stderr
    assert not Path(result.stdout.strip().splitlines()[-1]).exists()
    assert (output / 'sentinel').read_text() == 'keep'
    assert (output / 'olean' / 'shared').read_text() == 'keep'
    failed = subprocess.run([str(RAVEN), 'builds', 'run', '--', sys.executable,
                             str(Path(__file__).resolve()), 'fail'], cwd=checkout,
                            env=env, text=True, capture_output=True)
    assert failed.returncode == int((output / 'proof-status').read_text()) != 0, failed.stdout + failed.stderr
    retained = Path(failed.stdout.strip().splitlines()[-1])
    assert (retained / 'Bad.lean').is_file()
    assert (retained / 'Core.lean').is_file() and (retained / 'olean' / 'Core.olean').is_file()
print('managed Lean run check passed')


def executable_script(path, body):
    path.write_text('#!/usr/bin/env python3\n' + body)
    path.chmod(0o755)


def check_tool_selection(base, env, command):
    # Capture the installed tools before adding the fake mise and PATH lean.
    where = ['where', 'github:leanprover/lean4']
    lean_root = subprocess.check_output(['mise', *where], env=env, text=True).strip()
    lean = str(Path(lean_root) / 'bin' / 'lean')
    odin = shutil.which('odin', path=env['PATH'])
    assert os.access(lean, os.X_OK) and odin

    bundle = base / 'Lean bundle'
    bundle_bin = bundle / 'bin'
    bundle_bin.mkdir(parents=True)
    host_bin = base / 'host tools'
    host_bin.mkdir()
    log = base / 'tools.jsonl'
    prelude = (
        'import json, os, shutil, sys\n'
        'def record(*entry):\n'
        f'    with open({str(log)!r}, "a") as stream:\n'
        '        print(json.dumps(entry), file=stream)\n'
    )
    executable_script(host_bin / 'mise', prelude +
                      'record("mise", sys.argv[1:])\n'
                      f'assert sys.argv[1:] == {where!r}\n'
                      'mode = os.environ["TEST_MISE_LOOKUP"]\n'
                      'assert mode != "forbidden", "explicit Lean override called mise"\n'
                      'if mode == "fail": sys.exit(1)\n'
                      f'print({str(bundle)!r})\n')
    for tool in ('cc', 'clang', 'ld'):
        executable_script(bundle_bin / tool, prelude +
                          f'record("bundle {tool}")\n'
                          f'sys.exit("unexpected bundle {tool}")\n')

    def wrap_lean(path, label):
        executable_script(path, prelude + f'record({label!r}, sys.argv[1:], os.environ["PATH"])\n'
                          f'os.execv({lean!r}, [{lean!r}, *sys.argv[1:]])\n')

    wrap_lean(bundle_bin / 'lean', 'bundle lean')
    override = base / 'explicit compiler' / 'lean'
    override.parent.mkdir()
    wrap_lean(override, 'explicit lean')
    executable_script(host_bin / 'lean', prelude +
                      'record("decoy lean")\n'
                      'sys.exit("unexpected PATH lean")\n')
    host_tools = ('cc', 'clang', 'ld')
    executable_script(host_bin / 'odin', prelude +
                      f'record("odin", os.environ["PATH"], [shutil.which(tool) for tool in {host_tools!r}])\n'
                      f'os.execv({odin!r}, [{odin!r}, *sys.argv[1:]])\n')

    path = os.pathsep.join((str(host_bin), env['PATH']))
    tool_env = {**env, 'PATH': path, 'TEST_MISE_LOOKUP': 'bundle'}
    result = subprocess.run(command, cwd=base, env=tool_env, text=True, capture_output=True)
    events = [json.loads(line) for line in log.read_text().splitlines()]
    assert result.returncode == 37 and 'built marker' in result.stdout, (
        result.returncode, result.stdout, result.stderr, events)
    assert [entry for entry in events if entry[0] == 'mise'] == [['mise', where]], events
    assert [entry for entry in events if entry[0] == 'odin'] == [
        ['odin', path, [shutil.which(tool, path=path) for tool in host_tools]]
    ], events
    assert all(entry[0] in ('mise', 'bundle lean', 'odin') for entry in events), events
    calls = [entry[1] for entry in events if entry[0] == 'bundle lean']
    assert ['-DwarningAsError=true', 'proofs/Verified.lean'] in calls, calls
    assert sum('-o' in args and args[-1].endswith('/RavenAudited.lean') for args in calls) == 2, calls
    assert [args[2] for args in calls if args[0] == '--run'] == ['axioms', 'exports'], calls
    assert any('-c' in args and args[-1] == 'proofs/Verified.lean' for args in calls), calls
    assert ['bundle lean', ['--print-prefix'], path] in events, events

    proof = [str(RAVEN), 'lean', 'prove', 'proofs/Verified.lean']
    log.write_text('')
    explicit_env = {**tool_env, 'RAVEN_TOOL_LEAN': str(override), 'TEST_MISE_LOOKUP': 'forbidden'}
    subprocess.run(proof, cwd=base, env=explicit_env, check=True)
    events = [json.loads(line) for line in log.read_text().splitlines()]
    assert all(entry[0] == 'explicit lean' for entry in events), events
    labels = [entry[0] for entry in events if entry[1] != ['--print-prefix']]
    assert labels == ['explicit lean'] * 3, labels

    log.write_text('')
    wrap_lean(host_bin / 'lean', 'PATH lean')
    subprocess.run(proof, cwd=base, env={**tool_env, 'TEST_MISE_LOOKUP': 'fail'}, check=True)
    events = [json.loads(line) for line in log.read_text().splitlines()]
    assert all(entry[0] in ('mise', 'PATH lean') for entry in events), events
    labels = [entry[0] for entry in events if entry[1] != ['--print-prefix']]
    assert labels == ['mise', 'PATH lean', 'PATH lean', 'PATH lean'], labels
    print('Lean compiler selection preserved host PATH and tool lookup')


# Execute the artifact just built even when its bare name has a tool override.
with tempfile.TemporaryDirectory(prefix='lean binary ', dir=ROOT / '.raven') as tmp:
    base = Path(tmp).resolve()
    shutil.copytree(ROOT / 'lean-odin', base / 'lean-odin')
    (base / 'proofs').mkdir()
    shutil.copy(ROOT / 'proofs' / 'Verified.lean', base / 'proofs' / 'Verified.lean')
    package = base / 'appsrc'
    package.mkdir()
    source = package / 'main.odin'
    source.write_text('package main\nimport "core:fmt"\nimport "core:os"\nmain :: proc() { fmt.println("built marker"); os.exit(37) }\n')
    env = {k: v for k, v in os.environ.items() if not k.startswith(('RAVEN_LEAN_', 'RAVEN_TOOL_', 'RAVEN_RUN_'))}
    env.update(HOME=str(base), XDG_CONFIG_HOME=str(base / 'config'), TMPDIR=str(base),
               RAVEN_BUILD_ROOT=str(base / 'build'), RAVEN_LEAN_BIN='bare_app',
               RAVEN_TOOL_BARE_APP=str(base / 'missing'))
    key = 'RAVEN_TOOL_' + str(base / 'bare_app').upper().replace('-', '_').replace('.', '_')
    env[key] = str(base / 'missing')
    command = [str(RAVEN), 'lean', 'run', 'proofs/Verified.lean', 'appsrc']
    check_tool_selection(base, env, command)
    source.write_text('package main\nmain :: proc() { invalid_name() }\n')
    result = subprocess.run(command, cwd=base, env=env, text=True, capture_output=True)
    assert result.returncode == 1 and 'invalid_name' in result.stderr and 'built marker' not in result.stdout, (result.returncode, result.stdout, result.stderr)
