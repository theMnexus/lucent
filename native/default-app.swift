// Which app opens photos on a double click. Usage: swift default-app.swift lucent2 | lucent | show
// The types are the 32 the old Lucent had on 27 December 2026; types that belong to other apps (PSD, QOI: PhotoCraft) are not touched.
import AppKit
import UniformTypeIdentifiers
let types = ["public.jpeg", "public.png", "public.tiff", "public.heic", "public.heif", "public.avif", "public.jpeg-2000", "public.jpeg-xl", "public.radiance", "public.camera-raw-image", "com.microsoft.bmp", "com.microsoft.ico", "org.webmproject.webp",
             "com.ilm.openexr-image", "com.truevision.tga-image", "org.khronos.ktx", "org.khronos.ktx2", "com.adobe.raw-image", "com.sony.arw-raw-image", "com.sony.raw-image", "com.canon.cr2-raw-image", "com.canon.cr3-raw-image", "com.canon.crw-raw-image",
             "com.nikon.raw-image", "com.nikon.nrw-raw-image", "com.fuji.raw-image", "com.olympus.raw-image", "com.olympus.or-raw-image", "com.panasonic.rw2-raw-image", "com.pentax.raw-image", "com.leica.raw-image", "com.hasselblad.3fr-raw-image"]
let apps = ["lucent2": "/Applications/Lucent 2.app", "lucent": "/Applications/Lucent.app"], ws = NSWorkspace.shared, wish = CommandLine.arguments.last ?? "show"
if let path = apps[wish] {
    for t in types {
        guard let type = UTType(t) else { print("unknown here:", t); continue }
        var done = false
        ws.setDefaultApplication(at: URL(fileURLWithPath: path), toOpen: type) { e in if let e { print("failed:", t, e.localizedDescription) }; done = true }
        let end = Date(timeIntervalSinceNow: 5)
        while !done, Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
        if !done { print("no answer:", t) }
    }
}
var count: [String: Int] = [:]
for t in types { count[UTType(t).flatMap { ws.urlForApplication(toOpen: $0) }?.lastPathComponent ?? "none", default: 0] += 1 }
print("by type:", count)
print("by file:", ["jpg", "png", "heic", "tif", "webp", "avif", "bmp", "exr", "hdr", "arw", "dng", "cr2", "cr3", "nef", "raf", "orf", "rw2", "hif", "jxl", "psd", "qoi", "pdf"].map { e in e + "=" + (UTType(filenameExtension: e).flatMap { ws.urlForApplication(toOpen: $0) }?.lastPathComponent ?? "none") }.joined(separator: "  "))
