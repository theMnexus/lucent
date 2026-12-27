import Cocoa
import Vision

/// Reads the text in a picture, Vietnamese included, on this Mac without a network.
enum TextRecognition {
    /// Calls back on the main thread; an empty text means there was none.
    static func read(_ image: CGImage, _ done: @escaping (Result<String, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate // the fast one drops Vietnamese accents
            request.usesLanguageCorrection = true
            let known = (try? request.supportedRecognitionLanguages()) ?? []
            request.recognitionLanguages = ["vi-VT", "en-US"].filter(known.contains)
            let result = Result<String, Error> {
                try VNImageRequestHandler(cgImage: image).perform([request])
                return lines(request.results ?? []).joined(separator: "\n")
            }
            DispatchQueue.main.async { done(result) }
        }
    }
    /// Top to bottom; pieces at the same height belong to one line, left to right.
    private static func lines(_ found: [VNRecognizedTextObservation]) -> [String] {
        var rows: [[(CGRect, String)]] = []
        for (box, text) in found.compactMap({ o in o.topCandidates(1).first.map { (o.boundingBox, $0.string) } }).sorted(by: { $0.0.midY > $1.0.midY }) {
            if let first = rows.last?.first, abs(first.0.midY - box.midY) < min(first.0.height, box.height) / 2 { rows[rows.count - 1].append((box, text)) } else { rows.append([(box, text)]) }
        }
        return rows.map { $0.sorted { $0.0.minX < $1.0.minX }.map(\.1).joined(separator: "  ") }
    }
}
