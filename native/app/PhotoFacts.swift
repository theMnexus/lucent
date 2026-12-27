import Cocoa
import ImageIO
import UniformTypeIdentifiers

/// What a person wants to know about a photo, in words. Read from the file with ImageIO, which knows the maker notes of raw files that the
/// decoders leave out; formats it does not know (EXR, HDR) simply have fewer facts. Any thread.
struct PhotoFacts: Equatable {
    var type = "", bytes: Int?, modified = ""
    var camera = "", lens = ""
    var shutter = "", aperture = "", iso = "", focal = "", focal35 = "", bias = ""
    var taken = ""
    var profile = "", depth = ""
    var place = ""
    var hasExposure: Bool { ![shutter, aperture, iso, focal].allSatisfy(\.isEmpty) }

    init() {}
    init(path: String) {
        let url = URL(fileURLWithPath: path)
        let file = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        type = UTType(filenameExtension: url.pathExtension)?.localizedDescription.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? url.pathExtension.uppercased()
        bytes = file?.fileSize
        modified = file?.contentModificationDate.map { Self.date(.current).string(from: $0) } ?? ""
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
              let p = CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) as? [CFString: Any] else { return }
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:], tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        func number(_ d: [CFString: Any], _ k: CFString) -> Double? { (d[k] as? NSNumber)?.doubleValue }
        func text(_ d: [CFString: Any], _ k: CFString) -> String { (d[k] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }

        camera = Self.camera(make: text(tiff, kCGImagePropertyTIFFMake), model: text(tiff, kCGImagePropertyTIFFModel))
        lens = text(exif, kCGImagePropertyExifLensModel)
        if let t = number(exif, kCGImagePropertyExifExposureTime), t > 0 { shutter = Self.shutter(t) }
        if let f = number(exif, kCGImagePropertyExifFNumber), f > 0 { aperture = "\u{0192}/" + Self.short(f) }
        if let i = (exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.intValue, i > 0 { iso = String(i) }
        if let f = number(exif, kCGImagePropertyExifFocalLength), f > 0 {
            focal = Self.short(f) + " mm"
            if let e = number(exif, kCGImagePropertyExifFocalLenIn35mmFilm), e > 0, abs(e - f) > 0.5 { focal35 = Self.short(e) + " mm" }
        }
        if let b = number(exif, kCGImagePropertyExifExposureBiasValue), hasExposure { bias = Self.bias(b) }
        taken = Self.taken(text(exif, kCGImagePropertyExifDateTimeOriginal))
        // What macOS reports for a raw file is the space it would develop it into, not something the file has.
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .rawImage) == true { profile = "Raw sensor data"; note(p); return }
        profile = text(p, kCGImagePropertyProfileName)
        let model = text(p, kCGImagePropertyColorModel)
        depth = [number(p, kCGImagePropertyDepth).map { "\(Int($0)) bits" }, model.isEmpty ? nil : model].compactMap { $0 }.joined(separator: ", ")
        note(p)
    }
    private mutating func note(_ p: [CFString: Any]) {
        func number(_ d: [CFString: Any], _ k: CFString) -> Double? { (d[k] as? NSNumber)?.doubleValue }
        func text(_ d: [CFString: Any], _ k: CFString) -> String { d[k] as? String ?? "" }
        if let g = p[kCGImagePropertyGPSDictionary] as? [CFString: Any], let la = number(g, kCGImagePropertyGPSLatitude), let lo = number(g, kCGImagePropertyGPSLongitude), la != 0 || lo != 0 {
            place = String(format: "%.5f\u{00B0} %@, %.5f\u{00B0} %@", la, text(g, kCGImagePropertyGPSLatitudeRef), lo, text(g, kCGImagePropertyGPSLongitudeRef))
        }
    }

    // MARK: - Words

    /// "SONY" and "ILCE-7M4": "Sony ILCE-7M4". Some makers repeat their name in the model.
    static func camera(make: String, model: String) -> String {
        let short = make.components(separatedBy: " ").first ?? ""
        guard !short.isEmpty, !model.lowercased().hasPrefix(short.lowercased()) else { return model }
        let name = short == short.uppercased() && short.count > 3 ? short.capitalized : short
        return model.isEmpty ? name : name + " " + model
    }
    static func shutter(_ t: Double) -> String { t < 0.3 ? "1/\(Int((1 / t).rounded())) s" : short(t) + " s" }
    static func bias(_ b: Double) -> String { abs(b) < 0.005 ? "0 EV" : (b > 0 ? "+" : "\u{2212}") + short(abs(b)) + " EV" }
    static func short(_ v: Double) -> String { let s = String(format: "%.1f", v); return s.hasSuffix(".0") ? String(s.dropLast(2)) : s }
    static func size(_ bytes: Int) -> String {
        let mb = Double(bytes) / 1_048_576
        return mb >= 1 ? String(format: "%.1f MB", mb) : String(format: "%.0f KB", max(1, Double(bytes) / 1024))
    }
    /// "24.2 megapixels, 3:2". A ratio only where people know it.
    static func proportions(_ size: CGSize) -> String {
        let w = Double(size.width), h = Double(size.height), mp = w * h / 1e6
        guard w > 0, h > 0 else { return "" }
        let known = [(1.0, 1.0), (5, 4), (4, 3), (3, 2), (16, 10), (16, 9), (2, 1), (21, 9)], ratio = max(w, h) / min(w, h)
        let name = known.first { abs($0.0 / $0.1 / ratio - 1) < 0.006 }.map { w >= h ? "\(Int($0.0)):\(Int($0.1))" : "\(Int($0.1)):\(Int($0.0))" }
        return [mp >= 0.1 ? String(format: "%.1f megapixels", mp) : "\(Int(w * h)) pixels", name].compactMap { $0 }.joined(separator: ", ")
    }
    /// The camera's own clock, as it stood there: "2026:07:13 10:06:07" is "13 July 2026 at 10:06".
    static func taken(_ exif: String) -> String {
        let read = DateFormatter()
        read.locale = Locale(identifier: "en_US_POSIX")
        read.timeZone = TimeZone(identifier: "UTC")
        read.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return read.date(from: exif).map { date(TimeZone(identifier: "UTC")!).string(from: $0) } ?? ""
    }
    private static func date(_ zone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB") // the interface is English
        f.timeZone = zone
        f.dateStyle = .long
        f.timeStyle = .short
        return f
    }

    /// "ExposureBiasValue": "Exposure bias value". Names that are no words of this kind stay as they are.
    static func readable(_ name: String) -> String {
        guard name.range(of: "^[A-Z][A-Za-z0-9]+$", options: .regularExpression) != nil else { return name }
        let spaced = name.replacingOccurrences(of: "(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z]{2})", with: " ", options: .regularExpression)
        return spaced.components(separatedBy: " ").enumerated().map { i, w in i == 0 || w.filter(\.isUppercase).count > 1 ? w : w.lowercased() }.joined(separator: " ")
    }
    /// "n/a", "(n/a, n/a)", rows of bytes and "37648 bytes undefined data" say nothing to a person.
    static func saysNothing(_ value: String) -> Bool {
        if value.hasPrefix("0x"), value.filter({ $0 == "," }).count > 3 { return true }
        if value.hasSuffix("bytes undefined data") { return true }
        return value.replacingOccurrences(of: "n/a", with: "").trimmingCharacters(in: CharacterSet(charactersIn: " (),")).isEmpty
    }
}
