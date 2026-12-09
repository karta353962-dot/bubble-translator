import Vision
import CoreGraphics

struct OCRLine {
    let text: String
    /// 正規化座標（0…1），左上原點
    let box: CGRect
    let confidence: Float
}

/// Apple Vision 韓文 OCR（裝置端、免費）。
final class VisionOCR {
    var recognitionLevel: VNRequestTextRecognitionLevel = .accurate

    static func logSupportedLanguages() {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let languages = (try? request.supportedRecognitionLanguages()) ?? []
        DebugLog.log("Vision OCR languages: \(languages.joined(separator: ",")) koSupported=\(languages.contains("ko-KR"))")
    }

    func recognize(_ image: CGImage) throws -> [OCRLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = recognitionLevel
        request.recognitionLanguages = ["ko-KR", "en-US"]
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])

        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let b = observation.boundingBox   // Vision：左下原點
            return OCRLine(text: candidate.string,
                           box: CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height),
                           confidence: candidate.confidence)
        }
    }
}
