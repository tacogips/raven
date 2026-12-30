"""Native agreement checks for the IR argument grammar."""
import os
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parent.parent
cli = root / "bin/raven"
worker = root / ".raven/raven-ir"
subprocess.run([str(cli), "ir", "build-worker"], cwd=root, check=True)
env = os.environ.copy()
env["RAVEN_IR_NO_ODIN_CHECK"] = "1"
cases = [
    ["dump"], ["dump", "a", "b"], ["check-quint", "a"],
    ["quint-vectors", "a"], ["check", "--count", "0", "a"],
    ["check", "--seed", "x", "a"], ["check", "--quint-bound", "--fragment=2", "a"],
    ["check", "--native", "p", "--native-import", "bad!", "a"],
    ["check", "--unknown", "a"],
    ["check-lean", "a", "b", "c"], ["lean-vectors", "a"],
    ["quint-vectors", "a", "-o", "out", "--native", "p"],
    ["quint-vectors", "a", "-o", "out", "--native", "p", "--native-import", "bad!"],
    ["check", "--quint-bound", "p=0", "a"], ["check", "--count", "100001", "a"],
    ["check", "--seed", "-1", "a"],
]
for case in cases:
    for prefix in ([str(cli), "ir"], [str(worker)]):
        result = subprocess.run([*prefix, *case], cwd=root, env=env, capture_output=True)
        assert result.returncode == 2, (prefix, case, result.returncode, result.stderr)
print("IR argument rejection agreement passed")

for prefix, fragment_message in (([str(cli), 'ir'], b'unknown fragment'),
                                 ([str(worker)], b'unknown option')):
    bound = subprocess.run([*prefix, 'check', '--quint-bound', '--fragment=2', 'a'],
                           cwd=root, env=env, capture_output=True)
    assert bound.returncode == 2 and b'--quint-bound needs PROC=K' in bound.stderr
    fragment = subprocess.run([*prefix, 'check', '--fragment=2', 'a'],
                              cwd=root, env=env, capture_output=True)
    assert fragment.returncode == 2 and fragment_message in fragment.stderr

# Usage errors must be rejected before creating a worker or managed scratch.
with tempfile.TemporaryDirectory(dir=root / '.raven') as empty:
    for case in cases:
        result = subprocess.run([str(cli), 'ir', *case], cwd=empty, env=env,
                                capture_output=True)
        assert result.returncode == 2, (case, result.returncode, result.stderr)
        assert not list(Path(empty).iterdir()), (case, list(Path(empty).iterdir()))

# Compare successful direct worker and CLI executions on an advanced package.
source = 'tests/parity_native/packages/01_fixed_arrays'
for options in (["--fragment=advanced"],
                ["--fragment=core", "--fragment=advanced", "--checked"]):
    results = [subprocess.run([*prefix, "check", *options, source], cwd=root,
                              env=env, capture_output=True)
               for prefix in ([str(cli), "ir"], [str(worker)])]
    assert all(r.returncode == 0 for r in results), [(r.returncode, r.stderr) for r in results]
    assert results[0].stdout == results[1].stdout
# The last fragment setting must take effect in both processes.
for prefix in ([str(cli), "ir"], [str(worker)]):
    result = subprocess.run([*prefix, "check", "--fragment=advanced", "--fragment=core", source],
                            cwd=root, env=env, capture_output=True)
    assert result.returncode == 1, (prefix, result.returncode, result.stderr)
print("IR valid options and fragment ordering passed")

# Exercise the native vector writers and non-default numeric options through both
# entry points. Compare the actual generated artifacts, not just exit codes.
with tempfile.TemporaryDirectory(dir=root / '.raven') as directory:
    artifacts = []
    for index, prefix in enumerate(([str(cli), 'ir'], [str(worker)])):
        base = Path(directory) / str(index)
        output = str(base) + '.qnt'
        result = subprocess.run([*prefix, 'quint-vectors', '--fragment=advanced',
                                 '--seed', '3', '--count', '2', '--native', str(base),
                                 '--native-import', 'raven:packages/01_fixed_arrays',
                                 source, '-o', output], cwd=root, env=env, capture_output=True)
        assert result.returncode == 0, (prefix, result.returncode, result.stderr)
        artifacts.append([Path(str(base) + suffix).read_bytes()
                          for suffix in ('.qnt', '.odin', '.expected')])
    assert artifacts[0] == artifacts[1]
    vectors, _, expected = artifacts[0]
    # Two requested samples plus one boundary case for each of three procedures.
    for procedure in (b'grid_get', b'grid_add_cell', b'grid_zero'):
        assert vectors.count(b'    ' + procedure + b'(') + vectors.count(
            b'    and ' + procedure + b'(') == 3
    # The first edge case reads cell [1][2] of the fixed array.
    assert expected.splitlines()[0] == b'0 R:256'
    assert b'grid_get({ cells: [[0, 3, 32767], [3, 32767, 256]], totals: [2147483647, 256] }, 1, 2)' in vectors
print('IR native vector agreement passed')

# An i32 has 15 distinct edge values. Sample 31 exercises the RNG after two
# passes through the edge pool.
with tempfile.TemporaryDirectory(dir=root / '.raven') as directory:
    identity = Path(directory) / 'identity.odin'
    identity.write_text('package probe\nidentity :: proc(x: i32) -> i32 { return x }\n')
    vectors = []
    for seed in ('3', '3', '4'):
        output = Path(directory) / 'vectors.qnt'
        result = subprocess.run([str(cli), 'ir', 'quint-vectors', str(identity),
                                 '--seed', seed, '--count', '31', '-o', str(output)],
                                cwd=root, env=env, capture_output=True)
        assert result.returncode == 0, (result.returncode, result.stderr)
        samples = [line for line in output.read_bytes().splitlines() if b'identity(' in line]
        assert len(samples) == 31, samples
        vectors.append(samples)
    assert vectors[0] == vectors[1]
    assert vectors[0][:30] == vectors[2][:30]
    assert vectors[0][30] != vectors[2][30], (vectors[0][30], vectors[2][30])
