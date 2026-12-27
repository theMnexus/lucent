"""Runs the load-impact policies one after the other (they measure timing, so never at the same time)."""
import os, subprocess
from photos import photos
f = photos('raw')
e = dict(os.environ, MallocLargeCache='0')
for p, b, n in (('idle', 'load-impact', 1), ('old', 'load-impact-serial', 24), ('wide', 'load-impact', 24), ('gentle', 'load-impact', 24), ('quiet', 'load-impact-serial', 5), ('idle', 'load-impact', 1)):
    try: r = subprocess.run(['./out/' + b, p] + f[:n], capture_output=True, text=True, env=e, timeout=25); print(r.stdout.strip().replace(' | ', '\n    '), r.stderr[-200:], '' if r.returncode == 0 else f'exit {r.returncode}')
    except subprocess.TimeoutExpired: print(p, 'TIMEOUT')
