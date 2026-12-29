"""Black-box checks for scratch placement, lookup, and identity changes."""
from pathlib import Path
import os
import subprocess
import sys
import tempfile

CLI = Path(__file__).resolve().parents[1] / 'bin/raven'


def run(checkout, env, *args):
    return subprocess.run([CLI, 'builds', *args], cwd=checkout, env=env,
                          text=True, capture_output=True, timeout=60)


def lookup(root):
    fake = root / 'fake'
    fake.write_text('#!' + sys.executable + '\nfrom pathlib import Path\nPath("called").touch()\n')
    fake.chmod(0o700)
    for index, override in enumerate((str(fake), str(root / 'missing'))):
        for interpreter in ('python3.13', 'python3'):
            project = root / f'checkout {index} {interpreter}'
            project.mkdir()
            tools = project / 'tools'
            tools.mkdir()
            (tools / interpreter).symlink_to(sys.executable)
            env = dict(os.environ, HOME=str(project), XDG_CONFIG_HOME=str(project / 'config'),
                       PATH=str(tools), RAVEN_RUN_DIR='stale', RAVEN_KEEP_TEST_SCRATCH='0',
                       RAVEN_BUILD_ROOT=str(root / 'external space'),
                       RAVEN_TOOL_PYTHON3=override, RAVEN_TOOL_PYTHON3_13=override)
            env['RAVEN_TOOL_' + (str(tools / interpreter)).upper().replace('-', '_').replace('.', '_')] = override
            for malformed in (('run',), ('run', str(fake)), ('run', '--'), ('run', '--', '')):
                result = run(project, env, *malformed)
                assert result.returncode == 2 and list(project.iterdir()) == [tools], result
            # Preparing the legacy fixture runs without an interpreter.
            result = run(project, env, 'prepare')
            assert result.returncode == 0 and not (project / 'called').exists(), result
            for program in (interpreter, str(tools / interpreter)):
                check = """
import os, sys, json
from pathlib import Path
cwd, override, tmp, expected = sys.argv[1:]
assert {k:v for k,v in os.environ.items() if k not in ("RAVEN_RUN_DIR", "RAVEN_OUTPUT_DIR")} == json.loads(expected)
assert Path.cwd() == Path(cwd) and os.environ["HOME"] == cwd
assert os.environ.get("TMPDIR", "") == tmp
assert os.environ["RAVEN_TOOL_PYTHON3"] == os.environ["RAVEN_TOOL_PYTHON3_13"] == override
private = Path(os.environ["RAVEN_RUN_DIR"])
assert private.is_absolute() and private.parent.samefile(".raven")
assert Path(os.environ["RAVEN_OUTPUT_DIR"]) == private.parent
assert private.stat().st_mode & 0o077 == 0
assert not list(private.iterdir())
(private / "result").write_text("ok")
print(private)
print("child stderr", file=sys.stderr)
"""
                result = run(project, env, 'run', '--', program, '-c', check,
                             str(project), override, env.get('TMPDIR', ''), __import__('json').dumps({k:v for k,v in env.items() if k not in ("RAVEN_RUN_DIR", "RAVEN_OUTPUT_DIR")}))
                assert result.returncode == 0 and result.stderr == 'child stderr\n', result
                path = Path(result.stdout.strip())
                assert path.parent.samefile(project / '.raven') and not path.exists()
                assert not (project / 'called').exists()


def changed_tree(root):
    for case in ('link', 'retarget', 'parent', 'readonly'):
        project = root / case
        project.mkdir()
        env = dict(os.environ, RAVEN_BUILD_ROOT=str(root / 'external root'), RAVEN_KEEP_TEST_SCRATCH='0')
        prepared = run(project, env, "prepare")
        assert prepared.returncode == 0, prepared
        code = """
from pathlib import Path
import os, sys
case = sys.argv[1]
p = Path(os.environ["RAVEN_RUN_DIR"])
print(p, flush=True)
(p / "kept").write_text("original")
if case == "parent":
    p.parent.rename(p.parent.with_name("detached"))
    p.mkdir(parents=True)
elif case == "retarget":
    Path(".raven").unlink()
    dest = Path.cwd() / "substitute"
    dest.mkdir()
    Path(".raven").symlink_to(dest, target_is_directory=True)
    p = dest / p.name
    p.mkdir()
elif case == "link":
    p.rename(p.with_name("saved"))
    dest = Path.cwd() / "substitute"
    dest.mkdir()
    p.symlink_to(dest, target_is_directory=True)
elif case == "readonly":
    p.chmod(0o500)
    sys.exit(0)
(p / "kept").write_text("foreign")
"""
        result = run(project, env, 'run', '--', sys.executable, '-c', code, case)
        p = Path(result.stdout.strip())
        assert p.is_absolute(), result
        if case == 'readonly' and os.geteuid() == 0:
            continue
        if case == 'readonly':
            p.chmod(0o700)
        assert result.returncode != 0 and str(p) in result.stderr, result
        original = p
        if case == 'link':
            original = p.with_name('saved')
        if case == 'parent':
            original = p.parent.with_name('detached') / p.name
        assert (original / 'kept').read_text() == 'original'
        if case != 'readonly':
            assert (project / '.raven' / p.name / 'kept').read_text() == 'foreign'


if __name__ == '__main__':
    with tempfile.TemporaryDirectory(dir=CLI.parents[1] / '.raven', prefix='child runs ') as tmp:
        base = Path(tmp).resolve()
        lookup(base)
        changed_tree(base)
    print('Private command lookup, placement and cleanup failure checks passed')