print('IR vector RNG samples repeat and vary with the seed')

# The real compiler must receive only the source operand and the last fragment's
# collection flags, even with option values and the comparison file interleaved.
with tempfile.TemporaryDirectory(dir=root / '.raven') as directory:
    output = str(Path(directory) / 'comparison.qnt')
    source = 'tests/parity_native/packages/02_slices'
    compiler_env = env.copy()
    for key in ('RAVEN_IR_NO_ODIN_CHECK', 'RAVEN_ODIN_FLAGS', 'RAVEN_SPEC_ROOT'):
        compiler_env.pop(key, None)
    common = ['--module', 'Slices', source, '--quint-bound', 'slice_sum=16',
              '--quint-bound', 'slice_clamp_mut=16']
    result = subprocess.run([str(cli), 'ir', 'extract-quint', '--fragment=core',
                             *common, '--fragment=advanced', '-o', output],
                            cwd=root, env=compiler_env, capture_output=True)
    assert result.returncode == 0, (result.returncode, result.stderr)
    for fragments, expected in ((['--fragment=core', '--fragment=advanced'], 0),
                                (['--fragment=advanced', '--fragment=core'], 1)):
        result = subprocess.run([str(cli), 'ir', 'check-quint', fragments[0],
                                 *common, fragments[1], output], cwd=root,
                                env=compiler_env, capture_output=True)
        assert result.returncode == expected, (result.returncode, result.stderr)
        if expected == 1:
            assert b"Unknown library collection" in result.stderr, result.stderr

# Only the documented literal 1 disables the real compiler gate.
with tempfile.TemporaryDirectory(dir=root / '.raven') as directory:
    gate_env = os.environ.copy()
    for key in list(gate_env):
        if key.startswith('RAVEN_TOOL_') or key in ('RAVEN_ODIN_FLAGS', 'RAVEN_IR_NO_ODIN_CHECK'):
            gate_env.pop(key, None)
    gate_env['RAVEN_SPEC_ROOT'] = directory
    source = 'tests/parity_native/packages/02_slices'
    compiler = subprocess.run(['odin', 'check', source, '-no-entry-point',
                               '-collection:raven=' + directory,
                               '-custom-attribute:raven_checked,raven_wrap'],
                              cwd=root, env=gate_env, capture_output=True)
    assert compiler.returncode != 0 and b'raven:spec' in compiler.stderr
    for value in (None, '0', '1'):
        current = gate_env.copy()
        if value is not None:
            current['RAVEN_IR_NO_ODIN_CHECK'] = value
        result = subprocess.run([str(cli), 'ir', 'check', '--fragment=advanced', source],
                                cwd=root, env=current, capture_output=True)
        if value == '1':
            assert result.returncode == 0 and b'ok' in result.stdout, (result.returncode, result.stderr)
        else:
            assert result.returncode == compiler.returncode and not result.stdout, (result.returncode, result.stderr)
            assert b'raven:spec' in result.stderr, result.stderr

# A fresh worker can be read under a conflicting placement, but writers and bad
# invocations must leave both the worker and placement untouched.
with tempfile.TemporaryDirectory(dir=root / '.raven') as directory:
    conflict_env = env.copy()
    conflict_env['RAVEN_BUILD_ROOT'] = str(Path(directory) / 'different-policy')
    before = (worker.read_bytes(), (root / '.raven/raven-ir.stamp').read_bytes(),
              os.readlink(root / '.raven') if (root / '.raven').is_symlink() else None)
    source = 'tests/parity_native/packages/01_fixed_arrays'
    for command in ('check', 'dump', 'extract-quint', 'extract-lean'):
        read = subprocess.run([str(cli), 'ir', command, '--fragment=advanced', source],
                              cwd=root, env=conflict_env, capture_output=True)
        assert read.returncode == 0, (read.returncode, read.stderr)
    output = Path(directory) / 'blocked'
    native = ['--native', '.raven/blocked-native', '--native-import', 'raven:packages/01_fixed_arrays']
    for command in ('extract-quint', 'extract-lean', 'quint-vectors', 'lean-vectors'):
        options = native if command.endswith('-vectors') else []
        write = subprocess.run([str(cli), 'ir', command, '--fragment=advanced',
                                source, '-o', str(output), *options], cwd=root, env=conflict_env,
                               capture_output=True)
        assert write.returncode == 1 and b'output setup failed' in write.stderr, (command, write.returncode, write.stderr)
        assert not output.exists()
        assert not list((root / '.raven').glob('blocked-native.*'))
    bad = subprocess.run([str(cli), 'ir', 'check', '--quint-bound', '--fragment=2', source],
                         cwd=root, env=conflict_env, capture_output=True)
    assert bad.returncode == 2 and b'--quint-bound needs PROC=K' in bad.stderr
    after = (worker.read_bytes(), (root / '.raven/raven-ir.stamp').read_bytes(),
             os.readlink(root / '.raven') if (root / '.raven').is_symlink() else None)
    assert before == after
print('IR compiler and placement regressions passed')
