#!/usr/bin/env python3
"""Builds the native Lucent. Everything it writes goes to native/out. It never touches ../build.

  build.py core          C++ core and bridge -> out/liblucentcore.a
  build.py app           core + Swift app    -> out/Lucent 2.app
  build.py install       app, then replaces /Applications/Lucent 2.app (refuses while it is running). --built: takes out/Lucent 2.app as it is
  build.py test NAME     tests/NAME.{mm,cpp,swift} linked with the core (and app sources except main.swift for .swift) -> out/NAME
"""
import os, re, shlex, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

N = Path(__file__).resolve().parent
R = N.parent
OUT = N / 'out'
OBJ = OUT / 'obj'
OLD = R / 'build'
def made(file): # as written by cmake, with this folder in place of the one ../build was made in
    return (OLD / file).read_text().replace(re.search(r'^CMAKE_HOME_DIRECTORY:INTERNAL=(.*)$', (OLD / 'CMakeCache.txt').read_text(), re.M)[1], str(R))
# ponytail: third-party libraries and unchanged core objects come from the finished build of the installed app. `--from-source` compiles
# the tev sources again; the third-party .a files still come from ../build.
UI = {'HelpWindow', 'ImageButton', 'ImageCanvas', 'ImageInfoPanel', 'ImageInfoWindow', 'ImageViewer', 'ImageViewerMemory', 'MultiGraph',
      'UberShader', 'ErrorDialog', 'MacGlass', 'WaylandClipboard', 'main', 'ThreadPool', 'HeifImageLoader', 'PngImageLoader', 'EmptyImageLoader', 'Image', 'Ipc'}
JOBS = int(os.environ.get('JOBS', '2'))
NAME = 'Lucent 2'
SAN = os.environ.get('SANITIZE') # address or thread; in a copy of this folder, with `core --from-source` first

def flags():
    text = made('CMakeFiles/tev.dir/flags.make')
    get = lambda k: shlex.split(re.search(rf'^{k} = (.*)$', text, re.M).group(1))
    keep = [f for f in get('CXX_FLAGS') if not f.startswith('-W')]
    return ([f'-fsanitize={SAN}', '-g'] if SAN else []) + get('CXX_DEFINES') + get('CXX_INCLUDES') + keep + [f'-I{N}/core', '-Wall', '-Wno-unused-parameter', '-Wno-nullability-completeness', '-Wno-objc-protocol-method-implementation', '-mmacosx-version-min=14.0']

def run(cmd):
    p = subprocess.run(['nice', '-n', '10'] + [str(c) for c in cmd], capture_output=True, text=True)
    if p.returncode or p.stderr.strip():
        errs = [l for l in p.stderr.splitlines() if 'reducing alignment' not in l and 'was built for newer' not in l]
        if errs: print('\n'.join(errs[:60]))
    if p.returncode: raise SystemExit(f'FAILED: {Path(str(cmd[-1])).name}')

def compile_one(src, obj):
    dep = obj.with_suffix('.d')
    if obj.exists() and dep.exists():
        deps = [d for d in re.split(r'\s+', dep.read_text().replace('\\\n', ' ').split(':', 1)[1]) if d]
        if all(os.path.exists(d) and os.path.getmtime(d) <= obj.stat().st_mtime for d in deps): return False
    obj.parent.mkdir(parents=True, exist_ok=True)
    run(['c++'] + flags() + (['-fobjc-arc'] if src.suffix == '.mm' else []) + ['-MMD', '-MF', dep, '-c', src, '-o', obj])
    return True

