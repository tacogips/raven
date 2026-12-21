"""Integration checks for disposable builds run directories."""
import os
import concurrent.futures
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RAVEN = ROOT / 'bin' / 'raven'
with tempfile.TemporaryDirectory(prefix='builds run ', dir=ROOT / '.raven') as tmp:
    root = Path(tmp)
    checkout = root / 'checkout space'
    checkout.mkdir()
    output = root / 'external space'
    output.mkdir()
    (checkout / '.raven').symlink_to(output, target_is_directory=True)
    neighbor = output / 'neighbor'
    neighbor.write_text('safe')
    env = os.environ.copy()
    env['HOME'] = str(root)
    env['XDG_CONFIG_HOME'] = str(root / 'config')
    env['RAVEN_BUILD_ROOT'] = str(root / 'different policy')
    env['RAVEN_KEEP_TEST_SCRATCH'] = '0'
    def invoke(*args, **kwargs):
        return subprocess.run([str(RAVEN), 'builds', 'run', *args], cwd=checkout,
                              env=env, text=True, capture_output=True, **kwargs)
    before = set(output.iterdir())
    for args in [(), ('--',), ('wrong', 'program'), ('--', '')]:
        assert invoke(*args).returncode == 2
    assert set(output.iterdir()) == before
    # A stale link must not invoke the child when explicit placement disagrees.
    child = checkout / 'unexpected invocation'
    result = invoke('--', sys.executable, '-c', 'from pathlib import Path; import sys; Path(sys.argv[1]).touch()', str(child))
    assert result.returncode == 1 and 'conflicts' in result.stderr and not child.exists(), result
    assert set(output.iterdir()) == before
    del env['RAVEN_BUILD_ROOT']
    program = ("import os,sys,pathlib; p=pathlib.Path(os.environ['RAVEN_RUN_DIR']); "
               "assert p.is_absolute(); assert sys.argv[1:] == ['a b', '', ';']; "
               "assert sys.stdin.read() == 'input'; (p/'nested').mkdir(); "
               "(p/'nested'/'file').write_text('x'); "
               "(p/'link').symlink_to(sys.argv[0]); print(p)")
    sequential = []
    for _ in range(2):
        result = invoke('--', sys.executable, '-c', program, 'a b', '', ';', input='input')
        assert result.returncode == 0, result.stderr
        run_path = Path(result.stdout.strip())
        assert run_path.parent == output.resolve()
        sequential.append(run_path)
        assert not run_path.exists()
    assert len(set(sequential)) == 2
    sentinel = root / 'external sentinel'
    sentinel.mkdir()
    (sentinel / 'data').write_text('safe')
    link_program = "import os,pathlib,sys; (pathlib.Path(os.environ['RAVEN_RUN_DIR'])/'link').symlink_to(sys.argv[1], target_is_directory=True)"
    link_result = invoke('--', sys.executable, '-c', link_program + '; print(os.environ[\"RAVEN_RUN_DIR\"])', str(sentinel))
    assert link_result.returncode == 0 and not Path(link_result.stdout.strip()).exists()
    assert (sentinel / 'data').read_text() == 'safe'
    def parallel(_):
        return invoke('--', sys.executable, '-c', 'import os,time; print(os.environ["RAVEN_RUN_DIR"], flush=True); time.sleep(.2)')
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        results = list(pool.map(parallel, range(4)))
    assert all(r.returncode == 0 for r in results), [r.stderr for r in results]
    assert len({r.stdout.strip() for r in results}) == 4
    assert all(not Path(r.stdout.strip()).exists() for r in results)
    nested = "import os,subprocess,sys; outer=os.environ['RAVEN_RUN_DIR']; open(os.path.join(outer, 'artifact'), 'w').write('outer'); r=subprocess.run([sys.argv[1], 'builds', 'run', '--', sys.executable, '-c', 'import os; print(os.environ[\"RAVEN_RUN_DIR\"])'], capture_output=True, text=True); assert r.returncode == 0, r.stderr; assert r.stdout.strip() != outer; assert open(os.path.join(outer, 'artifact')).read() == 'outer'; assert not os.path.exists(r.stdout.strip()); print(outer)"
    result = invoke('--', sys.executable, '-c', nested, str(RAVEN))
    assert result.returncode == 0, result.stderr
    assert not Path(result.stdout.strip()).exists()
    replace = "import os,pathlib; p=pathlib.Path(os.environ['RAVEN_RUN_DIR']); (p/'artifact').write_text('original'); print(p, flush=True); p.rename(str(p)+'-old'); p.mkdir(); (p/'sentinel').write_text('safe')"
    result = invoke('--', sys.executable, '-c', replace)
    assert result.returncode != 0 and 'could not verify' in result.stderr, result.stderr
    replaced = Path(result.stdout.strip())
    assert str(replaced) in result.stderr
    assert (Path(str(replaced) + '-old') / 'artifact').read_text() == 'original'
    assert (replaced / 'sentinel').read_text() == 'safe'
    assert neighbor.read_text() == 'safe'
    replace_link = "import os,pathlib,sys; p=pathlib.Path(os.environ['RAVEN_RUN_DIR']); p.rename(str(p)+'-old'); p.symlink_to(sys.argv[1], target_is_directory=True)"
    result = invoke('--', sys.executable, '-c', replace_link, str(sentinel))
    assert result.returncode != 0 and 'could not verify' in result.stderr, result.stderr
    assert (sentinel / 'data').read_text() == 'safe'
    result = invoke('--', sys.executable, '-c', "import os,pathlib,sys; p=pathlib.Path(os.environ['RAVEN_RUN_DIR']); (p/'artifact').write_text('failure'); print(p); sys.exit(23)")
    assert result.returncode == 23 and 'Retained' in result.stderr
    retained = Path(result.stdout.strip())
    assert str(retained) in result.stderr and (retained/'artifact').read_text() == 'failure'
    result = invoke('--', sys.executable, '-c', "import os,pathlib,signal; p=pathlib.Path(os.environ['RAVEN_RUN_DIR']); (p/'artifact').write_text('signal'); print(p, flush=True); os.kill(os.getpid(), signal.SIGTERM)")
    assert result.returncode == 143
    retained = Path(result.stdout.strip())
    assert str(retained) in result.stderr and (retained/'artifact').read_text() == 'signal'
    env['RAVEN_KEEP_TEST_SCRATCH'] = '1'
    result = invoke('--', sys.executable, '-c', "import os,pathlib; p=pathlib.Path(os.environ['RAVEN_RUN_DIR']); (p/'artifact').write_text('keep'); print(p)")
    assert result.returncode == 0 and 'Retained' in result.stderr
    retained = Path(result.stdout.strip())
    assert str(retained) in result.stderr and (retained/'artifact').read_text() == 'keep'
