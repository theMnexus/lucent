# Lucent

**A fast, low-memory HDR & RAW image viewer for macOS, with a Liquid Glass interface and smart grouping of similar photos.**

Lucent is a fork of [tev](https://github.com/Tom94/tev) by Thomas Müller. It keeps everything tev does (EXR, HDR, RAW, JPEG XL, AVIF, HEIC, image comparison, exact pixel values, tonemapping, false color, IPC) and adds what matters when you open hundreds of large camera files at once.

## Lucent 2

[`native/`](native/README.md) holds Lucent 2, the same viewer with its app layer written again in Swift, AppKit and Metal on the same C++ decoders: standard Mac window, sidebar with small pictures, drawing on pictures, before/after slider, clipboard, text recognition, and much less work for the Mac while many files are open. Build this folder first, then `python3 native/build.py app`. The rest of this page is about the first Lucent.

## Highlights

- **Memory stays bounded, however many images you open.** Lucent keeps decoded pixels for the images you are looking at and the ones next to them, inside a memory budget. Every other image keeps its row, name and group, and is read back from disk when you select it. In the test below, 292 RAW files that need about 37 GB decoded stay under 12 GB.
- **Flipping stays fast.** About 30 to 80 ms for an image in memory. An image that has to be read back takes about one RAW decode, 0.3 to 1.7 s; the title bar says "Reading ... from disk" meanwhile. Holding an arrow key over 30 unloaded images starts only a handful of decodes, not 30.
- **Groups similar images.** Press `M`. Exposure brackets and repeated shots of the same scene go together and get a colored bar. Collapse or expand **one group** with `Z` or a click on its colored strip, all groups with `Shift+Z`. Show one group only with `T`, and jump between groups with `Alt+Down` / `Alt+Up`.
- **Liquid Glass interface on macOS 26 and later**, with translucent controls and glass around the image.
- **Runs next to tev.** Own name, bundle id (`io.themnexus.lucent`) and IPC port (`14258`).

## Memory

Measured on an Apple Silicon Mac with the built-in benchmark (see below). It opens the files, selects every image in list order, then 40 random images, and reads the process's physical footprint.

| Test | tev 2.14.0 | Lucent |
|---|---|---|
| 30 Sony ARW (14 MP), each selected once | 11 GB | 3.8 GB peak |
| 292 Sony ARW, 14 and 24 MP (about 37 GB decoded), default budget | not tried | 11.5 GB peak, 9.7 GB at the end |
| 292 Sony ARW, `LUCENT_PIXEL_BUDGET_MB=2048` | not tried | 5.0 GB peak |
| 1,853 JPEG and RAW files, 12 to 45 MP (about 220 GB decoded), one pass | not tried | 14.1 GB peak, 9.9 GB after the pass |

Pixels that are read back match the first load exactly: the benchmark compares the exact float values at 65,536 samples per channel against the first load, and found 0 differences in 251 read-backs (292-file run). The budget covers decoded pixels only; textures, histograms and the app itself add 1.5 to 3.5 GB on top.

With 1,853 files, opening took 7.3 minutes (the decoding itself is the limit) and grouping took 0.35 s. Files of 30 to 45 MP raise the overhead above the budget, because their textures and histogram buffers are larger.

Known limit: while the window is fully hidden (covered or the display is off), the app can stop drawing, and work that waits for the next frame waits too. In the 1,853-file run, 13 of 1,853 steps waited more than 30 s in clusters of a few minutes. This is likely the Metal layer blocking without a timeout (inherited from tev), not confirmed yet.

What Lucent does differently:

1. **Pixel budget.** By default it uses 25% of physical memory, between 1 GB and 8 GB. Set `LUCENT_PIXEL_BUDGET_MB` to change it. The current image, the reference image, the 4 most recently viewed images and 2 neighbors on each side are always kept. Over the budget, Lucent drops the pixels of images that were never shown or shown longest ago first, and among those the farthest from the current image. The image's metadata, group and signature stay. Only images that can be read back unchanged are dropped: the file must exist and be unmodified, and the image must not have been changed through IPC.
2. **Neighbor prefetch.** The 2 images on each side of the current one are read back in the background, so browsing in order rarely waits. A click always goes ahead of prefetches, and prefetches that are no longer needed give up before decoding.
3. **At most 4 decodes at once.** Set `LUCENT_DECODE_LIMIT` to change it. Opening hundreds of RAW files at once used to add about 7 GB of decode buffers on top of the images.
4. **At most 2 histogram computations at once.** Each holds a full float copy of the image, about 390 MB at 24 MP. Requests for images you already flipped past are skipped. Before this change, flipping fast pushed the footprint up by about 8 GB.
5. **GPU textures for 4 images only.** On Apple Silicon, GPU memory is system RAM.
6. **Freed decode buffers go back to the OS.** Lucent starts with `MallocLargeCache=0`, so macOS malloc does not keep freed 30 to 130 MB blocks resident.

## Similar-image groups

| Key or mouse | Action |
|---|---|
| `M` | Group similar images. Members move next to each other and share a colored bar. |
| `Z`, or a click on a group's colored strip | Collapse or expand that group. A collapsed group shows one row, for example `3 +4`, with a triangle on its first row. The current image always represents its group. |
| `Shift+Z` (or the compress button) | Collapse or expand all groups. |
| `T` | Show only the current image's group. |
| `Alt+Down` / `Alt+Up` | First image of the next or previous group. |

**How it works.** Each image is reduced to the ranks of the mean brightness of a 16 × 16 grid, once when it loads. Ranks do not change when only the exposure changes, so a -4 EV and a +4 EV frame of one room match (Spearman correlation). Frames whose EXIF capture times are less than 3 s apart count as one bracket. Groups merge while the average similarity of all their pairs is at least 0.8 (average linkage, with a cached best partner per group, so a run costs about O(n²)). Grouping works for images whose pixels were dropped. It takes 5 ms for 292 images; above 4,000 open images it does nothing.

Accuracy in the app, against reference groups from EXIF capture time (frames less than 3 s apart):

- 50 RAW files in shuffled order (10 five-frame brackets from -4 to +4 EV): 10 of 10 groups exact.
- 292 RAW files: 56 of 61 reference groups exact. The 5 differences: 3 are one long-exposure bracket (frames more than 3 s apart) that the reference split into 3 groups and Lucent kept together; 2 are two brackets of the same bathroom, shot twice, that Lucent put into one group.

## Build

Lucent is developed and tested on macOS with Apple Silicon. You need Xcode or the Command Line Tools, and CMake 3.13 or later.

```sh
git clone --recursive https://github.com/theMnexus/lucent.git
cd lucent
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build -j
open build/Lucent.app
```

To install, copy `build/Lucent.app` to `/Applications`. Then you can use it like tev:

```sh
/Applications/Lucent.app/Contents/MacOS/Lucent image1.exr image2.ARW
```

Run the self-checks:

```sh
cmake --build build --target similarity-test pixel-budget-test
./build/similarity-test && ./build/pixel-budget-test
```

Run the benchmark. It never takes keyboard focus, and it quits when done:

```sh
open -n -g --env LUCENT_BENCH=<number of files> --stdout bench.log -a build/Lucent.app --args --hostname=127.0.0.1:14999 <files...>
grep BENCH bench.log
```

The memory, grouping and glass changes are written for macOS. The grouping code is platform-independent. Linux and Windows builds follow upstream tev, but this fork does not test them.

## License and credits

Lucent is free software under the **GNU General Public License v3.0** (see `LICENSE.txt`), the same license as tev.

All credit for the viewer itself goes to **Thomas Müller** and the tev contributors: <https://github.com/Tom94/tev>. Please report problems that also happen in tev upstream, and problems specific to Lucent here.

---

## Original tev documentation

The rest of this file is the upstream tev README. It applies to Lucent too: use `Lucent` where it says `tev`, and the default IPC port is `14258` instead of `14158`.

# tev — The EDR Viewer &nbsp;&nbsp; ![](https://github.com/tom94/tev/workflows/CI/badge.svg)

High dynamic range (HDR) image viewer for people who care about colors.

- __Lightning fast:__ starts up instantly, loads hundreds of images in seconds.
- __Accurate:__ understands HDR and color profiles (ICC, CICP, etc.). Displays HDR on all operating systems.
- __Versatile:__ supports many [file formats](#file-formats) and their quirks: gain maps, aux channels, animation, and more metadata than just EXIF & XMP. Pixel-peep: histograms, tonemaps, error metrics, etc. in any color space.

![Screenshot](resources/screenshot.png)
_A false-color comparison of two multi-layer OpenEXR images of a beach ball. Image courtesy of [openexr-images](https://github.com/openexr/openexr-images)._

## Installation

Download __tev__ for
- __Windows__: [Installer (.msi)](https://github.com/Tom94/tev/releases/latest/download/tev-installer.msi), [portable executable (.exe)](https://github.com/Tom94/tev/releases/latest/download/tev.exe)
- __Linux__: [AppImage (.appimage)](https://github.com/Tom94/tev/releases/latest/download/tev.appimage) ([how to run AppImages](https://docs.appimage.org/introduction/quickstart.html))
- __macOS__: [Installer (.dmg)](https://github.com/Tom94/tev/releases/latest/download/tev.dmg)

Or install __tev__ via package managers:

- [AUR](https://aur.archlinux.org/packages/tev): `yay -S tev`
- [brew](https://formulae.brew.sh/cask/tev): `brew install tev`
- [flathub](https://flathub.org/en/apps/io.github.tom94.tev): `flatpak install flathub io.github.tom94.tev`
- [scoop](https://scoop.sh/#/apps?q=tev&id=a2ccab649627072fcfa357924d93478e0f1f3f16): `scoop install extras/tev`
- [winget](https://winstall.app/apps/Tom94.tev): `winget install Tom94.tev`
- [nix](https://mynixos.com/nixpkgs/package/tev):

```nix
environment.systemPackages = with pkgs; [ tev ];
```

Or build and install __tev__ from source. See the [building tev](#building-tev) section below for details. TL;DR:
```sh
$ git clone --recursive https://github.com/Tom94/tev
$ cmake . -B build -DCMAKE_BUILD_TYPE=Release
$ cmake --build build --config Release -j
$ cmake --install build
```

## Usage

### Graphical User Interface

Images can be opened via a file dialog or by dragging them into __tev__.
They can be reloaded, closed, or filtered at any time, so don't worry about opening more images than exactly needed.

Select an image by left-clicking it, and optionally select a reference image to compare the current selection to by right-clicking.
For convenience, the current selection can be moved with the Up/Down or the 1-9 keys. For a comprehensive list of keyboard shortcuts click the little "?" icon at the top (or press "h") or view [this online visualization](https://keycombiner.com/collecting/collections/shared/f050cc02-f23a-425c-b032-b4c3659c7ef4).

If the interface seems overwhelming, you can hover any controls to view an explanatory tooltip.

### Command Line

__tev__ takes images as positional command-line arguments:
```sh
$ tev foo.exr bar.exr
```

By default, all layers and channels are loaded, but individual layers or channels can also be specified. In the following example, the *depth* layer of *foo.exr* and the *r*, *g*, and *b* channels of *foo.exr* and *bar.exr* are loaded.
```sh
$ tev :depth foo.exr :r,g,b foo.exr bar.exr
```

Other command-line arguments exist (e.g. for starting __tev__ with a pre-set exposure value). For a list of all arguments simply invoke
```sh
$ tev -h
```

### Over the Network

__tev__ can also be controlled remotely over the network using a simple TCP-based protocol.

The `--host` argument specifies the IP and port __tev__ is listening to. By default, __tev__ only accepts connections from localhost (`127.0.0.1:14158`), which is useful, for example, as frontend for a supported renderer like [pbrt version 4](https://github.com/mmp/pbrt-v4).

The following operations exist:

| Operation | Function
| :--- | :----------
| `OpenImage` | Opens an image from a specified path on the machine __tev__ is running on.
| `CreateImage` | Creates a blank image with a specified name, size, and set of channels. If an image with the specified name already exists, it is overwritten.
| `UpdateImage` | Updates the pixels in a rectangular region.
| `CloseImage` | Closes a specified image.
| `ReloadImage` | Reloads an image from a specified path on the machine __tev__ is running on.
| `VectorGraphics` | Draws vector graphics over a specified image.

__tev__'s network protocol is already implemented in the following languages:
- [C++](https://github.com/westlicht/tevclient) (by Simon Kallweit)
- [Python](https://pypi.org/project/tevclient/) (initial implementation by Tomáš Iser)
  - `pip install tevclient`
- [Rust](https://crates.io/crates/tev_client) (by Karel Peeters)

If using these implementations is not an option, it's easy to write your own one. Each packet has the simple form
```
[uint32_t total_length_in_bytes][byte operation_type][byte[] operation_specific_payload]
```
where integers are encoded in little endian.

There are helper functions in [Ipc.cpp](src/Ipc.cpp) (`IpcPacket::set*`) that show exactly how each packet has to be assembled. These functions do not rely on external dependencies, so you can copy and paste them into your project to interface with __tev__.


## Building tev

All that is required for building __tev__ is [CMake](https://cmake.org/) and a C++23-compatible compiler. GCC, Clang, and MSVC (Visual Studio) are supported.
On x86, __tev__ additionally requires [NASM](https://www.nasm.us/) for generating optimized assembly.

Most Linux distributions additionally require _xorg_, _wayland_, _gl_, and _dbus_. On Ubuntu/Debian simply call
```sh
$ apt-get install cmake libdbus-1-dev libffi-dev libglu1-mesa-dev libwayland-dev libxkbcommon-dev nasm wayland-protocols xorg-dev
```

On Windows, you can install [Visual Studio](https://visualstudio.microsoft.com/) (Community Edition is sufficient) and select the "Desktop
development with C++" workload. Make sure to also install NASM and CMake, e.g. by running `winget install nasm cmake` in the command line.

Once all dependencies are installed, begin by cloning this repository and all its submodules using the following command:
```sh
$ git clone --recursive https://github.com/Tom94/tev
```

Then, use [CMake](https://cmake.org/) as follows:
```sh
$ cmake . -B build -DCMAKE_BUILD_TYPE=Release
$ cmake --build build --config Release -j
```

Afterwards, __tev__ can be installed via
```sh
$ cmake --install build
```
or you can create a standalone installer (Windows, macOS) / [AppImage](https://appimage.org/) (Linux) with
```sh
$ cpack --config build/CPackConfig.cmake
```

## File Formats

- __EXR__ (via [OpenEXR](https://github.com/AcademySoftwareFoundation/openexr))
- __JPEG XL__ (including gain maps; via [libjxl](https://github.com/libjxl/libjxl))
- __JPEG XR__ (e.g. HDR screenshots from Windows & XBOX; via [jxrlib](https://github.com/Tom94/jxrlib))
- __JPEG__ (including gain maps, e.g. HDR pictures from Android; via [libjpeg-turbo](https://github.com/libjpeg-turbo/libjpeg-turbo))
- __JPEG 2000__ (via [openjpeg](https://github.com/uclouvain/openjpeg))
- __PNG__, APNG (via [libpng](https://github.com/pnggroup/libpng))
- __PFM__, PAM, PNM, PBM, PGM, PPM (generally: see [NetPBM](https://netpbm.sourceforge.net/) and [PFM](https://www.pauldebevec.com/Research/HDR/PFM/))
- __QOI__ (via [qoi](https://github.com/phoboslab/qoi))
- __DDS__ (via [DirectXTex](https://github.com/microsoft/DirectXTex)+[DirectXMath](https://github.com/microsoft/DirectXMath)+[DirectX-Headers](https://github.com/microsoft/DirectX-Headers))
- __KTX2__, __KTX__ (via [KTX-Software](https://github.com/KhronosGroup/KTX-Software)+[bcdec](https://github.com/iOrange/bcdec)+[encdec](https://github.com/iOrange/etcdec))
- __WEBP__ (via [libwebp](https://chromium.googlesource.com/webm/libwebp))
- __TIFF__, __DNG__ (via [libtiff](https://gitlab.com/libtiff/libtiff))
- __AVIF__ (including gain maps, e.g. HDR pictures from Android; via [dav1d](https://github.com/videolan/dav1d)+[libheif](https://github.com/strukturag/libheif))
- __HEIC__ (including gain maps, e.g. HDR pictures from iPhones; via [libde265](https://github.com/strukturag/libde265)+[libheif](https://github.com/strukturag/libheif); disabled in binary release. You must build __tev__ yourself with the `TEV_SUPPORT_HEIC` CMake option. Check patent laws in your jurisdiction before enabling this feature.)
- __BMP__, ICO, CUR (including color profiles)
- __HDR__, GIF, PIC, PSD, TGA (via [stb_image](https://github.com/wjakob/nanovg/blob/master/src/stb_image.h))
- __RAW__ and various camera-specific RAW formats (via [LibRaw](https://github.com/LibRaw/LibRaw))
- __DICOM__ (via [GDCM](https://github.com/malaterre/GDCM))
- __FITS__ (via [cfitsio](https://github.com/HEASARC/cfitsio.git))

## License

__tev__ is available under the GPLv3 license, which you can find in the `LICENSE.txt` file.
[TL;DR](https://www.tldrlegal.com/license/gnu-general-public-license-v3-gpl-3).

Older versions of __tev__ (v1.30 and earlier) are available under the BSD 3-Clause license.
If required, use git tags to check out these older versions.
