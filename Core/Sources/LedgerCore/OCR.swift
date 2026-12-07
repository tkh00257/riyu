#if canImport(Vision)
import Foundation
import ImageIO
import Vision

/// 在手机本地识别，图片不上传、不保存。
public enum OCR {
    public enum Failure: LocalizedError {
        case badImage
        public var errorDescription: String? { "这张图片打不开" }
    }

    public static func lines(from data: Data) async throws -> [OCRLine] {
        try await Task.detached(priority: .userInitiated) { try recognize(data) }.value
    }

    static func recognize(_ data: Data) throws -> [OCRLine] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failure.badImage }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let raw = (props?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image, orientation: CGImagePropertyOrientation(rawValue: raw) ?? .up, options: [:])
            .perform([request])
        return (request.results ?? []).compactMap { o -> OCRLine? in
            guard let t = o.topCandidates(1).first?.string else { return nil }
            let b = o.boundingBox
            return OCRLine(t, x: Double(b.minX), y: Double(1 - b.midY), height: Double(b.height))
        }
    }
}
#endif