print('builds run integration checks passed')

import runpy
runpy.run_path(str(ROOT / 'tests' / 'builds_run_edges.py'), run_name='__main__')
runpy.run_path(str(ROOT / 'tests' / 'builds_help.py'), run_name='__main__')

# Prepared managed slots must not materialize a dangling alias target.
with tempfile.TemporaryDirectory(prefix='placement aliases ', dir=ROOT / '.raven') as tmp:
    base = Path(tmp).resolve()
    for slot in ('.raven', '_apalache-out'):
        for command in ('install', 'self-link'):
            project = base / (slot.lstrip('._') + command)
            project.mkdir()
            env = {k: v for k, v in os.environ.items() if not k.startswith('RAVEN_')}
            env.update(HOME=str(base), XDG_CONFIG_HOME=str(base / 'config'), TMPDIR=str(base),
                       RAVEN_BUILD_ROOT=str(base / 'output'))
            prepared = subprocess.run([str(RAVEN), 'builds', 'prepare'], cwd=project, env=env, capture_output=True, text=True)
            assert prepared.returncode == 0, prepared.stderr
            alias = project / 'alias'
            alias.symlink_to(slot + '/missing')
            links = {name: os.readlink(project / name) for name in ('.raven', '_apalache-out', 'alias')}
            sentinel = (project / '.raven' / 'sentinel')
            sentinel.write_text('safe')
            for stale in (False, True):
                current = env.copy()
                if stale:
                    current['RAVEN_BUILD_ROOT'] = str(base / 'other-output')
                result = subprocess.run([str(RAVEN), command, 'alias'], cwd=project, env=current, capture_output=True, text=True)
                assert result.returncode == 1 and ('output setup failed' if stale else 'cannot create') in result.stderr, result.stderr
                assert {name: os.readlink(project / name) for name in links} == links
                assert sentinel.read_text() == 'safe' and not (project / slot / 'missing').exists()
                assert not (base / 'other-output').exists()

# A case-equivalent regular file must remain intact on insensitive volumes.
with tempfile.TemporaryDirectory(prefix='placement case ', dir=ROOT / '.raven') as tmp:
    base = Path(tmp).resolve()
    probe = base / 'CaseProbe'
    probe.write_text('x')
    insensitive = (base / 'caseprobe').exists()
    if insensitive:
        for slot in ('.raven', '_apalache-out'):
            for command in ('install', 'self-link'):
                for operand in (slot, slot.upper()):
                    project = base / str(len(list(base.iterdir())))
                    project.mkdir()
                    occupied = project / slot.upper()
                    occupied.write_text('sentinel')
                    env = {k: v for k, v in os.environ.items() if not k.startswith('RAVEN_')}
                    output = base / (project.name + '-output')
                    env.update(HOME=str(base), XDG_CONFIG_HOME=str(base / 'config'), TMPDIR=str(base), RAVEN_BUILD_ROOT=str(output))
                    result = subprocess.run([str(RAVEN), command, operand + '/child'], cwd=project, env=env, text=True, capture_output=True)
                    assert result.returncode == 1 and 'output setup failed' in result.stderr, result.stderr
                    assert occupied.read_text() == 'sentinel' and not output.exists()
                    peer = '_apalache-out' if slot == '.raven' else '.raven'
                    assert not os.path.lexists(project / peer)
    else:
        print('case-insensitive placement checks skipped: case-sensitive filesystem')
