import UIKit
import Vision
import LedgerCore

/// 在手机本地识别，图片不上传、不保存。
enum OCR {
    enum Failure: LocalizedError {
        case badImage
        var errorDescription: String? { "这张图片打不开" }
    }

    static func lines(from data: Data) async throws -> [OCRLine] {
        try await Task.detached(priority: .userInitiated) {
            guard let image = UIImage(data: data)?.cgImage else { throw Failure.badImage }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            return (request.results ?? []).compactMap { o -> OCRLine? in
                guard let t = o.topCandidates(1).first?.string else { return nil }
                let b = o.boundingBox
                return OCRLine(t, x: Double(b.minX), y: Double(1 - b.midY), height: Double(b.height))
            }
        }.value
    }
}
