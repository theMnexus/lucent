"""--convert-to: the output of the native app must be byte-identical to the installed Lucent's, with one exception, see SHIFTED. No window: conversion ends before any window exists."""
import filecmp, os, shutil, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
from photos import ROOT, photos
# LUCENT_OLD: the old app, if ../build no longer holds it.
OLD, NEW = os.environ.get('LUCENT_OLD', ROOT + '/build/Lucent.app') + '/Contents/MacOS/Lucent', ROOT + '/native/out/Lucent 2.app/Contents/MacOS/Lucent 2'
icons = photos('icons')
files = photos('raw')[:1] + photos('cameras')[:2] + photos('formats')[:4] + photos('jpeg')[:1] + icons[:1]
# The crop of this DNG starts at 4, 4. The old app counts that twice and writes the picture shifted by 4 pixels; checked against the file's
# DefaultCropOrigin and against the picture macOS makes of it (27 December 2026).
SHIFTED = 'DJI-FC9287'
part = int(sys.argv[1]) if len(sys.argv) > 1 else None
env = dict(os.environ, MallocLargeCache='0')
def convert(exe, out, args): return subprocess.run([exe, '--convert-to', out + '/{file}' + args[0]] + args[1] + args[2], capture_output=True, text=True, env=env, timeout=100)
with tempfile.TemporaryDirectory() as t:
    a, b = t + '/old', t + '/new'; os.mkdir(a); os.mkdir(b); small = t + '/small'; os.mkdir(small)
    for i in range(11): shutil.copy(icons[i % len(icons)], f'{small}/p{i}.png')
    open(small + '/notes.txt', 'w').write('not an image')
    jobs = [('.exr', [], files), ('.png', ['-e', '1.3', '-g', '2.4'], files[1:]), ('.jpg', ['-t', 'FC'], files[-3:]), ('.jxl', ['--bg', '#336699'], files[-2:]), ('.bmp', ['-t', 'PN', '-o', '0.1'], files[-2:]), ('.qoi', [], files[-2:]), ('.tga', [], files[-2:]), ('.hdr', [], files[-2:])]
    ran = [j for i, j in enumerate(jobs) if part is None or (i == 0) == (part == 0)]
    for j in ran:
        for exe, out in ((OLD, a), (NEW, b)):
            p = convert(exe, out, j)
            assert p.returncode == 0, (exe, j[0], p.returncode, p.stderr[-400:], p.stdout[-400:])
    if part != 0: # a folder with other files in it, numbered names, more files than one batch
        for exe, out in ((OLD, a), (NEW, b)):
            p = subprocess.run([exe, '--convert-to', out + '/n{idx:03}_{file}.qoi', small, files[-1]], capture_output=True, text=True, env=env, timeout=100); assert p.returncode == 0, p.stderr[-300:]
    names = sorted(os.listdir(a)); assert names and names == sorted(os.listdir(b)), (names, os.listdir(b))
    bad = [n for n in names if not filecmp.cmp(a + '/' + n, b + '/' + n, shallow=False)]
    known = [n for n in bad if SHIFTED in n]; bad = [n for n in bad if n not in known]
    print(f'{len(names)} converted files from {len(files)} inputs: {len(bad)} differ', bad, f'and {len(known)} where the old app shifts the picture')
if part != 0:
    for args in (['--help'], ['--version'], ['--nonsense'], ['--new', '--no-new'], ['--gainmap-headroom', 'abc', '--convert-to', 'x.png', files[-1]]):
        o, n = (subprocess.run([e] + args, capture_output=True, text=True, env=env, timeout=20, stdin=subprocess.DEVNULL) for e in (OLD, NEW))
        ok = o.returncode == n.returncode; bad += [] if ok else [args]
        print(' ', ' '.join(args[:2]), 'exit', o.returncode, n.returncode, 'help lines', len(o.stdout.splitlines()), len(n.stdout.splitlines()))
sys.exit(bool(bad))
