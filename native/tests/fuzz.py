"""Damaged files must never crash the app: they are decoded inside it. Cuts and flips bytes of small real files and converts them in a process of its own.
Usage: fuzz.py [seconds] [seed]"""
import os, random, shutil, subprocess, sys, tempfile, time
from concurrent.futures import ThreadPoolExecutor
from photos import ROOT, photos
APP = ROOT + '/native/out/Lucent 2.app/Contents/MacOS/Lucent 2'
seconds, seed = float(sys.argv[1]) if len(sys.argv) > 1 else 45, int(sys.argv[2]) if len(sys.argv) > 2 else int(time.time())
rng = random.Random(seed)
env = dict(os.environ, MallocLargeCache='0', MallocScribble='1', MallocGuardEdges='1')
with tempfile.TemporaryDirectory() as t:
    small = t + '/s.jpg'
    subprocess.run(['sips', '-Z', '400', photos('jpeg')[0], '--out', small], capture_output=True, check=True)
    seeds = [small]
    for f in ('png', 'heic', 'tiff', 'jp2', 'psd', 'tga', 'bmp', 'gif', 'pbm', 'openexr', 'dds', 'avif', 'ico'):
        p = f'{t}/s.{f}'
        if subprocess.run(['sips', '-s', 'format', f, small, '--out', p], capture_output=True).returncode == 0 and os.path.exists(p): seeds.append(p)
    for e in ('exr', 'jxl', 'qoi', 'hdr', 'tga', 'bmp'):
        p = f'{t}/c.{e}'; subprocess.run([APP, '--convert-to', p, small], capture_output=True, env=env, timeout=30)
        if os.path.exists(p): seeds.append(p)
    raw = photos('raw')[0]
    seeds += [raw] + [f for f in photos('formats') if f.endswith('.avif')][:1]
    data = {s: open(s, 'rb').read() for s in seeds}
    crashes, hangs, runs, readable = [], [], 0, 0
    # Two that threw past every handler: a size no memory can hold, a colour profile whose first piece has number 0.
    open(t + '/huge.pfm', 'wb').write(b'PF\n2147483647 2147483647\n-1.0\nxxxx')
    open(t + '/icc.jpg', 'wb').write(data[small][:2] + b'\xff\xe2\x00\x18ICC_PROFILE\0\0\1\1\2\3\4\5\6\7\x08' + data[small][2:])
    for f in ('huge.pfm', 'icc.jpg'):
        code = subprocess.run([APP, '--convert-to', t + '/o.png', f'{t}/{f}'], capture_output=True, env=env, timeout=25).returncode
        if code < 0: crashes.append((code, f))
    def one(i):
        s = rng.choice(seeds) if i % 12 else raw
        b = bytearray(data[s]); kind = rng.randrange(4); head = min(len(b), 4096)
        if kind == 0: b = b[:rng.randrange(1, len(b))]
        elif kind == 1:
            for _ in range(rng.randrange(1, 20)): b[rng.randrange(head)] = rng.randrange(256)
        elif kind == 2:
            for _ in range(rng.randrange(1, 60)): b[rng.randrange(len(b))] = rng.randrange(256)
        else:
            k = rng.randrange(max(1, head - 4)); b[k:k + 4] = rng.choice([b'\xff\xff\xff\xff', b'\x7f\xff\xff\xff', b'\0\0\0\0', b'\0\0\0\x80'])
        p = f'{t}/f{i}{os.path.splitext(s)[1]}'; open(p, 'wb').write(b)
        try: r = subprocess.run(['nice', '-n', '10', APP, '--convert-to', f'{t}/o{i}.png', p], capture_output=True, env=env, timeout=25); code = r.returncode
        except subprocess.TimeoutExpired: code = 'hang'
        ok = os.path.exists(f'{t}/o{i}.png')
        if ok: os.remove(f'{t}/o{i}.png')
        if code == 'hang' or code < 0:
            keep = f'{ROOT}/native/out/fuzz-{seed}-{i}{os.path.splitext(s)[1]}'; shutil.move(p, keep); return code, keep, ok
        os.remove(p); return code, None, ok
    end = time.time() + seconds; i = 0
    with ThreadPoolExecutor(2) as ex:
        while time.time() < end:
            for code, keep, ok in ex.map(one, range(i, i + 8)):
                runs += 1; readable += ok
                if code == 'hang': hangs.append(keep)
                elif code < 0: crashes.append((code, keep))
            i += 8
print(f'{len(seeds)} seed files ({", ".join(sorted({os.path.splitext(s)[1][1:] for s in seeds}))}), {runs} damaged files, {readable} still readable, {len(crashes)} crashes, {len(hangs)} hangs, seed {seed}')
for c in crashes[:12]: print('  crash', c)
for h in hangs[:6]: print('  hang', h)
sys.exit(bool(crashes or hangs))
