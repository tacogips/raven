"""Exercise real simulations with and without a consumer inside private builds runs."""
from itertools import product
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RAVEN = Path(os.environ.get('RAVEN_TEST_BINARY', ROOT / 'bin/raven')).resolve()
with tempfile.TemporaryDirectory(prefix='simulate ', dir=os.environ.get('RAVEN_RUN_DIR', ROOT / '.raven')) as tmp:
    base = Path(tmp).resolve()
    checkout = base / 'checkout'
    checkout.mkdir()
    output = base / 'output space'
    output.mkdir()
    (checkout / '.raven').symlink_to(output, target_is_directory=True)
    (checkout / 'specs').mkdir()
    shutil.copy(ROOT / 'specs/counter.qnt', checkout / 'specs/counter.qnt')
    # A relative HOME keeps Quint's installer arguments free of spaces even
    # when TMPDIR and the physical output directory contain spaces.
    (checkout / '.home').mkdir()
    env = os.environ.copy()
    env.update(HOME='.home', XDG_CONFIG_HOME='.home/config')
    env.pop('RAVEN_BUILD_ROOT', None)
    env.pop('RAVEN_RUN_DIR', None)
    env.pop('RAVEN_QUINT_KEEP_ALL', None)
    env.pop('RAVEN_KEEP_TEST_SCRATCH', None)
    sibling = output / 'run.0123456789abcdef'
    sibling.mkdir()
    (sibling / 'sentinel').write_text('safe')
    def invoke(args, extra=None):
        return subprocess.run([str(RAVEN), *args], cwd=checkout, env=env | (extra or {}), text=True, capture_output=True)
    def paths(result):
        assert result.returncode == 0, result.stderr
        return re.findall(r'ITF directory (.*?) \(seed ', result.stdout)
    (checkout / 'inspect traces.py').write_text('''import json, os, pathlib, sys
d = pathlib.Path(os.environ['RAVEN_TRACE_DIR'])
assert d.is_absolute() and list(d.iterdir()) == [d / '0.itf.json']
assert json.loads((d / '0.itf.json').read_text())['states']
assert len(sys.argv) == 4 and sys.argv[1:3] == ['spaced argument', '--after-simulate']
print('consumed ' + str(d))
sys.exit(int(sys.argv[3]))
''')
    program = r'''import json, os, pathlib, re, subprocess, sys
p = pathlib.Path(os.environ['RAVEN_RUN_DIR'])
parent = p.parent if os.environ.get('RAVEN_QUINT_KEEP_ALL') == '1' else p
status = int(sys.argv[2])
consumer = sys.argv[3] == 'consumer'
seen = []
for outcome in (0, status):
 args = [sys.argv[1], 'quint', 'simulate', 'specs/counter.qnt', 'safe', '1', '2']
 if consumer:
  args += ['--after-simulate', sys.executable, 'inspect traces.py', 'spaced argument',
           '--after-simulate', str(outcome)]
 expected = outcome if consumer else 0
 r = subprocess.run(args, text=True, capture_output=True)
 assert r.returncode == expected, (r.stdout, r.stderr)
 announcement = r.stdout.splitlines()[0]
 d = pathlib.Path(re.fullmatch(r'ITF directory (.*?) \(seed 42\)', announcement).group(1))
 assert d.resolve().parent == parent and list(d.glob('*.itf.json'))
 if consumer:
  assert r.stdout.splitlines()[-1] == 'consumed ' + str(d.resolve()), r.stdout
 seen.append(str(d)); print(d, flush=True)
assert len(set(seen)) == 2
for name in seen:
 files = list(pathlib.Path(name).glob('*.itf.json'))
 assert files
 for f in files: json.loads(f.read_text())
sys.exit(status)
'''
    # A valid but unwritable managed root must fail instead of using a sibling.
    blocked = output / 'run.2222222222222222'
    blocked.mkdir()
    blocked.chmod(0o500)
    try:
        if not os.access(blocked, os.W_OK):
            before = set(output.glob('traces.*'))
            result = invoke(['quint', 'simulate', 'specs/counter.qnt', 'safe', '1', '2'], {'RAVEN_RUN_DIR': str(blocked)})
            assert result.returncode != 0 and 'cannot create a trace directory' in result.stderr
            assert set(output.glob('traces.*')) == before
    finally:
        blocked.chmod(0o700)
    for form, (status, keep) in product(('plain', 'consumer'), [(0, False), (23, False), (0, True)]):
        before_standalone = set(output.glob('traces.*'))
        result = invoke(['builds', 'run', '--', sys.executable, '-c', program, str(RAVEN), str(status), form], {'RAVEN_KEEP_TEST_SCRATCH': '1' if keep else '0'})
        assert result.returncode == status, result.stderr
        assert set(output.glob('traces.*')) == before_standalone
        dirs = [checkout / line for line in result.stdout.splitlines() if line.startswith('.raven/run.')]
        assert len(dirs) == 2
        assert dirs[0].parent == dirs[1].parent
        assert all(d.exists() == (status != 0 or keep) for d in dirs)
        assert dirs[0].parent.exists() == (status != 0 or keep)
        if status != 0 or keep:
            for d in dirs:
                files = list(d.glob('*.itf.json'))
                assert files
                for f in files:
                    __import__('json').loads(f.read_text())
    standalone = paths(invoke(['quint', 'simulate', 'specs/counter.qnt', 'safe', '1', '2']))
    assert len(standalone) == 1 and (checkout / standalone[0]).is_dir()
    for form in ('plain', 'consumer'):
        kept = invoke(['builds', 'run', '--', sys.executable, '-c', program, str(RAVEN), '0', form], {'RAVEN_QUINT_KEEP_ALL': '1'})
        assert kept.returncode == 0, kept.stderr
        kept_dirs = [checkout / line for line in kept.stdout.splitlines()]
        assert len(kept_dirs) == 2 and all(d.parent == checkout / '.raven' and list(d.glob('*.itf.json')) for d in kept_dirs)
    alias = base / 'alias'
    alias.symlink_to(output, target_is_directory=True)
    linked = output / 'run.1111111111111111'
    linked.symlink_to(sibling, target_is_directory=True)
    unrelated = base / 'run.3333333333333333'
    unrelated.mkdir()
    missing = output / 'run.ffffffffffffffff'
    hints = ['.raven/run.0123456789abcdef', str(unrelated), str(missing), str(alias / sibling.name), str(linked)]
    seen_fallbacks = set()
    for hint in hints:
        before_sibling = set(sibling.iterdir())
        before_unrelated = set(unrelated.iterdir())
        before_fallbacks = set(output.glob('traces.*'))
        result = invoke(['quint', 'simulate', 'specs/counter.qnt', 'safe', '1', '2'], {'RAVEN_RUN_DIR': hint})
        reported = paths(result)
        assert len(reported) == 1 and Path(reported[0]).parent == Path('.raven')
        fallback = checkout / reported[0]
        assert fallback.resolve() not in seen_fallbacks
        assert set(output.glob('traces.*')) == before_fallbacks | {fallback.resolve()}
        seen_fallbacks.add(fallback.resolve())
        assert set(sibling.iterdir()) == before_sibling
        assert set(unrelated.iterdir()) == before_unrelated
        assert not missing.exists()
    assert (sibling / 'sentinel').read_text() == 'safe'
print('managed simulation checks passed')