def core(from_source=False):
    jobs = [(s, OBJ / 'core' / (s.name + '.o')) for s in sorted((N / 'core').glob('*.cpp')) + sorted((N / 'core').glob('*.mm'))]
    old = []
    for o in sorted((OLD / 'CMakeFiles/tev.dir/src').rglob('*.o')):
        if o.name.split('.')[0] in UI: continue
        rel = o.relative_to(OLD / 'CMakeFiles/tev.dir')
        src = R / str(rel)[:-2]
        if from_source: jobs.append((src, OBJ / 'tev' / rel)); old.append(OBJ / 'tev' / rel)
        else: old.append(o)
    with ThreadPoolExecutor(JOBS) as ex: list(ex.map(lambda j: compile_one(*j), jobs))
    raw = OBJ / 'ahd_demosaic_parallel.o'
    src = N / 'libraw/ahd_demosaic_parallel.cpp'
    if not raw.exists() or raw.stat().st_mtime < src.stat().st_mtime:
        L = OLD / 'dependencies'
        run(['c++', '-O3', '-DNDEBUG', '-DLIBRAW_NODLL', '-DUSE_JPEG', '-DUSE_JPEG8', '-DUSE_LCMS2', '-DUSE_ZLIB', '-std=gnu++23', '-w', '-mmacosx-version-min=14.0',
             f'-I{R}/dependencies/LibRaw', f'-I{R}/dependencies/Little-CMS/include', f'-I{L}/LibRaw-cmake', f'-I{R}/dependencies/zlib', f'-I{L}/zlib',
             f'-I{R}/dependencies/libjpeg-turbo/src', f'-I{L}/libjpeg-turbo', '-c', src, '-o', raw])
    objs = [o for _, o in jobs if 'obj/core' in str(o)] + old + [raw]
    lib = OUT / 'liblucentcore.a'
    if not lib.exists() or any(o.stat().st_mtime > lib.stat().st_mtime for o in objs) or from_source:
        lib.unlink(missing_ok=True)
        run(['libtool', '-static', '-no_warning_for_no_symbols', '-o', lib] + objs)
    return lib

def heic():
    """HEIC (iPhone photos): the finished build of the old app has libheif without an HEVC decoder. Adds libde265 and the two libheif files that use it."""
    de = OUT / 'de265'
    lib = de / 'libde265/libde265.a'
    if not lib.exists():
        run(['cmake', '-S', R / 'dependencies/libde265', '-B', de, '-DCMAKE_BUILD_TYPE=Release', '-DBUILD_SHARED_LIBS=OFF', '-DENABLE_SDL=OFF', '-DENABLE_DECODER=OFF',
             '-DENABLE_ENCODER=OFF', '-DCMAKE_OSX_DEPLOYMENT_TARGET=14.0', '-DCMAKE_POLICY_VERSION_MINIMUM=3.5'])
        run(['cmake', '--build', de, '--target', 'de265', '-j', str(JOBS)])
    text = made('dependencies/libheif/libheif/CMakeFiles/heif.dir/flags.make')
    get = lambda k: shlex.split(re.search(rf'^{k} = (.*)$', text, re.M).group(1))
    objs = []
    for name in ('plugin_registry.cc', 'plugins/decoder_libde265.cc'):
        obj = OBJ / 'heif' / (Path(name).name + '.o')
        if not obj.exists():
            obj.parent.mkdir(parents=True, exist_ok=True)
            run(['c++'] + get('CXX_DEFINES') + ['-DHAVE_LIBDE265=1'] + get('CXX_INCLUDES') + [f'-I{R}/dependencies/libde265', f'-I{de}', f'-I{de}/libde265', f'-I{R}/dependencies/libheif/libheif'] + [f for f in get('CXX_FLAGS') if not f.startswith('-W')]
                + ['-w', '-mmacosx-version-min=14.0', '-c', R / 'dependencies/libheif/libheif' / name, '-o', obj])
        objs.append(obj)
    return objs + [lib]

def libs():
    link = shlex.split((OLD / 'CMakeFiles/tev.dir/link.txt').read_text())
    rest = link[link.index('-o') + 2:]
    # the parallel demosaic must win over the archive member, so it is also passed as a plain object
    return [OBJ / 'ahd_demosaic_parallel.o'] + heic() + [str(OLD / a) if a.endswith('.a') else a for a in rest]

