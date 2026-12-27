# What the native app must keep

Source of truth: `../src` (the tree the installed Lucent was built from). Each line is checked before release: T = automatic test, R = read against the old code, O = owner looks at it.

## Files
- Open: menu, drag and drop, Finder "Open with", command line, stdin (one path per line, `:selector` lines), IPC, folders (natural order, first file selected), `:selector` (T)
- All decoders and savers unchanged: EXR, HDR, RAW, DNG, JPEG, JXL, JXR, JP2, PNG/APNG, AVIF, WebP, TIFF, DDS, KTX, QOI, BMP, ICO, PSD, TGA, PFM/PNM, FITS, DICOM; gain maps; multi-part files become several rows (T)
- Reload, reload all, watch files and folders every 100 ms, close, close all visible (T)
- Save view (exr, hdr, bmp, jpg, jxl, png, qoi, tga), copy image, copy path, paste image (T)
- A failed file shows one message, or one list for several files (T)

## List
- Select by click, 1-9, Up/Down, W/S, Page Up/Down, Ctrl+Tab, Home/End; reference by right click, Shift+click, Shift+1-9, Shift+Up/Down (T/R)
- Drag to reorder, Enter to rename, tooltip, unique part of the name highlighted (R)
- Filter `image:group`, fuzzy or regular expression, Cmd+F, Escape clears (T)
- Similar groups: M, T, Z, Shift+Z, click on the strip, Alt+Up/Down, `+N`, group kept on reload (T)
- 1,000 rows stay under 1 ms per selection on the main thread (T)

## Picture
- Same pixels as the old shader for: 3 tonemaps, 5 metrics, exposure, offset, gamma, channel mask, brightness limit and rolloff, clip to LDR, crop dimming, background, checkerboard, nearest, bilinear and trilinear, reference (T)
- HDR/EDR: RGBA16F layer, extended sRGB, extended dynamic range on; no dithering with a float layer (R, O)
- Zoom with scroll (Shift /8, Ctrl x8), +/-, pinch; pan by drag, H/J/K/L (Shift, Ctrl, both); Cmd+0, F, Cmd+9; middle drag zooms; C+drag crops (R)
- Pixel values when a pixel is wider than 50 points, sRGB bytes with Shift+Ctrl; B shows the border and windows (R)
- Shift shows the reference, Ctrl shows the image alone (R)
- Vector graphics from IPC (R)

## Panels
- Sliders with typed values, Norm (N), Reset (R), HDR panel, Colors panel with inspection space and background, tonemap, metric, channel mask, Ungroup (X) (R)
- Histogram with min, mean, max and zero line, same numbers as before (T)
- Fit, resize window on load (playback was dropped on the owner's order); footer with channel groups; info panel (I); help (?), Cmd+B hides the UI, Alt+Enter maximizes (R)
- Every tooltip text of the old app (R)

## System
- Command line: every flag of `main.cpp`, same exit codes; `--convert-to` output byte-identical, but for images whose display window does not start at 0, 0 (T)
- IPC protocol unchanged on its port: open, reload, close, create, update V1-V3, vector graphics (T)
- Environment: LUCENT_PIXEL_BUDGET_MB, `MallocLargeCache=0` (T). LUCENT_DECODE_LIMIT only acts on `--convert-to` now: the window decodes two files at most
- Memory not higher than the old app on the same files (T)


## Added in Lucent 2
- Drawing, before/after slider, clipboard pictures, text recognition, copy colour, grid (T; what they look and feel like: O)

# State 2026-12-27

| Test | Result |
|---|---|
| core-test (list, files, render, groups, review, pages, audit, ipc, load) | 936 checks, 0 failed |
| ui-test (window, tools, controls: every key, sidebar control and menu item, drawing, slider, clipboard, text, thumbnails, folders) | 3,760 checks, 0 failed |
| Random use (`tests/monkey.swift`) on copies of real photos | 9 seeds, about 20,000 steps in 13 runs, after the fixes no broken rule; one of them with the Main Thread Checker and Metal validation, one with malloc guards |
| AddressSanitizer, everything built from source | core-test audit, files, ipc, pages, render and 2,122 random steps: nothing left. It found one read past a buffer for every image opened (tev) |
| ThreadSanitizer, core-test ipc and list | 5 reports, none harmful: two through Metal that it cannot see, a tile written during an upload that is repeated, two counters in the help window |
| At rest with 11 photos open | 0.02 % of one core, 4 wake-ups per second |
| shader-test, old against new | 1,296 parameter sets, 331,776,000 values, 0 different |
| convert_check, old against new | 42 files in 8 formats from 9 inputs: 40 byte-identical, 2 differ on purpose (DJI DNG, the old app shifts it by 4 pixels) |
| Damaged files (`tests/fuzz.py`) | 632 files of 16 formats in three runs. Two PNG hung the app before the fix; since then 512 files, no crash, no hang |
| Fixes taken out one by one | 12 of 12 noticed by a test |
| 60 ARW, old against new, taking turns (27 December) | first image 620 and 767 ms against 367 and 367 ms; processor 44 s against 2 s; memory 9.6 GB against 1.5 GB. The new app reads only the files next to the one on screen |
| 30 screenshots of 5120 x 2880 from the clipboard | on screen after 83 ms (median), memory 2.8 GB at most |
| RAW demosaic, one core against several | 24 files, SHA-256 of the whole picture identical |
| Second colour pass of the old window library | exists only in its OpenGL branch, not on Metal, so the shader comparison covers the whole path up to the layer |
| Grouping from previews against full decodes | 182 files, 361 of 361 pairs the same |

Lines marked O above are open until the owner has looked at the app.
