# Lucent

**A fast, low-memory HDR & RAW image viewer for macOS, with a Liquid Glass interface and smart grouping of similar photos.**

Lucent is a fork of [tev](https://github.com/Tom94/tev) by Thomas Müller. It keeps everything tev does (EXR, HDR, RAW, JPEG XL, AVIF, HEIC, image comparison, exact pixel values, tonemapping, false color, IPC) and adds the things that matter when you open dozens of large camera files at once.

## Highlights

- **Uses about 70% less memory.** Thirty 14 to 24 MP Sony RAW files, flipped through once: tev 2.14.0 needs 11 GB, Lucent needs 3.3 GB.
- **Groups similar images.** Press `M`. Exposure brackets and repeated shots of the same scene go together and get a colored bar. Collapse each group to one row with `Z`, show one group only with `T`, and jump between groups with `Alt+Down` / `Alt+Up`.
- **Liquid Glass interface on macOS 26 and later.** The window uses the system glass material. Controls are translucent with a blue accent for the active state. Empty space around the image shows the glass instead of a checkerboard.
- **Runs next to tev.** Lucent has its own name, bundle id (`io.themnexus.lucent`) and IPC port (`14258`).

## Memory

Measured on an Apple Silicon Mac with `footprint`. The test opens 30 Sony ARW files and selects each one once.

| | tev 2.14.0 | Lucent |
|---|---|---|
| Total memory (`footprint`) | 11 GB | 3.3 GB |
| Decoded pixel data (CPU) | 6.1 GB | 2.4 GB |
| GPU textures | 4.5 GB | 0.7 GB |

Fifty RAW files (forty 24 MP and ten 14 MP) use 6.8 GB in Lucent.

What changed:

1. **GPU textures are kept for 4 images only:** the current image, the reference image and the 2 most recently viewed images. tev kept a full-size texture of every image you had ever looked at until you closed it. On Apple Silicon, GPU memory is system RAM. An image you come back to uploads again in a few milliseconds. Each set of channels also keeps only one texture, so a filter change no longer adds a second full-size copy. See `ImageViewer::trimTextures()`.
2. **Freed decode buffers go back to the OS.** macOS malloc keeps freed blocks of 30 to 130 MB resident ("Malloc Large (empty)" in `vmmap`). RAW decoding creates many of them. With RAW files this cache held more memory than the images themselves. Lucent starts with `MallocLargeCache=0`: it re-executes itself once at launch, so the setting also applies when you open the app from Finder. See `main()` in `src/main.cpp`.

Decoded pixel data stays in memory on purpose. Lucent needs it for exact pixel values, statistics and image comparison.

## Similar-image groups

| Key | Button | Action |
|---|---|---|
| `M` | group icon | Group similar images. Members of a group move next to each other in the list and get the same colored bar. |
| `Z` | compress icon | Collapse every group to one row, or expand the groups again. A collapsed row shows how many images it hides, for example `3 +4`. The current image always represents its group. |
| `T` | filter icon | Show only the group of the current image. Press again to show all images. |
| `Alt+Down` / `Alt+Up` | arrows | Select the first image of the next or previous group. While `T` is on, the filter moves along with you. |

With groups collapsed, `Down`/`Up` and playback step through one image per group. This is a quick way to review a shoot scene by scene.

### How grouping works

- **Picture content.** Lucent reduces each image to the mean brightness of a 16 × 16 grid. Then it replaces every cell by its rank. The ranks stay almost the same when only the exposure changes, so a -4 EV frame and a +4 EV frame of the same room match. Two images are compared with the correlation of their ranks (Spearman).
- **Capture time.** Images whose EXIF capture times are less than 3 s apart count as one bracket. This catches frames that are too dark or too bright to compare by content.
- **Clustering.** Groups merge while the average similarity of all their image pairs is at least 0.8 (average linkage). This is stricter than linking single pairs, so two different rooms do not chain together through one similar frame.

Accuracy on real shoots. The reference groups come from EXIF capture time (frames less than 3 s apart).

- **In the app:** 50 RAW files in shuffled order (10 five-frame brackets from -4 to +4 EV): 10 of 10 groups exact, and the members of each group end up next to each other in the list.
- **Prototype of the same method** (Python, on the JPEG previews embedded in the RAW files, not on Lucent's decoded pixels): 292 RAW files, 55 of 60 reference groups exact. The 5 differences:
  - Two separate brackets of the same bathroom ended up in one group.
  - One long-exposure bracket stayed together, where the reference split it into 3 groups, because its frames are more than 3 s apart.

Grouping 50 RAW files takes about 0.3 s. The clustering step is O(n³), so Lucent groups at most 1,500 open images at once and shows a warning above that. The code is in `src/SimilarityGroups.cpp`, and a self-check is in `tests/SimilarityGroupsTest.cpp`.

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

Run the grouping self-check:

```sh
cmake --build build --target similarity-test && ./build/similarity-test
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
