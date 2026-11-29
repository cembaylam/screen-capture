import AppKit
import Vision

nonisolated enum TextRecognizer {
    /// Recognizes text (and QR/barcode payloads) in the image. Runs off the main thread.
    static func recognize(_ image: CGImage) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let text = VNRecognizeTextRequest()
                text.recognitionLevel = .accurate
                text.usesLanguageCorrection = true
                text.automaticallyDetectsLanguage = true
                let codes = VNDetectBarcodesRequest()

                let handler = VNImageRequestHandler(cgImage: image, options: [:])
                try? handler.perform([text, codes])

                var lines: [String] = (codes.results ?? []).compactMap { $0.payloadStringValue }
                lines += (text.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                continuation.resume(returning: lines.joined(separator: "\n"))
            }
        }
    }
}

enum OCRAction {
    static func recognizeAndCopy(_ image: CGImage) {
        Task {
            let text = await TextRecognizer.recognize(image)
            if text.isEmpty {
                Toast.show("No text found")
            } else {
                Clipboard.copyText(text)
                Toast.show("Copied \(text.count) characters")
            }
        }
    }
}
