"""Full-image SHA-256, one-core demosaic against multi-core. Hashes run in two processes at once; timing runs alone."""
import os, subprocess
from concurrent.futures import ThreadPoolExecutor
from photos import photos
env = dict(os.environ, MallocLargeCache='0')
ours = photos('raw')
ab = photos('brackets')
other = photos('cameras')
files = ours[::25] + ab[::20] + other[:: max(1, len(other) // 8)]
def run(b, f, runs):
    p = subprocess.run(['./out/rawhash-' + b] + f, capture_output=True, text=True, env=dict(env, RUNS=str(runs)), timeout=110)
    assert p.returncode == 0, (b, p.returncode, p.stdout[-200:], p.stderr[-300:])
    return [l.rsplit(' ', 4) for l in p.stdout.splitlines()]
with ThreadPoolExecutor(2) as ex:
    a, b = ex.map(lambda v: run(v, files, 1), ('serial', 'parallel'))
assert len(a) == len(b) == len(files)
bad = [x[0] for x, y in zip(a, b) if x[3] != y[3]]
print(f'{len(files)} RAW files, sizes {sorted({x[1] for x in a})}, flips {sorted({x[2] for x in a})}: {len(bad)} different', bad)
t = [ours[len(ours) // 2], other[0], ab[0]]
for x, y in zip(run('serial', t, 3), run('parallel', t, 3)):
    print(f'  dcraw_process {x[0]} {x[1]}: {x[4]} ms -> {y[4]} ms')
raise SystemExit(bool(bad))
