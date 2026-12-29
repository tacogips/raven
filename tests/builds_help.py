"""Help and usage errors are pure; a literal --help after -- belongs to the child."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RAVEN = ROOT / 'bin' / 'raven'


def snapshot(top):
    return sorted((str(p.relative_to(top)), p.read_bytes() if p.is_file() else None)
                  for p in top.rglob('*'))


with tempfile.TemporaryDirectory(prefix='builds help ', dir=ROOT / '.raven') as tmp:
    base = Path(tmp).resolve()
    cwd = base / 'empty cwd'
    cwd.mkdir()
    (cwd / '.hidden').write_text('keep')
    (base / 'config').mkdir()
    (base / 'config' / 'raven.toml').write_text('this is [not valid toml')
    (base / 'home').mkdir()
    bare = {'HOME': str(base / 'home'), 'XDG_CONFIG_HOME': str(base / 'config'),
            'RAVEN_BUILD_ROOT': str(base / 'output'), 'PATH': str(base / 'no tools'),
            'TMPDIR': str(base)}
    marker = base / 'marker ran'

    def raw(*args):
        return subprocess.run([str(RAVEN), *args], cwd=cwd, env=bare, text=True, capture_output=True)

    before = snapshot(base)
    help_flag, help_word = raw('builds', '--help'), raw('builds', 'help')
    for r in (help_flag, help_word):
        assert r.returncode == 0 and r.stderr == '' and 'RAVEN_RUN_DIR' in r.stdout, r
    assert help_flag.stdout == help_word.stdout
    assert 'raven builds unlink' in help_flag.stdout and 'raven home --create' in help_flag.stdout
    root = raw('--help')
    assert root.returncode == 0 and root.stderr == ''
    for needle in ('raven home [--create]', 'raven builds path', 'raven builds prepare', 'raven builds migrate', 'raven builds run'):
        assert needle in root.stdout, needle
    skill = raw('skill')
    assert skill.returncode == 0 and skill.stdout == (ROOT / 'cli' / 'raven-builds.md').read_text()
    r = raw('builds', 'run', '--help')
    assert r.returncode == 0 and r.stderr == '' and 'PROGRAM' in r.stdout, r
    touch = [sys.executable, '-c', 'import pathlib,sys; pathlib.Path(sys.argv[1]).touch()', str(marker)]
    for args in [('builds',), ('builds', 'bogus'), ('builds', '--bogus'), ('builds', 'path', 'x'),
                 ('builds', '--help', 'x'), ('builds', 'run'), ('builds', 'run', '--bogus'),
                 ('builds', 'run', '--help', '--', *touch), ('builds', 'run', '--help', 'x')]:
        r = raw(*args)
        assert r.returncode == 2 and r.stdout == '' and r.stderr.startswith('raven: expected'), (args, r)
        assert 'Python' not in r.stderr and not marker.exists()
    assert snapshot(base) == before
    assert not (cwd / '.raven').exists() and not (base / 'output').exists()

    work = base / 'run cwd'
    work.mkdir()
    env = {k: v for k, v in os.environ.items() if not k.startswith('RAVEN_')}
    env.update(HOME=str(base / 'home'), XDG_CONFIG_HOME=str(base / 'xdg'), TMPDIR=str(base),
               RAVEN_BUILD_ROOT=str(base / 'placed output'))
    argv = ['--help', '--', 'a b', '', ';']
    code = ("import json,os,sys; print(json.dumps(sys.argv[1:])); "
            "print(os.environ['RAVEN_RUN_DIR'], file=sys.stderr); "
            "sys.exit(int(os.environ.get('WANT', '0')))")

    def run_child():
        return subprocess.run([str(RAVEN), 'builds', 'run', '--', sys.executable, '-c', code, *argv],
                              cwd=work, env=env, text=True, capture_output=True)

    r = run_child()
    assert r.returncode == 0, r
    assert json.loads(r.stdout) == argv
    assert not Path(r.stderr.strip().splitlines()[0]).exists()
    env['WANT'] = '7'
    r = run_child()
    assert r.returncode == 7 and 'Retained' in r.stderr, r
    assert Path(r.stderr.splitlines()[0]).is_dir()
print('builds help checks passed')
