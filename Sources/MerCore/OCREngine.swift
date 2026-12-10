import Foundation
import Vision
import PDFKit
import CoreText
import ImageIO
import AppKit

/// Offline text recognition with Apple's Vision framework.
enum OCREngine {
    struct Line: Sendable, Equatable {
        let text: String
        /// Normalised bounding box, origin bottom-left (Vision's convention, same as PDF space).
        let box: CGRect
    }

    private struct DecodedImageOCR: Sendable {
        let image: CGImage
        let lines: [Line]
    }

    private static let preferredLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR", "fr-FR", "de-DE", "es-ES", "it-IT", "pt-BR", "ru-RU"]

    /// Maximum concurrent Vision recognition tasks per OCR job.
    /// Capped at 4 because `JobCenter` already runs up to two concurrent jobs via `Gate(2)`.
    static var maxConcurrency: Int {
        max(1, min(ProcessInfo.processInfo.activeProcessorCount, 4))
    }

    /// Test seam: invoked at most once when `cachedRecognitionLanguages` is lazily initialized.
    static var _fetchSupportedLanguages: @Sendable () throws -> [String] = {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        return try request.supportedRecognitionLanguages()
    }

    /// Thread-safe one-time cache of preferred recognition languages supported by Vision.
    private static let cachedRecognitionLanguages: [String] = resolveRecognitionLanguages(
        supportedProvider: { try _fetchSupportedLanguages() }
    )

    static func resolveRecognitionLanguages(
        preferred: [String] = preferredLanguages,
        supportedProvider: () throws -> [String]
    ) -> [String] {
        guard let supported = try? supportedProvider() else { return [] }
        let supportedSet = Set(supported)
        return preferred.filter { supportedSet.contains($0) }
    }

