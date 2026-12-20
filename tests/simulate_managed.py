"""Exercise real simulations inside and outside private builds runs."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RAVEN = ROOT / 'bin/raven'
with tempfile.TemporaryDirectory(prefix='simulate ', dir=os.environ.get('TMPDIR')) as tmp:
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
    program = '''import json, os, pathlib, re, subprocess, sys
p = pathlib.Path(os.environ['RAVEN_RUN_DIR'])
seen = []
for _ in range(2):
 r = subprocess.run([sys.argv[1], 'quint', 'simulate', 'specs/counter.qnt', 'safe', '1', '2'], text=True, capture_output=True)
 assert r.returncode == 0, r.stderr
 d = pathlib.Path(re.search(r'ITF directory (.*?) \\(seed ', r.stdout).group(1))
 assert d.resolve().parent == p and list(d.glob('*.itf.json'))
 seen.append(str(d)); print(d, flush=True)
assert len(set(seen)) == 2
for name in seen:
 files = list(pathlib.Path(name).glob('*.itf.json'))
 assert files
 for f in files: json.loads(f.read_text())
sys.exit(int(sys.argv[2]))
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
    for status, keep in [(0, False), (23, False), (0, True)]:
        before_standalone = set(output.glob('traces.*'))
        result = invoke(['builds', 'run', '--', sys.executable, '-c', program, str(RAVEN), str(status)], {'RAVEN_KEEP_TEST_SCRATCH': '1' if keep else '0'})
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
    keep_program = r'''import pathlib, re, subprocess, sys
seen = []
for _ in range(2):
 r = subprocess.run([sys.argv[1], 'quint', 'simulate', 'specs/counter.qnt', 'safe', '1', '2'], text=True, capture_output=True)
 assert r.returncode == 0, r.stderr
 d = pathlib.Path(re.search(r'ITF directory (.*?) \(seed ', r.stdout).group(1))
 assert d.parent == pathlib.Path('.raven') and list(d.glob('*.itf.json'))
 seen.append(d)
assert len(set(seen)) == 2
for d in seen:
 assert list(d.glob('*.itf.json'))
 print(d)
'''
    kept = invoke(['builds', 'run', '--', sys.executable, '-c', keep_program, str(RAVEN)], {'RAVEN_QUINT_KEEP_ALL': '1'})
    assert kept.returncode == 0, kept.stderr
    kept_dirs = [checkout / line for line in kept.stdout.splitlines()]
    assert len(kept_dirs) == 2 and all(list(d.glob('*.itf.json')) for d in kept_dirs)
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
