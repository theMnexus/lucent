# Lucent 2

The app layer of Lucent, written again in Swift, AppKit and Metal. The decoders, savers and colour maths are the C++ of `../src`; six of its files are copied to `core/` with small fixes, named in their first lines (HEIF, PNG, Empty, Image, Ipc, ThreadPool). GPLv3, based on tev by Thomas Müller.

## Build and test

```sh
python3 build.py app            # out/Lucent 2.app
python3 build.py install        # the same, then puts it into /Applications (quit Lucent 2 first)
./check.sh                      # type-check of the Swift code in seconds
python3 build.py test core-test && tests/run-core.sh
python3 build.py test ui-test && out/ui-test some.ARW        # no window appears; pictures in out/ui-*.png. The parts window, tools and controls (part=...) can run at the same time; controls presses every button of the sidebar
out/ui-test part=look a.ARW b.jpg   # pictures of the window with these files, as it looks in front: out/ui-look-*.png
python3 build.py test monkey && out/monkey <folder with photos> 45 7   # 45 s of random use, seed 7, on copies; checks the state after every burst
python3 tests/fuzz.py 55 3      # 55 s of damaged files, seed 3: nothing may crash or hang
python3 build.py test capture-bench && out/capture-bench     # 30 screenshots from the clipboard: time, pauses, memory
python3 build.py test shader-test && out/shader-test pixels  # new against old shader; `speed` measures a frame
SANITIZE=address python3 build.py core --from-source   # in a copy of this folder; then `test core-test`, `test monkey` with the same variable
python3 tests/convert_check.py  # --convert-to, byte for byte against the installed version
python3 build.py test open-bench && python3 tests/compare_old_new.py 60   # needs tests/build-raw-hash.sh and ../bench/build-old-frames.sh once
```

`build.py` links the third-party libraries and the unchanged objects of a finished build of the old app in `../build`, so make that one first (see the README one level up). If `../build` was copied from another folder, do not run make or cmake in it: its files point at that folder. The checks with real photos find them through `tests/photos.py`; `convert_check.py` compares with `../build/Lucent.app`, or with the app named in `LUCENT_OLD`.

## What the old app did not have

- **Drawing** (`app/Mark.swift`, `MarkupController.swift`, `MarkupBar.swift`; Cmd+Shift+A): arrow, line, rectangle, ellipse, pen, highlighter, text, counting numbers, black box. Marks are kept in image pixels, one function draws them on screen and into the exported picture. The image file is never changed: Cmd+S offers a new name, Cmd+C copies picture and drawings, closing asks while something is unsaved. While the bar is open, plain letters choose tools; other shortcuts of the viewer rest.
- **Before/after slider** (V or Cmd+D): reference left, selected image right, both with the same exposure and zoom. Two passes with a scissor rectangle; the shader is the same. Values, statistics and copies are then of the image alone, and a copied or saved picture shows both sides (`comparesSeparately`, `renderReference`).
- **Clipboard** (`app/Clipboard.swift`): a pasted picture is stored as a file in `~/Library/Caches/io.themnexus.lucent2/Clipboard/<pid>`, so it keeps its colour profile and can be unloaded; the file goes away when the picture is closed, the folder at quit. "Open Copied Pictures Automatically" (Edit menu, off by default) looks at the change counter twice a second. It passes over text, files copied in Finder, tables from office programs, the app's own copies and what password managers mark as secret, never brings the window to the front, and does not change the selection while something is drawn or compared. If macOS asks before each access, it says so and switches itself off.
- **Text in the picture** (Cmd+Shift+T): Vision, on this Mac, Vietnamese and English, only the crop if there is one. The very first use takes up to a minute, because macOS prepares its model; then 0.1 s.
- **Colour under the pointer** as #RRGGBB (Cmd+Opt+C), **grid** (Cmd+').

## Rules for the load on the Mac (`core/Governor.*`)

- Only the image you look at is decoded with several threads (fast cores minus two), then two neighbours on each side, one at a time, two threads, low priority, and only if they fit the memory budget (2 GB, `LUCENT_PIXEL_BUDGET_MB`). Other files wait until they are selected.
- Other apps use half of the CPU or more, low power mode, or a hot Mac: half the threads, grouping waits.
- The system reports memory pressure: everything that is not on screen is freed, nothing is prepared ahead.
- Grouping (`M`) reads the preview inside each file, about 13 ms, one file at a time.

## Different from the old app, on purpose

