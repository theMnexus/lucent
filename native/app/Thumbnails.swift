import Cocoa
import ImageIO

/// Small pictures for the list. Read aside at low priority, two at a time, and only for rows that are on screen; at most 400 are kept (about 15 MB).
final class Thumbnails {
    final class Entry { let picture: CGImage?, size: CGSize; init(_ p: CGImage?, _ s: CGSize) { picture = p; size = s } }
    private let kept = NSCache<NSString, Entry>()
    private let work = OperationQueue()
    private var asked: [String: Operation] = [:]
    /// A picture has arrived. Main thread.
    var onReady: ((String) -> Void)?
    static let pixels = 128

    init() {
        kept.countLimit = 400
        work.maxConcurrentOperationCount = 2
        work.qualityOfService = .utility
    }

    /// Changes when the file was read again with other content.
    static func key(_ image: LCImage) -> String { image.version > 1 ? "\(image.path)|\(image.version)" : image.path }

    /// nil: not there yet, asked for now.
    func entry(for image: LCImage) -> Entry? {
        let key = Self.key(image)
        if let e = kept.object(forKey: key as NSString) { return e }
        guard asked[key] == nil, image.path.hasPrefix("/") else { return nil }
        let path = image.path, job = BlockOperation()
        job.addExecutionBlock { [weak self, unowned job] in
            guard !job.isCancelled else { return }
            let entry = autoreleasepool { Self.read(path) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.asked[key] = nil
                self.kept.setObject(entry, forKey: key as NSString)
                self.onReady?(key)
            }
        }
        asked[key] = job
        work.addOperation(job)
        return nil
    }
    /// Rows that were scrolled past before their turn came are not read.
    func forget(except visible: Set<String>) {
        for (key, job) in asked where !visible.contains(key) && !job.isExecuting { job.cancel(); asked[key] = nil }
    }

    private static func read(_ path: String) -> Entry {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil), CGImageSourceGetCount(source) > 0 else { return Entry(nil, .zero) }
        let first = CGImageSourceGetPrimaryImageIndex(source), facts = CGImageSourceCopyPropertiesAtIndex(source, first, nil) as? [CFString: Any] ?? [:]
        let w = (facts[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0, h = (facts[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        let turned = ((facts[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) > 4
        let options = [kCGImageSourceCreateThumbnailFromImageIfAbsent: true, kCGImageSourceThumbnailMaxPixelSize: pixels, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        return Entry(CGImageSourceCreateThumbnailAtIndex(source, first, options), turned ? CGSize(width: h, height: w) : CGSize(width: w, height: h))
    }
}