    static func recognize(_ image: CGImage) throws -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        if !cachedRecognitionLanguages.isEmpty {
            request.recognitionLanguages = cachedRecognitionLanguages
        }
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let observations = (request.results as? [VNRecognizedTextObservation]) ?? []
        let lines = observations.compactMap { obs -> Line? in
            guard let text = obs.topCandidates(1).first?.string, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return Line(text: text, box: obs.boundingBox)
        }
        // reading order: top to bottom, then left to right (lines within half a line height count as one row)
        return lines.sorted { a, b in
            if abs(a.box.midY - b.box.midY) > min(a.box.height, b.box.height) * 0.5 { return a.box.midY > b.box.midY }
            return a.box.minX < b.box.minX
        }
    }

    static func plainText(_ lines: [Line]) -> String {
        lines.map(\.text).joined(separator: "\n")
    }

    // MARK: Actions

    static func actions() -> [MerAction] {
        var list: [MerAction] = []
        let image = Accept.ext(ImageEngine.rasterExts)
        let pdf = PDFEngine.isPDF

        list.append(MerAction(
            id: "convert.image.ocr-txt", kind: .convert, title: "TXT (OCR)", subtitle: "Recognise text in the picture",
            category: .image, symbol: "text.viewfinder", engine: "Vision", accepts: image,
            work: { inputs, ctx in
                guard let src = CGImageSourceCreateWithURL(inputs[0] as CFURL, nil), let cg = ImageEngine.orientedImage(src) else {
                    throw MerError.failed("Cannot read \(inputs[0].lastPathComponent)")
                }
                let text = plainText(try recognize(cg))
                guard !text.isEmpty else { throw MerError.failed("No text found in this image") }
                let out = OutputNamer.url(for: inputs[0], ext: "txt", suffix: " (OCR)", policy: ctx.policy)
                try text.write(to: out, atomically: true, encoding: .utf8)
                return [out]
            }))

        list.append(MerAction(
            id: "tool.image.ocr-pdf", kind: .tool, title: "Searchable PDF (OCR)", subtitle: "Picture + invisible text layer",
            category: .image, symbol: "doc.text.viewfinder", engine: "Vision", batch: true, accepts: image,
            work: { inputs, ctx in
                var pages = Array<PDFPage?>(repeating: nil, count: inputs.count)
                var textPages = Array<[Line]>(repeating: [], count: inputs.count)
                try await runBounded(
                    count: inputs.count,
                    prepare: { index in inputs[index] },
                    work: { url -> DecodedImageOCR in
                        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                              let cg = ImageEngine.orientedImage(src) else {
                            throw MerError.failed("Cannot read \(url.lastPathComponent)")
                        }
                        try Task.checkCancellation()
                        let lines = try recognize(cg)
                        return DecodedImageOCR(image: cg, lines: lines)
                    },
                    onComplete: { index, decoded, fraction in
                        guard let decoded else { return }
                        guard let page = PDFPage(image: NSImage(cgImage: decoded.image, size: NSSize(width: decoded.image.width, height: decoded.image.height))) else {
                            throw MerError.failed("PDF page failed")
                        }
                        pages[index] = page
                        textPages[index] = decoded.lines
                        ctx.progress(fraction * 0.9)
                    }
                )
                try Task.checkCancellation()
                let doc = PDFDocument()
                for page in pages {
                    if let page { doc.insert(page, at: doc.pageCount) }
                }
                let tmp = try OutputNamer.makeTempDir()
                defer { try? FileManager.default.removeItem(at: tmp) }
                let plain = tmp.appendingPathComponent("plain.pdf")
                guard doc.write(to: plain) else { throw MerError.failed("Cannot write PDF") }
                let out = OutputNamer.url(for: inputs[0], ext: "pdf", suffix: inputs.count > 1 ? " (OCR combined)" : " (OCR)", policy: ctx.policy)
                try addTextLayer(to: plain, lines: textPages, out: out)
                return [out]
            }))

        list.append(MerAction(
            id: "tool.pdf.ocr", kind: .tool, title: "Make Searchable (OCR)", subtitle: "Adds a text layer to scanned PDFs",
            category: .pdf, symbol: "doc.text.viewfinder", engine: "Vision", accepts: pdf,
            work: { inputs, ctx in
                let pages = try await ocrPages(of: inputs[0], progress: { ctx.progress($0 * 0.9) })
                try Task.checkCancellation()
                let out = OutputNamer.url(for: inputs[0], ext: "pdf", suffix: " (OCR)", policy: ctx.policy)
                try addTextLayer(to: inputs[0], lines: pages, out: out)
                return [out]
            }))
        return list
    }

    // MARK: Bounded concurrency helper

    /// Runs `work` across `0..<count` using a sliding-window task group bounded by `maxConcurrency`.
    /// - `prepare` runs sequentially on the coordinator task (safe for non-thread-safe APIs such as PDFKit).
    ///   Returning `nil` skips the worker task for that index and immediately marks it complete.
    /// - `work` runs concurrently on child tasks.
    /// - `onComplete` runs sequentially on the coordinator task as each item finishes, with the item's
    ///   original zero-based index, its result, and monotonically increasing progress in `0.0...1.0`.
    static func runBounded<Input: Sendable, Output: Sendable>(
        count: Int,
        maxConcurrency: Int = OCREngine.maxConcurrency,
        prepare: (Int) throws -> Input?,
        work: @escaping @Sendable (Input) async throws -> Output,
        onComplete: (Int, Output?, Double) throws -> Void
    ) async throws {
        try Task.checkCancellation()
        guard count > 0 else { return }
        let limit = max(1, maxConcurrency)
        var nextIndex = 0
        var inFlight = 0
        var completed = 0

        try await withThrowingTaskGroup(of: (Int, Output).self) { group in
            do {
                while nextIndex < count || inFlight > 0 {
                    while inFlight < limit && nextIndex < count {
                        try Task.checkCancellation()
                        let index = nextIndex
                        nextIndex += 1
                        guard let input = try prepare(index) else {
                            completed += 1
                            try onComplete(index, nil, Double(completed) / Double(count))
                            continue
                        }
                        inFlight += 1
                        group.addTask {
                            try Task.checkCancellation()
                            let output = try await work(input)
                            try Task.checkCancellation()
                            return (index, output)
                        }
                    }
                    guard inFlight > 0 else { break }
                    if let (index, output) = try await group.next() {
                        inFlight -= 1
                        completed += 1
                        try onComplete(index, output, Double(completed) / Double(count))
                    }
                }
            } catch {
                group.cancelAll()
                throw error
            }
        }
    }

    // MARK: PDF helpers

    /// Recognises text on every page of a PDF (rendered at ~200 dpi).
    static func ocrPages(of url: URL, progress: @Sendable (Double) -> Void = { _ in }) async throws -> [[Line]] {
        guard let doc = PDFDocument(url: url), doc.pageCount > 0 else { throw MerError.failed("Cannot open PDF") }
        var result = Array<[Line]>(repeating: [], count: doc.pageCount)
        try await runBounded(
            count: doc.pageCount,
            prepare: { index in
                guard let page = doc.page(at: index) else { return nil }
                return render(page, dpi: 200)
            },
            work: { image in
                try recognize(image)
            },
            onComplete: { index, lines, fraction in
                result[index] = lines ?? []
                progress(fraction)
            }
        )
        return result
    }

    static func render(_ page: PDFPage, dpi: Double) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        let scale = dpi / 72
        let w = Int(bounds.width * scale), h = Int(bounds.height * scale)
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)
        return ctx.makeImage()
    }

    /// Rewrites `source` page by page, keeping the original drawing and adding invisible, selectable text on top.
    static func addTextLayer(to source: URL, lines pages: [[Line]], out: URL) throws {
        guard let doc = CGPDFDocument(source as CFURL) else { throw MerError.failed("Cannot open PDF") }
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data) else { throw MerError.failed("Cannot create PDF") }
        guard let first = doc.page(at: 1) else { throw MerError.failed("Empty PDF") }
        var firstBox = first.getBoxRect(.mediaBox)
        guard let ctx = CGContext(consumer: consumer, mediaBox: &firstBox, nil) else { throw MerError.failed("Cannot create PDF") }

        for n in 1...doc.numberOfPages {
            guard let page = doc.page(at: n) else { continue }
            var box = page.getBoxRect(.mediaBox)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary)
            ctx.saveGState()
            ctx.translateBy(x: -box.minX, y: -box.minY)
            ctx.drawPDFPage(page)
            ctx.restoreGState()

            ctx.setTextDrawingMode(.invisible)
            for line in (n - 1 < pages.count ? pages[n - 1] : []) {
                let rect = CGRect(x: line.box.minX * box.width, y: line.box.minY * box.height,
                                  width: line.box.width * box.width, height: line.box.height * box.height)
                let font = CTFontCreateWithName("Helvetica" as CFString, max(rect.height * 0.8, 4), nil)
                let attributed = NSAttributedString(string: line.text, attributes: [.font: font])
                let ctLine = CTLineCreateWithAttributedString(attributed)
                let natural = CTLineGetTypographicBounds(ctLine, nil, nil, nil)
                ctx.saveGState()
                ctx.textMatrix = CGAffineTransform(scaleX: natural > 0 ? rect.width / CGFloat(natural) : 1, y: 1)
                ctx.textPosition = CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.2)
                CTLineDraw(ctLine, ctx)
                ctx.restoreGState()
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        try (data as Data).write(to: out)
    }
}