- Files are read when they are selected. A broken file is therefore reported when it is reached, not when a folder is opened. A file with several parts shows its other parts after it was read once.
- A folder skips files that are not images.
- No playback as a video (the owner did not use it, 27 December 2026); `--play` and `--fps` are accepted and ignored.
- A right click in the list sets or clears the reference, as in the old app. (A menu was tried on 27 December 2026; the owner did not want it.)
- Opening a folder or several files shows the first of them; a search or group filter that would hide them ends.
- A file on a drive that was unplugged keeps its row. A watched file is read when its size and time stayed the same for half a second.
- Two minutes behind other apps, only the picture on screen stays in memory. At rest the app wakes a few times per second (`tests/idle-bench.swift`).
- `LUCENT_DECODE_LIMIT` only acts on `--convert-to`.
- Sidebar (`app/SidebarView.swift`, `app/ImageListView.swift`, `app/Thumbnails.swift`): **nothing in it comes and goes above the list, so nothing moves the list** (owner, 27 December 2026; `ui-test part=controls` compares the place of the rows before and after everything that can be used). Fixed places from the top: number of images, Reset (always there, blue while something is changed), adjustments, copy path, open folder, keys; the search field with its switch for patterns; the comparison, which says how to start one while there is no reference; Files, Options and Groups with five signs each, grey while they have nothing to work on. The adjustments open below the list and take their room from its end, closed at first: histogram and numbers, light, view and channels, then HDR and Colors, which open a panel. Auto (N) no longer counts transparency as brightness.
- The list stands folder by folder: a title with the number of images above each folder, drawn in the first row of that folder, so table rows stay the rows of the session. Folders that are mixed (after sorting into groups or dragging) have no titles; then each row says its folder. Long names take two lines. Small pictures are read aside for the rows on screen only.
- All panels share `app/Panel.swift`: `PanelRow` (sign, name, content in two columns), 16 points from the side, 16 between groups. The margins of a popover must be constraints. A popover squeezes its content, and the `edgeInsets` of an `NSStackView` give way: the HDR and Colors panels had no side margins on screen, while a test that did not squeeze them saw 14 points (fixed 27 December 2026; the test now squeezes).
- No tool hides behind a menu or a box: the three dots (first a menu with names, then a box with twelve signs) are gone since 27 December 2026, the owner wants everything in sight as in the old app. Names of signs come after 0.3 s instead of 1.5 s (`NSInitialToolTipDelay`). The title bar has first, previous, next, last; such groups need `controlRepresentation = .expanded`, or macOS makes an empty menu of them.
- What is under the pointer is kept once, in the list (`hovered`), never in the rows or in more than one place: rows get no message when they scroll away under the pointer, and a row that stayed lit closed its image on a click at its right edge (fixed 27 December 2026).
- A folder brings all images in it and in the folders inside it (Cmd+Shift+O, drop, or the folder button), at most 5,000, not from hidden folders or packages such as photo libraries. "Include subfolders" in the line Options turns that off.
- Info panel (`app/InfoPanel.swift`, `app/PhotoFacts.swift`): cards for size, camera, date, color, file and location; every other field is folded away under All metadata, without the ones that say nothing.
- Frames around the data and display window appear by themselves only when they differ by more than 1 %; B always shows them.
- Pixel values are drawn by the GPU. With Shift held they are the values of the reference that is shown.
- An update over the network that arrives before the file was read is kept and applied.
- `--convert-to` works in batches of four files instead of holding all of them in memory. The output is the same.
- An image whose display window does not start at 0, 0 is copied, saved and converted where it is. The old app counted that offset twice: its pictures of DNG files from DJI drones are shifted by 4 pixels in both directions.
- A copied, saved or measured difference of two images with different sizes compares the pixels that lie on each other on screen. The old app aligned the centres instead.
- HEIC and HIF open (libde265); the old build had no decoder for them. HEIC and AVIF files without a stated transfer function are shown as sRGB (`core/HeifImageLoader.cpp`).
- Window: system sidebar, toolbar and inspector (`app/MainSplit.swift`, `app/MainToolbar.swift`), opaque. Pixel values moved from the title to a status bar.
- Every picture that is opened, pasted or copied is shown whole at first, small ones enlarged up to 4 times. It stays fitted while browsing; a zoom made by hand is kept from image to image for comparing, until the next picture is opened. R goes back to that view and also ends false color and hidden channels. The window no longer grows by itself; the button in the sidebar or `--resize-window` turns that on.
- Remembered: window and panel sizes, always fit, growing window, status bar, what two fingers do, recent files.
- Identity: `Lucent 2`, `io.themnexus.lucent2`, port 14268. It also answers to the name `Lucent` (`CFBundleAlternateNames`), so `open -a Lucent` in older scripts opens this app. Document types with rank Alternate: offered under Open With, never the default by itself. On the owner's Mac it was made the default for 32 photo types on 27 December 2026; `swift default-app.swift lucent` gives them back to the old Lucent.

## Not checked by a test

Colours and HDR on a real screen, the feel of trackpad and mouse, the glass backdrop, VoiceOver, and the system glass of sidebar and toolbar. They need a person at the screen.
