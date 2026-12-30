"""Managed Lean roots work through a linked scratch checkout."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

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

# Resolve the checkout's Lean before entering either isolated project.
lean = subprocess.check_output(["mise", "which", "lean"], cwd=ROOT, text=True).strip()

with tempfile.TemporaryDirectory(prefix='lean run ', dir=ROOT / '.raven') as tmp:
    base = Path(tmp)
    checkout = base / 'checkout space'
    checkout.mkdir()
    output = base / 'output space'
    output.mkdir()
    (checkout / '.raven').symlink_to(output, target_is_directory=True)
    shutil.copytree(ROOT / 'lean-odin', checkout / 'lean-odin')
    env = os.environ.copy()
    env.update(HOME=str(base), XDG_CONFIG_HOME=str(base / 'config'), TMPDIR=str(base), RAVEN_TOOL_LEAN=lean)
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
               RAVEN_BUILD_ROOT=str(base / 'build'), RAVEN_TOOL_LEAN=lean, RAVEN_LEAN_BIN='bare_app',
               RAVEN_TOOL_BARE_APP=str(base / 'missing'))
    key = 'RAVEN_TOOL_' + str(base / 'bare_app').upper().replace('-', '_').replace('.', '_')
    env[key] = str(base / 'missing')
    command = [str(RAVEN), 'lean', 'run', 'proofs/Verified.lean', 'appsrc']
    result = subprocess.run(command, cwd=base, env=env, text=True, capture_output=True)
    assert result.returncode == 37 and 'built marker' in result.stdout, (result.returncode, result.stdout, result.stderr)
    source.write_text('package main\nmain :: proc() { invalid_name() }\n')
    result = subprocess.run(command, cwd=base, env=env, text=True, capture_output=True)
    assert result.returncode == 1 and 'invalid_name' in result.stderr and 'built marker' not in result.stdout, (result.returncode, result.stdout, result.stderr)


def concurrent_native_runs(base: Path) -> None:
    for name, value in (('First', 11), ('Second', 103)):
        (base / f'{name}.lean').write_text(
            f'@[export raven_answer] def answer (x : UInt32) : UInt32 := x + {value}\n'
            f'theorem answer_zero : answer 0 = {value} := rfl\n'
        )
    (base / 'appsrc').mkdir()
    (base / 'appsrc' / 'main.odin').write_text('''package main
import "core:fmt"
import lean "../lean-odin"
main :: proc() {
    assert(lean.raven_initialize() == 1)
    fmt.println(lean.raven_answer(0))
}
''')
    env = {k: v for k, v in os.environ.items() if not k.startswith(('RAVEN_LEAN_', 'RAVEN_TOOL_', 'RAVEN_RUN_'))}
    env.update(HOME=str(base), XDG_CONFIG_HOME=str(base / 'config'), TMPDIR=str(base),
               RAVEN_BUILD_ROOT=str(base / 'storage'), RAVEN_TOOL_LEAN=lean, RAVEN_LEAN_OUT='native output')
    subprocess.run([str(RAVEN), 'lean', 'bindings', 'First.lean'], cwd=base, env=env, check=True)
    actual_odin = shutil.which('odin')
    assert actual_odin
    ready, release = base / 'link-ready', base / 'link-release'
    shim = base / 'wait-to-link'
    # Let the second invocation reach the exact point where it used to
    # overwrite the first library, before the first Odin build links it.
    shim.write_text(f'''#!{sys.executable}
import os
from pathlib import Path
import sys
import time

Path({str(ready)!r}).touch()
deadline = time.monotonic() + 90
while not Path({str(release)!r}).exists():
    if time.monotonic() >= deadline:
        sys.exit("timed out waiting to link")
    time.sleep(0.05)
os.execv({actual_odin!r}, [{actual_odin!r}, *sys.argv[1:]])
''')
    shim.chmod(0o755)
    first = [str(RAVEN), 'lean', 'run', 'First.lean', 'appsrc']
    second = [str(RAVEN), 'lean', 'run', 'Second.lean', 'appsrc']
    first_env = {**env, 'RAVEN_LEAN_BIN': 'native output/first app', 'RAVEN_TOOL_ODIN': str(shim)}
    second_env = {**env, 'RAVEN_LEAN_BIN': 'native output/second app'}
    with subprocess.Popen(first, cwd=base, env=first_env, text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE) as active:
        try:
            deadline = time.monotonic() + 60
            while not ready.exists() and active.poll() is None and time.monotonic() < deadline:
                time.sleep(0.05)
            if ready.exists():
                overlap = subprocess.run(second, cwd=base, env=second_env, text=True,
                                         capture_output=True, timeout=25)
                shared_bin = {**env, 'RAVEN_LEAN_OUT': 'other output', 'RAVEN_LEAN_BIN': first_env['RAVEN_LEAN_BIN']}
                same_executable = subprocess.run([str(RAVEN), 'lean', 'build', 'Second.lean', 'appsrc'],
                                                 cwd=base, env=shared_bin, text=True, capture_output=True, timeout=25)
        finally:
            release.touch()
            out, err = active.communicate(timeout=60)
    assert ready.exists(), (active.returncode, out, err)
    print(f'concurrent run: first exit {active.returncode}, stdout {out.splitlines()[-1:]}', flush=True)
    print(f'concurrent run: second exit {overlap.returncode}, stdout {overlap.stdout.splitlines()[-1:]}, '
          f'stderr {overlap.stderr.strip()!r}', flush=True)
    assert active.returncode == 0 and out.splitlines()[-1:] == ['11'], (active.returncode, out, err)
    for result, target in ((overlap, 'libraven.'), (same_executable, 'first app')):
        assert result.returncode == 1 and 'cannot reserve native Lean output' in result.stderr and target in result.stderr, result
    assert not (base / 'native output' / 'second app').exists()
    assert not (base / 'other output' / 'raven.c').exists()
    retry = subprocess.run(second, cwd=base, env=second_env, text=True, capture_output=True, timeout=25)
    assert retry.returncode == 0 and retry.stdout.splitlines()[-1:] == ['103'], retry
    print(f'shared executable rejected; second source retry exit {retry.returncode}, stdout {retry.stdout.splitlines()[-1:]}')


with tempfile.TemporaryDirectory(prefix='lean concurrent ', dir=ROOT / '.raven') as tmp:
    concurrent_native_runs(Path(tmp).resolve())