def swift(out, sources, extra=()):
    run(['swiftc', '-O', '-swift-version', '5', '-target', 'arm64-apple-macosx14.0', '-module-name', 'LucentNative', '-import-objc-header', N / 'core/LucentCore.h', '-j', str(JOBS)]
        + ([f'-sanitize={SAN}', '-g'] if SAN else []) + list(extra) + list(sources) + [OUT / 'liblucentcore.a'] + libs() + ['-Xlinker', '-ObjC', '-lc++', '-framework', 'Metal', '-framework', 'MetalKit', '-framework', 'Cocoa', '-o', out])

def app():
    core()
    exe = OUT / 'lucent2'
    swift(exe, sorted((N / 'app').glob('*.swift')))
    b = OUT / f'{NAME}.app/Contents'
    (b / 'MacOS').mkdir(parents=True, exist_ok=True); (b / 'Resources').mkdir(exist_ok=True)
    subprocess.run(['cp', exe, b / 'MacOS' / NAME], check=True)
    subprocess.run(['cp', N / 'app/Info.plist', b / 'Info.plist'], check=True)
    subprocess.run(['cp', N / 'resources/icon.icns', b / 'Resources/icon.icns'], check=True)
    run(['codesign', '--force', '--sign', '-', b.parent])
    print(b.parent)
    return b.parent

LSREGISTER = '/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister'
def install(built=False):
    new, target = (OUT / f'{NAME}.app' if built else app()), Path('/Applications') / f'{NAME}.app'
    if subprocess.run(['pgrep', '-f', f'{target}/Contents/MacOS/'], capture_output=True).returncode == 0:
        raise SystemExit(f'{NAME} is running. Quit it, then run this again.')
    stage = Path(tempfile.mkdtemp(prefix='.lucent2-', dir='/Applications'))
    fresh, previous = stage / 'new.app', stage / 'previous.app'
    subprocess.run(['ditto', new, fresh], check=True)
    run(['codesign', '--verify', '--strict', fresh])
    if target.exists():
        if subprocess.run(['/usr/libexec/PlistBuddy', '-c', 'Print :CFBundleIdentifier', target / 'Contents/Info.plist'], capture_output=True, text=True).stdout.strip() != 'io.themnexus.lucent2':
            raise SystemExit(f'{target} is another app. Nothing replaced.')
        os.rename(target, previous)
    try:
        os.rename(fresh, target)
    except OSError:
        if previous.exists(): os.rename(previous, target) # the old version keeps working
        raise
    subprocess.run(['rm', '-rf', stage], check=True)
    # Finder must know only the installed copy, or a double click may open the one in the build folder.
    subprocess.run([LSREGISTER, '-u', new], capture_output=True)
    subprocess.run([LSREGISTER, '-f', target], check=True)
    print('installed', target)

def test(name):
    core()
    for ext in ('.mm', '.cpp', '.swift'):
        s = N / 'tests' / (name + ext)
        if s.exists(): break
    else: raise SystemExit(f'no tests/{name}')
    if s.suffix == '.swift':
        tmp = OUT / 'testmain' / name / 'main.swift'  # top-level code needs the file name main.swift
        tmp.parent.mkdir(parents=True, exist_ok=True); tmp.write_text(s.read_text())
        swift(OUT / name, [p for p in sorted((N / 'app').glob('*.swift')) if p.name != 'main.swift'] + [tmp])
    else:
        obj = OBJ / 'tests' / (s.name + '.o'); compile_one(s, obj)
        run(['c++'] + ([f'-fsanitize={SAN}'] if SAN else []) + ['-mmacosx-version-min=14.0', obj, OUT / 'liblucentcore.a'] + libs() + ['-Wl,-ObjC', '-framework', 'Metal', '-framework', 'Foundation', '-framework', 'CoreGraphics', '-framework', 'ImageIO', '-o', OUT / name])
    print(OUT / name)

if __name__ == '__main__':
    OBJ.mkdir(parents=True, exist_ok=True)
    a = sys.argv[1:]
    if a[:1] == ['core']: print(core('--from-source' in a))
    elif a[:1] == ['app']: app()
    elif a[:1] == ['install']: install('--built' in a)
    elif a[:1] == ['test'] and len(a) == 2: test(a[1])
    else: raise SystemExit(__doc__)
