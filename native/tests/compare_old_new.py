"""Old Lucent and native Lucent open the same files, one after the other, next to a process that behaves like another app drawing at 120 Hz."""
import os, re, signal, subprocess, sys, time
from photos import ROOT, photos
N = ROOT + '/'
n = int(sys.argv[1]) if len(sys.argv) > 1 else 60
files = photos('raw')[:n]
env = dict(os.environ, MallocLargeCache='0', OPEN_ONLY='1')
def run(name, exe):
    c = subprocess.Popen([N + 'native/out/load-impact', 'neighbour'], stdout=subprocess.PIPE, text=True); time.sleep(0.3)
    p = subprocess.run(['/usr/bin/time', '-l', exe] + files, capture_output=True, text=True, env=env, timeout=80) if exe else time.sleep(4)
    c.send_signal(signal.SIGTERM); neighbour = c.communicate(timeout=5)[0].strip()
    if exe:
        line = [l for l in p.stdout.splitlines() if 'first image' in l]; t = re.search(r'([\d.]+) real\s+([\d.]+) user\s+([\d.]+) sys', p.stderr); m = re.search(r'(\d+)\s+peak memory footprint', p.stderr)
        print(f'{name}: {line[0][line[0].index("open"):] if line else p.stderr[-300:]}\n    CPU {float(t[2]) + float(t[3]):.1f} s, peak memory {int(m[1]) / 1e9:.1f} GB')
    print(f'    {name} | {neighbour}')
run('nothing open', None)
for _ in range(2):
    run('old', N + 'bench/old-frames'); run('native', N + 'native/out/open-bench')
