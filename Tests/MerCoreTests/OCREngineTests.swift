import XCTest
import Foundation
import PDFKit
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import MerCore

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

final class OCREngineTests: XCTestCase {

    // MARK: - Helpers

    private func makeTextImage(text: String, width: Int = 800, height: Int = 200) throws -> CGImage {
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw XCTSkip("Could not create CGContext")
        }

        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 48),
            .foregroundColor: NSColor.black,
        ]
        (text as NSString).draw(at: NSPoint(x: 40, y: 70), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()

        guard let image = ctx.makeImage() else {
            throw XCTSkip("Could not make CGImage")
        }
        return image
    }

    private func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            XCTFail("Could not create PNG destination")
            return
        }
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func makeScannedPDF(texts: [String], in dir: URL) throws -> URL {
        let doc = PDFDocument()
        for text in texts {
            let cg = try makeTextImage(text: text)
            let nsImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            guard let page = PDFPage(image: nsImage) else {
                XCTFail("Could not create PDFPage")
                continue
            }
            doc.insert(page, at: doc.pageCount)
        }
        let pdfURL = dir.appendingPathComponent("scanned-\(UUID().uuidString).pdf")
        XCTAssertTrue(doc.write(to: pdfURL))
        return pdfURL
    }

    // MARK: - Bounded task group tests

    func testRunBoundedPreservesOrderWhenCompletingOutOfOrder() async throws {
        let total = 12
        let limit = 4
        var outputs = Array<Int>(repeating: -1, count: total)
        var progressValues: [Double] = []

        let active = LockedBox(0)
        let peakActive = LockedBox(0)

        try await OCREngine.runBounded(
            count: total,
            maxConcurrency: limit,
            prepare: { index in index },
            work: { index async throws -> Int in
                let current = active.withLock { v -> Int in
                    v += 1
                    return v
                }
                peakActive.withLock { peak in
                    if current > peak { peak = current }
                }
                defer {
                    active.withLock { $0 -= 1 }
                }
                // Earlier indices sleep longer so items finish out of order.
                let delayMs = UInt64((total - index) * 15)
                try await Task.sleep(nanoseconds: delayMs * 1_000_000)
                return index * 10
            },
            onComplete: { index, value, fraction in
                outputs[index] = value ?? -1
                progressValues.append(fraction)
            }
        )

        XCTAssertEqual(outputs, (0..<total).map { $0 * 10 })
        XCTAssertEqual(progressValues.count, total)
        for i in 1..<progressValues.count {
            XCTAssertGreaterThan(progressValues[i], progressValues[i - 1], "Progress must increase monotonically")
        }
        XCTAssertEqual(progressValues.last ?? 0, 1.0, accuracy: 1e-9)

        let observedPeak = peakActive.withLock { $0 }
        XCTAssertLessThanOrEqual(observedPeak, limit, "Concurrency must not exceed maxConcurrency")
        XCTAssertGreaterThan(observedPeak, 1, "Work should run concurrently")
    }

    func testRunBoundedSkipsNilPreparedItemsAndReportsMonotonicProgress() async throws {
        let total = 5
        var outputs = Array<String?>(repeating: nil, count: total)
        var progressValues: [Double] = []

        try await OCREngine.runBounded(
            count: total,
            maxConcurrency: 2,
            prepare: { index -> Int? in
                index % 2 == 0 ? index : nil
            },
            work: { index async throws -> String in
                "item-\(index)"
            },
            onComplete: { index, value, fraction in
                outputs[index] = value
                progressValues.append(fraction)
            }
        )

        XCTAssertEqual(outputs, ["item-0", nil, "item-2", nil, "item-4"])
        XCTAssertEqual(progressValues.count, total)
        for i in 1..<progressValues.count {
            XCTAssertGreaterThan(progressValues[i], progressValues[i - 1])
        }
        XCTAssertEqual(progressValues.last ?? 0, 1.0, accuracy: 1e-9)
    }

    func testRunBoundedCancellationThrowsAndStopsPendingWork() async {
        let total = 20
        let limit = 2
        let preparedCount = LockedBox(0)
        let startedCount = LockedBox(0)

        let task = Task {
            try await OCREngine.runBounded(
                count: total,
                maxConcurrency: limit,
                prepare: { index in
                    preparedCount.withLock { $0 += 1 }
                    return index
                },
                work: { _ async throws -> Int in
                    startedCount.withLock { $0 += 1 }
                    try await Task.sleep(nanoseconds: 5_000_000_000)
                    return 0
                },
                onComplete: { _, _, _ in }
            )
        }

        // Wait until the initial concurrency window has started.
        while startedCount.withLock({ $0 }) < limit {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        task.cancel()

        do {
            try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let prepared = preparedCount.withLock { $0 }
        XCTAssertLessThanOrEqual(prepared, limit, "Pending items should not be prepared after cancellation")
    }

    // MARK: - Language caching tests

    func testResolveRecognitionLanguagesFiltersInPreferredOrder() {
        let resolved = OCREngine.resolveRecognitionLanguages(
            preferred: ["zh-Hans", "en-US", "ja-JP", "de-DE"],
            supportedProvider: { ["de-DE", "en-US", "fr-FR"] }
        )
        XCTAssertEqual(resolved, ["en-US", "de-DE"])

        struct DummyError: Error {}
        let fallback = OCREngine.resolveRecognitionLanguages(
            preferred: ["en-US"],
            supportedProvider: { throw DummyError() }
        )
        XCTAssertEqual(fallback, [])
    }

    func testSupportedRecognitionLanguagesInvokedAtMostOnce() throws {
        let invocations = LockedBox(0)
        let original = OCREngine._fetchSupportedLanguages
        OCREngine._fetchSupportedLanguages = {
            invocations.withLock { $0 += 1 }
            return try original()
        }
        defer { OCREngine._fetchSupportedLanguages = original }

        let image = try makeTextImage(text: "CACHE TEST 1234")
        for _ in 0..<4 {
            let lines = try OCREngine.recognize(image)
            XCTAssertFalse(lines.isEmpty)
        }

        XCTAssertLessThanOrEqual(
            invocations.withLock { $0 },
            1,
            "supportedRecognitionLanguages() should be invoked at most once per process"
        )
    }

    // MARK: - End-to-end Vision OCR tests

    func testOCRPagesMonotonicProgressAndExactPageOrder() async throws {
        let tmp = try OutputNamer.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let tokens = ["ALPHA", "BRAVO", "CHARLIE", "DELTA"]
        let pdfURL = try makeScannedPDF(texts: tokens.map { "PAGE \($0) 2048" }, in: tmp)

        let progressBox = LockedBox<[Double]>([])
        let pages = try await OCREngine.ocrPages(of: pdfURL) { value in
            progressBox.withLock { $0.append(value) }
        }

        XCTAssertEqual(pages.count, tokens.count)
        for (index, token) in tokens.enumerated() {
            let text = OCREngine.plainText(pages[index]).uppercased()
            XCTAssertTrue(text.contains(token), "Page \(index) expected \(token), got: \(text)")
        }

        let progress = progressBox.withLock { $0 }
        XCTAssertEqual(progress.count, tokens.count)
        for i in 1..<progress.count {
            XCTAssertGreaterThan(progress[i], progress[i - 1], "Progress must increase monotonically")
        }
        XCTAssertEqual(progress.last ?? 0, 1.0, accuracy: 1e-9)
    }

    func testOCRPagesCancellationThrowsCancellationError() async throws {
        let tmp = try OutputNamer.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let pdfURL = try makeScannedPDF(texts: ["ONE", "TWO", "THREE", "FOUR"], in: tmp)
        let task = Task {
            try await OCREngine.ocrPages(of: pdfURL)
        }
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testBatchImageOCRPDFPreservesOrderAndProgressScale() async throws {
        let tmp = try OutputNamer.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let tokens = ["FIRST", "SECOND", "THIRD"]
        var inputs: [URL] = []
        for (idx, token) in tokens.enumerated() {
            let img = try makeTextImage(text: "IMAGE \(token) \(idx + 1)")
            let url = tmp.appendingPathComponent("img-\(idx).png")
            try writePNG(img, to: url)
            inputs.append(url)
        }

        guard let action = ActionRegistry.shared.action(id: "tool.image.ocr-pdf") else {
            XCTFail("tool.image.ocr-pdf action not registered")
            return
        }

        let progressBox = LockedBox<[Double]>([])
        let ctx = RunContext(policy: OutputPolicy(directory: tmp)) { p in
            progressBox.withLock { $0.append(p) }
        }

        let outputs = try await action.work(inputs, ctx)
        XCTAssertEqual(outputs.count, 1)

        guard let doc = PDFDocument(url: outputs[0]) else {
            XCTFail("Could not open output searchable PDF")
            return
        }
        XCTAssertEqual(doc.pageCount, tokens.count)
        for (idx, token) in tokens.enumerated() {
            let pageText = (doc.page(at: idx)?.string ?? "").uppercased()
            XCTAssertTrue(pageText.contains(token), "PDF page \(idx) expected \(token), got: \(pageText)")
        }

        let progress = progressBox.withLock { $0 }
        XCTAssertEqual(progress.count, tokens.count)
        for i in 1..<progress.count {
            XCTAssertGreaterThan(progress[i], progress[i - 1])
        }
        XCTAssertEqual(progress.last ?? 0, 0.9, accuracy: 1e-9)
    }
}
