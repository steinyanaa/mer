import Foundation
import XCTest
@testable import MerCore

final class ActionRegistryPerformanceTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = try OutputNamer.makeTempDir()
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func makeFile(_ name: String) throws -> URL {
        let url = tempDir.appendingPathComponent(name)
        try Data("test".utf8).write(to: url)
        return url
    }

    private func makeDir(_ name: String) throws -> URL {
        let url = tempDir.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - FileMetadata

    func testFileMetadataComputesExtensionAndDirectoryFlag() throws {
        let png = try makeFile("Photo.PNG")
        let tarGz = try makeFile("archive.tar.gz")
        let tarBz2 = try makeFile("ARCHIVE.TAR.BZ2")
        let tarXz = try makeFile("bundle.tar.xz")
        let noExt = try makeFile("README")
        let dirWithExt = try makeDir("folder.pdf")

        let pngMeta = FileMetadata(url: png)
        XCTAssertEqual(pngMeta.url, png)
        XCTAssertEqual(pngMeta.fullExt, "png")
        XCTAssertFalse(pngMeta.isDirectory)

        XCTAssertEqual(FileMetadata(url: tarGz).fullExt, "tar.gz")
        XCTAssertFalse(FileMetadata(url: tarGz).isDirectory)

        XCTAssertEqual(FileMetadata(url: tarBz2).fullExt, "tar.bz2")
        XCTAssertEqual(FileMetadata(url: tarXz).fullExt, "tar.xz")
        XCTAssertEqual(FileMetadata(url: noExt).fullExt, "")

        let dirMeta = FileMetadata(url: dirWithExt)
        XCTAssertEqual(dirMeta.fullExt, "pdf")
        XCTAssertTrue(dirMeta.isDirectory)
    }

    // MARK: - O(files) metadata computation

    func testActionsForURLsComputesMetadataOncePerFile() throws {
        let fileCount = 50
        let urls = try (0..<fileCount).map { try makeFile("img_\($0).png") }
        let registry = ActionRegistry.shared
        XCTAssertGreaterThan(registry.all.count, 10, "Expected registered actions in ActionRegistry")

        var providerCalls = 0
        let actions = registry.actions(for: urls, kind: nil, rankByUsage: false) { url in
            providerCalls += 1
            return FileMetadata(url: url)
        }

        XCTAssertEqual(providerCalls, fileCount, "Expected exactly one FileMetadata computation per input URL (O(files))")
        XCTAssertFalse(actions.isEmpty)
    }

    func testPredicatesHonorPrecomputedFileMetadataInsteadOfDiskStat() throws {
        // Real directory on disk, but FileMetadata reports isDirectory = false.
        let realDir = try makeDir("pretend.pdf")
        // Real file on disk, but FileMetadata reports isDirectory = true.
        let realFile = try makeFile("pretend_dir.pdf")

        let registry = ActionRegistry.shared

        let asFile = registry.actions(for: [realDir], kind: nil, rankByUsage: false) { url in
            FileMetadata(url: url, fullExt: "pdf", isDirectory: false)
        }
        XCTAssertTrue(asFile.contains { $0.id == "convert.pdf.png" },
                      "Predicates must honor FileMetadata.isDirectory == false")

        let asDir = registry.actions(for: [realFile], kind: nil, rankByUsage: false) { url in
            FileMetadata(url: url, fullExt: "pdf", isDirectory: true)
        }
        XCTAssertFalse(asDir.contains { $0.id == "convert.pdf.png" },
                       "Predicates must honor FileMetadata.isDirectory == true without re-statting disk")
        XCTAssertTrue(asDir.contains { $0.id == "tool.archive.pack-zip" },
                      "Directory metadata should still match non-archive pack actions")
    }

    // MARK: - Partitioning, ordering, and deduplication equivalence

    func testPartitioningKindNilMatchesPerKindLookup() throws {
        let pngs = try [makeFile("a.png"), makeFile("b.png")]
        let pdf = try [makeFile("doc.pdf")]
        let archive = try [makeFile("bundle.tar.gz")]
        let dir = try [makeDir("folder.png")]
        let mixed = [pngs[0], pdf[0]]

        let registry = ActionRegistry.shared
        for selection in [pngs, pdf, archive, dir, mixed] {
            for rankByUsage in [false, true] {
                let all = registry.actions(for: selection, kind: nil, rankByUsage: rankByUsage)
                let converts = registry.actions(for: selection, kind: .convert, rankByUsage: rankByUsage)
                let tools = registry.actions(for: selection, kind: .tool, rankByUsage: rankByUsage)

                XCTAssertEqual(all.filter { $0.kind == .convert }.map(\.id), converts.map(\.id))
                XCTAssertEqual(all.filter { $0.kind == .tool }.map(\.id), tools.map(\.id))
            }
        }
    }

    func testDeduplicationAndRegistrationOrderPreservedAcrossKinds() throws {
        let noop: @Sendable ([URL], RunContext) async throws -> [URL] = { _, _ in [] }
        let anyFile: @Sendable (FileMetadata) -> Bool = { !$0.isDirectory }
        let custom = ActionRegistry(actions: [
            MerAction(id: "convert.first", kind: .convert, title: "PDF", category: .document, engine: "Native", accepts: anyFile, work: noop),
            MerAction(id: "convert.dup", kind: .convert, title: "PDF", category: .document, engine: "External", accepts: anyFile, work: noop),
            MerAction(id: "tool.same-title", kind: .tool, title: "PDF", category: .document, engine: "Native", accepts: anyFile, work: noop),
            MerAction(id: "tool.second", kind: .tool, title: "Optimize", category: .document, engine: "Native", accepts: anyFile, work: noop),
        ])

        let file = try makeFile("note.txt")
        let all = custom.actions(for: [file], kind: nil, rankByUsage: false)
        let converts = custom.actions(for: [file], kind: .convert, rankByUsage: false)
        let tools = custom.actions(for: [file], kind: .tool, rankByUsage: false)

        XCTAssertEqual(all.map(\.id), ["convert.first", "tool.same-title", "tool.second"])
        XCTAssertEqual(converts.map(\.id), ["convert.first"])
        XCTAssertEqual(tools.map(\.id), ["tool.same-title", "tool.second"])
        XCTAssertEqual(all.filter { $0.kind == .convert }.map(\.id), converts.map(\.id))
        XCTAssertEqual(all.filter { $0.kind == .tool }.map(\.id), tools.map(\.id))
    }

    // MARK: - Predicate equivalence across all 9 engine files

    func testEnginePredicatesForFilesDirectoriesCompoundsAndMixedSelections() throws {
        // PDFEngine
        let pdfFile = FileMetadata(url: try makeFile("a.pdf"))
        let pdfDir = FileMetadata(url: try makeDir("d.pdf"))
        XCTAssertTrue(PDFEngine.isPDF(pdfFile))
        XCTAssertFalse(PDFEngine.isPDF(pdfDir))

        // ImageEngine
        let imageActions = ImageEngine.actions()
        let jpgMeta = FileMetadata(url: try makeFile("pic.jpeg"))
        let pngMeta = FileMetadata(url: try makeFile("pic.png"))
        let svgMeta = FileMetadata(url: try makeFile("vec.svg"))
        let pngDir = FileMetadata(url: try makeDir("dir.png"))

        if let toJpg = imageActions.first(where: { $0.id == "convert.image.jpg" }) {
            XCTAssertFalse(toJpg.accepts(jpgMeta), "jpeg should not convert to jpg")
            XCTAssertTrue(toJpg.accepts(pngMeta))
            XCTAssertTrue(toJpg.accepts(svgMeta))
            XCTAssertFalse(toJpg.accepts(pngDir))
        }
        if let resize50 = imageActions.first(where: { $0.id == "tool.image.resize50" }) {
            XCTAssertTrue(resize50.accepts(pngMeta))
            XCTAssertFalse(resize50.accepts(svgMeta), "svg is not in rasterExts")
            XCTAssertFalse(resize50.accepts(pngDir))
        }

        // AudioEngine
        let audioActions = AudioEngine.actions()
        let aifMeta = FileMetadata(url: try makeFile("track.aif"))
        let mp3Meta = FileMetadata(url: try makeFile("track.mp3"))
        let mp3Dir = FileMetadata(url: try makeDir("dir.mp3"))
        let toAiff = try XCTUnwrap(audioActions.first { $0.id == "convert.audio.aiff" })
        XCTAssertFalse(toAiff.accepts(aifMeta), "aif should not convert to aiff")
        XCTAssertTrue(toAiff.accepts(mp3Meta))
        XCTAssertFalse(toAiff.accepts(mp3Dir))

        // DataEngine
        let dataActions = DataEngine.actions()
        let csvMeta = FileMetadata(url: try makeFile("table.csv"))
        let csvDir = FileMetadata(url: try makeDir("dir.csv"))
        let toCsv = try XCTUnwrap(dataActions.first { $0.id == "convert.sheet.csv" })
        let toJson = try XCTUnwrap(dataActions.first { $0.id == "convert.sheet.json" })
        XCTAssertFalse(toCsv.accepts(csvMeta))
        XCTAssertTrue(toJson.accepts(csvMeta))
        XCTAssertFalse(toJson.accepts(csvDir))

        // DocumentEngine
        let docActions = DocumentEngine.actions()
        let htmMeta = FileMetadata(url: try makeFile("page.htm"))
        let mdMeta = FileMetadata(url: try makeFile("readme.markdown"))
        let mdDir = FileMetadata(url: try makeDir("dir.md"))
        let toHtml = try XCTUnwrap(docActions.first { $0.id == "convert.document.html" })
        let toMd = try XCTUnwrap(docActions.first { $0.id == "convert.document.md" })
        let toPdf = try XCTUnwrap(docActions.first { $0.id == "convert.document.pdf" })
        XCTAssertFalse(toHtml.accepts(htmMeta), "htm should not convert to html")
        XCTAssertFalse(toMd.accepts(mdMeta), "markdown should not convert to md")
        XCTAssertTrue(toPdf.accepts(mdMeta))
        XCTAssertFalse(toPdf.accepts(mdDir))

        // SubtitleEngine
        let subActions = SubtitleEngine.actions()
        let srtMeta = FileMetadata(url: try makeFile("movie.srt"))
        let srtDir = FileMetadata(url: try makeDir("dir.srt"))
        let toSrt = try XCTUnwrap(subActions.first { $0.id == "convert.subtitle.srt" })
        let toVtt = try XCTUnwrap(subActions.first { $0.id == "convert.subtitle.vtt" })
        XCTAssertFalse(toSrt.accepts(srtMeta))
        XCTAssertTrue(toVtt.accepts(srtMeta))
        XCTAssertFalse(toVtt.accepts(srtDir))

        // ArchiveEngine (including compound extensions tar.gz, tar.bz2, tar.xz)
        let tarGzMeta = FileMetadata(url: try makeFile("a.tar.gz"))
        let tgzMeta = FileMetadata(url: try makeFile("a.tgz"))
        let tarBz2Meta = FileMetadata(url: try makeFile("a.tar.bz2"))
        let tarXzMeta = FileMetadata(url: try makeFile("a.tar.xz"))
        let tarGzDir = FileMetadata(url: try makeDir("d.tar.gz"))
        XCTAssertTrue(ArchiveEngine.isArchive(tarGzMeta))
        XCTAssertTrue(ArchiveEngine.isArchive(tarBz2Meta))
        XCTAssertTrue(ArchiveEngine.isArchive(tarXzMeta))
        XCTAssertFalse(ArchiveEngine.isArchive(tarGzDir))

        let archiveActions = ArchiveEngine.actions()
        let toTarGz = try XCTUnwrap(archiveActions.first { $0.id == "convert.archive.tar.gz" })
        XCTAssertFalse(toTarGz.accepts(tarGzMeta))
        XCTAssertFalse(toTarGz.accepts(tgzMeta), "tgz should not convert to tar.gz")
        XCTAssertTrue(toTarGz.accepts(tarBz2Meta))
        XCTAssertTrue(toTarGz.accepts(tarXzMeta))
        XCTAssertFalse(toTarGz.accepts(tarGzDir))

        let packZip = try XCTUnwrap(archiveActions.first { $0.id == "tool.archive.pack-zip" })
        XCTAssertFalse(packZip.accepts(tarGzMeta))
        XCTAssertTrue(packZip.accepts(tarGzDir))
        XCTAssertTrue(packZip.accepts(pngMeta))

        // RecipeEngine (using system "sh" so it works regardless of optional tools)
        let recipe = Recipe(
            id: "test.recipe.convert", title: "Test", subtitle: nil,
            kind: .convert, category: .file, symbol: nil,
            inputs: ["txt", "md"], output: "txt", requires: "sh",
            command: ["sh", "-c", "true"], params: nil, collect: false,
            batch: false, suffix: nil, accepts: nil
        )
        if let recipeAction = RecipeEngine.action(for: recipe) {
            let txtMeta = FileMetadata(url: try makeFile("a.txt"))
            XCTAssertFalse(recipeAction.accepts(txtMeta), "convert recipe excludes same output ext")
            XCTAssertTrue(recipeAction.accepts(mdMeta))
            XCTAssertFalse(recipeAction.accepts(mdDir))
        }

        // OfficeBridge (when any iWork app is installed, verify directory rejection)
        for action in OfficeBridge.actions() {
            XCTAssertFalse(action.accepts(pdfDir))
            XCTAssertFalse(action.accepts(pngDir))
        }

        // Accept.ext helper (used by VideoEngine, OCREngine, AudioEngine, ImageEngine)
        let mp4Accept = Accept.ext(["mp4", "mov"])
        XCTAssertTrue(mp4Accept(FileMetadata(url: try makeFile("clip.mp4"))))
        XCTAssertFalse(mp4Accept(FileMetadata(url: try makeDir("clip.mp4"))))
        XCTAssertFalse(mp4Accept(pngMeta))

        // Mixed selection: png + pdf should exclude image-only and pdf-only actions, keeping archive pack actions
        let mixedActions = ActionRegistry.shared.actions(for: [pngMeta.url, pdfFile.url], kind: nil, rankByUsage: false)
        XCTAssertFalse(mixedActions.contains { $0.id == "convert.pdf.png" })
        XCTAssertTrue(mixedActions.contains { $0.id == "tool.archive.pack-zip" })
        XCTAssertTrue(mixedActions.contains { $0.id == "tool.archive.pack-together" })
    }

    // MARK: - Regression checks for MerApp caching

    func testPaletteAndWheelDoNotRequeryRegistryOnInteraction() throws {
        let testsDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let repoRoot = testsDir.deletingLastPathComponent().deletingLastPathComponent()

        let paletteSource = try String(contentsOf: repoRoot.appendingPathComponent("Sources/MerApp/Palette.swift"), encoding: .utf8)
        let wheelSource = try String(contentsOf: repoRoot.appendingPathComponent("Sources/MerApp/Wheel.swift"), encoding: .utf8)

        // PaletteModel.move(_:) must not query ActionRegistry.actions(for:)
        let moveBody = try XCTUnwrap(extractFunctionBody(named: "func move(", in: paletteSource))
        XCTAssertFalse(moveBody.contains("actions(for:"), "PaletteModel.move(_:) must not trigger an action lookup")

        // PaletteModel.chooseSelected() must not query ActionRegistry.actions(for:)
        let chooseBody = try XCTUnwrap(extractFunctionBody(named: "func chooseSelected(", in: paletteSource))
        XCTAssertFalse(chooseBody.contains("actions(for:"), "PaletteModel.chooseSelected() must not trigger an action lookup")

        // PaletteView.header must use cached model.fileIcon instead of NSWorkspace.shared.icon
        let headerBody = try XCTUnwrap(extractFunctionBody(named: "private var header:", in: paletteSource))
        XCTAssertFalse(headerBody.contains("NSWorkspace.shared.icon"), "PaletteView.header must read cached model.fileIcon")

        // WheelController.setLayer(_:) must not query ActionRegistry.actions(for:)
        let setLayerBody = try XCTUnwrap(extractFunctionBody(named: "func setLayer(", in: wheelSource))
        XCTAssertFalse(setLayerBody.contains("actions(for:"), "WheelController.setLayer(_:) must serve from cached session arrays")
    }

    private func extractFunctionBody(named signature: String, in source: String) -> String? {
        guard let start = source.range(of: signature)?.lowerBound else { return nil }
        guard let openBrace = source[start...].firstIndex(of: "{") else { return nil }
        var depth = 0
        var idx = openBrace
        while idx < source.endIndex {
            let ch = source[idx]
            if ch == "{" { depth += 1 }
            else if ch == "}" {
                depth -= 1
                if depth == 0 {
                    return String(source[start...idx])
                }
            }
            idx = source.index(after: idx)
        }
        return nil
    }

    // MARK: - Repeatable Multi-File Benchmark

    func testMultiFileLookupBenchmark() throws {
        let fileCount = 100
        let urls = try (0..<fileCount).map { try makeFile("photo_\($0).png") }
        let registry = ActionRegistry.shared
        let allActions = registry.all
        let iterations = 10

        // Baseline: O(actions x files) synchronous URL.isDirectory + URL.fullExt checks
        let baselineStart = Date().timeIntervalSinceReferenceDate
        var baselineMatched = 0
        for _ in 0..<iterations {
            for action in allActions {
                if urls.count < action.minFiles { continue }
                let ok = urls.allSatisfy { url in
                    // Replicates pre-optimization per-action URL.isDirectory + URL.fullExt evaluation
                    let meta = FileMetadata(url: url)
                    return action.accepts(meta)
                }
                if ok { baselineMatched += 1 }
            }
        }
        let baselineElapsedMs = (Date().timeIntervalSinceReferenceDate - baselineStart) * 1000.0

        // Optimized: O(files) precomputed FileMetadata via ActionRegistry.actions(for:)
        let optimizedStart = Date().timeIntervalSinceReferenceDate
        var optimizedCount = 0
        for _ in 0..<iterations {
            optimizedCount += registry.actions(for: urls, kind: nil, rankByUsage: false).count
        }
        let optimizedElapsedMs = (Date().timeIntervalSinceReferenceDate - optimizedStart) * 1000.0

        XCTAssertGreaterThan(baselineMatched, 0)
        XCTAssertGreaterThan(optimizedCount, 0)
        XCTAssertLessThan(optimizedElapsedMs, baselineElapsedMs,
                          "Precomputed FileMetadata lookup (\(optimizedElapsedMs) ms) should be faster than O(actions x files) baseline (\(baselineElapsedMs) ms)")
    }
}
