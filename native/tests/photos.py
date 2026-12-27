"""Real photos for the checks. None are part of the repository. Two ways to name them:

  tests/photos.local     lines of `group: pattern` (git ignores this file). Groups: raw (one camera), brackets, cameras (one file of each),
                         formats (small files of other formats), jpeg, icons (small PNG files)
  LUCENT_PHOTOS=folder   every picture in and below that folder, sorted into the groups by its extension

`photos.py folder` prints the folder of the first raw file."""
import glob, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
RAW, FORMATS = ('.arw', '.cr2', '.cr3', '.nef', '.raf', '.dng', '.orf', '.rw2'), ('.jxl', '.avif', '.webp', '.tif', '.tiff', '.exr', '.hdr')
KINDS = {'raw': RAW, 'brackets': RAW, 'cameras': RAW, 'formats': FORMATS, 'jpeg': ('.jpg', '.jpeg'), 'icons': ('.png',)}

def photos(group):
    folder, listed = os.environ.get('LUCENT_PHOTOS'), os.path.join(HERE, 'photos.local')
    if folder: found = sorted(glob.glob(os.path.join(glob.escape(folder), '**', '*'), recursive=True))
    elif os.path.exists(listed): found = [f for line in open(listed) if line.startswith(group + ':') for f in sorted(glob.glob(line.split(':', 1)[1].strip()))]
    else: sys.exit('No photos to test with: see tests/photos.py')
    return [f for f in found if f.lower().endswith(KINDS[group])]

if __name__ == '__main__': print(os.path.dirname(photos('raw')[0]) if sys.argv[1:] == ['folder'] else '\n'.join(photos(sys.argv[1])))
