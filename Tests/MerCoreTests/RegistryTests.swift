import Foundation
import XCTest
@testable import MerCore

final class RegistryTests: XCTestCase {
    func testAcceptExtMatchesRegularFilesAndCompoundExtensions() throws {
        let dir = try OutputNamer.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let png = dir.appendingPathComponent("photo.png")
        let upperJpg = dir.appendingPathComponent("PHOTO.JPG")
        let tarGz = dir.appendingPathComponent("archive.tar.gz")
        XCTAssertTrue(FileManager.default.createFile(atPath: png.path, contents: Data()))
        XCTAssertTrue(FileManager.default.createFile(atPath: upperJpg.path, contents: Data()))
        XCTAssertTrue(FileManager.default.createFile(atPath: tarGz.path, contents: Data()))

        XCTAssertTrue(Accept.ext(["png"])(FileMetadata(url: png)))
        XCTAssertTrue(Accept.ext(["jpg"])(FileMetadata(url: upperJpg)))
        XCTAssertTrue(Accept.ext(["tar.gz"])(FileMetadata(url: tarGz)))
    }

    func testAcceptExtRejectsDirectoriesWithMatchingExtensions() throws {
        let dir = try OutputNamer.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pngDir = dir.appendingPathComponent("archive.png", isDirectory: true)
        let tarGzDir = dir.appendingPathComponent("bundle.tar.gz", isDirectory: true)
        try FileManager.default.createDirectory(at: pngDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tarGzDir, withIntermediateDirectories: true)

        XCTAssertFalse(Accept.ext(["png"])(FileMetadata(url: pngDir)))
        XCTAssertFalse(Accept.ext(["tar.gz"])(FileMetadata(url: tarGzDir)))
    }

    func testAcceptExtRejectsNonMatchingExtensions() throws {
        let dir = try OutputNamer.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let txtFile = dir.appendingPathComponent("notes.txt")
        let txtDir = dir.appendingPathComponent("folder.txt", isDirectory: true)
        XCTAssertTrue(FileManager.default.createFile(atPath: txtFile.path, contents: Data()))
        try FileManager.default.createDirectory(at: txtDir, withIntermediateDirectories: true)

        let nonexistent = dir.appendingPathComponent("missing.txt")

        let pngAccept = Accept.ext(["png"])
        XCTAssertFalse(pngAccept(FileMetadata(url: txtFile)))
        XCTAssertFalse(pngAccept(FileMetadata(url: txtDir)))
        XCTAssertFalse(pngAccept(FileMetadata(url: nonexistent)))
    }

    func testFilteringBaseActionsByKindMatchesRegistryKindQuery() throws {
        let dir = try OutputNamer.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let png = dir.appendingPathComponent("sample.png")
        XCTAssertTrue(FileManager.default.createFile(atPath: png.path, contents: Data()))

        let all = ActionRegistry.shared.actions(for: [png], rankByUsage: false)
        let converts = ActionRegistry.shared.actions(for: [png], kind: .convert, rankByUsage: false)
        let tools = ActionRegistry.shared.actions(for: [png], kind: .tool, rankByUsage: false)

        XCTAssertFalse(all.isEmpty)
        XCTAssertEqual(all.filter { $0.kind == .convert }.map(\.id), converts.map(\.id))
        XCTAssertEqual(all.filter { $0.kind == .tool }.map(\.id), tools.map(\.id))
    }
}
