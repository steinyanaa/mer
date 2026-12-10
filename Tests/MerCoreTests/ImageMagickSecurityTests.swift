import Foundation
import XCTest
@testable import MerCore

final class ImageMagickSecurityTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mer-im-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    func testPolicyXMLBlocksDangerousCodersDelegatesAndCapsResources() throws {
        let supportDir = tempDir.appendingPathComponent("support", isDirectory: true)
        let policyDir = try ImageMagickSecurity.policyDirectory(baseDirectory: supportDir)
        let policyFile = policyDir.appendingPathComponent("policy.xml")

        XCTAssertTrue(FileManager.default.fileExists(atPath: policyFile.path))
        let xml = try String(contentsOf: policyFile, encoding: .utf8)

        let requiredBlockedCoders = [
            "HTTPS", "HTTP", "FTP", "MVG", "MSL", "TEXT", "LABEL", "CAPTION",
            "EPHEMERAL", "URL", "INFO", "SHOW", "WIN", "XPS", "PATTERN",
        ]
        for coder in requiredBlockedCoders {
            XCTAssertTrue(
                xml.contains(#"<policy domain="coder" rights="none" pattern="\#(coder)"/>"#),
                "policy.xml must block coder \(coder)"
            )
        }

        for delegate in ["https", "http", "ftp"] {
            XCTAssertTrue(
                xml.contains(#"<policy domain="delegate" rights="none" pattern="\#(delegate)"/>"#),
                "policy.xml must block delegate \(delegate)"
            )
        }

        XCTAssertTrue(xml.contains(#"<policy domain="path" rights="none" pattern="@*"/>"#))

        for resource in ["memory", "map", "area", "disk", "time"] {
            XCTAssertTrue(
                xml.contains(#"<policy domain="resource" name="\#(resource)""#),
                "policy.xml must cap resource \(resource)"
            )
        }

        let env = try ImageMagickSecurity.environment(baseDirectory: supportDir)
        XCTAssertEqual(env["MAGICK_CONFIGURE_PATH"], policyDir.path)
    }

    func testCoderMappingForAcceptedExtensions() throws {
        let cases: [(String, String)] = [
            ("sample.png", "png"),
            ("sample.jpg", "jpeg"),
            ("sample.jpeg", "jpeg"),
            ("sample.webp", "webp"),
            ("sample.ico", "ico"),
            ("sample.psd", "psd"),
            ("sample.xcf", "xcf"),
            ("sample.jxl", "jxl"),
            ("sample.svg", "svg"),
            ("sample.eps", "eps"),
        ]
        for (name, expected) in cases {
            let url = tempDir.appendingPathComponent(name)
            try Data().write(to: url)
            XCTAssertEqual(try ImageMagickSecurity.coder(for: url), expected, "unexpected coder for \(name)")
        }

        let pdfAI = tempDir.appendingPathComponent("artwork-pdf.ai")
        try Data("%PDF-1.5\n%test\n".utf8).write(to: pdfAI)
        XCTAssertEqual(try ImageMagickSecurity.coder(for: pdfAI), "pdf")

        let epsAI = tempDir.appendingPathComponent("artwork-eps.ai")
        try Data("%!PS-Adobe-3.0\n%%BoundingBox: 0 0 10 10\n".utf8).write(to: epsAI)
        XCTAssertEqual(try ImageMagickSecurity.coder(for: epsAI), "eps")

        let spoofedAI = tempDir.appendingPathComponent("spoofed.ai")
        try Data("push graphic-context\n".utf8).write(to: spoofedAI)
        XCTAssertEqual(try ImageMagickSecurity.coder(for: spoofedAI), "pdf")

        let unsupported = tempDir.appendingPathComponent("evil.mvg")
        try Data("push graphic-context\n".utf8).write(to: unsupported)
        XCTAssertThrowsError(try ImageMagickSecurity.coder(for: unsupported))
    }

    func testSpecialFilenamesAreStagedBeforePrefixing() throws {
        let stageDir = tempDir.appendingPathComponent("stage", isDirectory: true)
        try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)

        let normal = tempDir.appendingPathComponent("clean.png")
        try Data("png".utf8).write(to: normal)
        XCTAssertFalse(ImageMagickSecurity.needsStaging(path: normal.path))
        XCTAssertEqual(
            try ImageMagickSecurity.pinnedInput(for: normal, tempDir: stageDir),
            "png:\(normal.path)"
        )

        let specialNames = [
            "mvg:evil.png",
            "frame[0].png",
            "weird]name.png",
            "@indirect.png",
            "-leading-dash.png",
        ]
        for (idx, name) in specialNames.enumerated() {
            let file = tempDir.appendingPathComponent(name)
            try Data("png-\(idx)".utf8).write(to: file)
            XCTAssertTrue(ImageMagickSecurity.needsStaging(path: file.path), "expected staging for \(name)")
            let pinned = try ImageMagickSecurity.pinnedInput(for: file, tempDir: stageDir, index: idx)
            XCTAssertTrue(pinned.hasPrefix("png:\(stageDir.path)/input-\(idx).png"), "got \(pinned)")
            let stagedPath = String(pinned.dropFirst("png:".count))
            XCTAssertTrue(FileManager.default.fileExists(atPath: stagedPath))
        }
    }

    func testRecipeEnginePrepareInvocationPinsCodersAndSetsPolicyEnv() throws {
        let supportDir = tempDir.appendingPathComponent("support", isDirectory: true)
        let workTempDir = tempDir.appendingPathComponent("tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: workTempDir, withIntermediateDirectories: true)

        let magickICO = try XCTUnwrap(BuiltinRecipes.magick.first { $0.id == "magick.ico" })
        let specialPNG = tempDir.appendingPathComponent("-bad[0]:@file.png")
        try Data("fake".utf8).write(to: specialPNG)
        let finalOut = tempDir.appendingPathComponent("-bad[0]:@file.ico")

        let invocation = try RecipeEngine.prepareInvocation(
            magickICO,
            tool: "/opt/homebrew/bin/magick",
            files: [specialPNG],
            ctx: RunContext(),
            tempDir: workTempDir,
            finalOut: finalOut,
            supportDirectory: supportDir
        )

        let expectedPolicyDir = supportDir.appendingPathComponent("ImageMagick", isDirectory: true).path
        XCTAssertEqual(invocation.env?["MAGICK_CONFIGURE_PATH"], expectedPolicyDir)
        XCTAssertTrue(invocation.args.contains("png:\(workTempDir.path)/input-0.png[0]"))
        XCTAssertEqual(invocation.stagedOutput, workTempDir.appendingPathComponent("out.ico"))
        XCTAssertEqual(invocation.args.last, workTempDir.appendingPathComponent("out.ico").path)

        let magickXCF = try XCTUnwrap(BuiltinRecipes.magick.first { $0.id == "magick.png.xcf" })
        let cleanXCF = tempDir.appendingPathComponent("layers.xcf")
        try Data("xcf".utf8).write(to: cleanXCF)
        let xcfOut = tempDir.appendingPathComponent("layers.png")
        let xcfInvocation = try RecipeEngine.prepareInvocation(
            magickXCF,
            tool: "/opt/homebrew/bin/magick",
            files: [cleanXCF],
            ctx: RunContext(),
            tempDir: workTempDir,
            finalOut: xcfOut,
            supportDirectory: supportDir
        )
        XCTAssertEqual(xcfInvocation.env?["MAGICK_CONFIGURE_PATH"], expectedPolicyDir)
        XCTAssertTrue(xcfInvocation.args.contains("xcf:\(cleanXCF.path)"))
        XCTAssertNil(xcfInvocation.stagedOutput)

        // Non-ImageMagick recipes remain unaffected.
        let gsRecipe = try XCTUnwrap(BuiltinRecipes.magick.first { $0.id == "gs.eps-ai-pdf" })
        let epsFile = tempDir.appendingPathComponent("vector.eps")
        try Data("%!PS-Adobe-3.0\n".utf8).write(to: epsFile)
        let pdfOut = tempDir.appendingPathComponent("vector.pdf")
        let gsInvocation = try RecipeEngine.prepareInvocation(
            gsRecipe,
            tool: "/opt/homebrew/bin/gs",
            files: [epsFile],
            ctx: RunContext(),
            tempDir: workTempDir,
            finalOut: pdfOut,
            supportDirectory: supportDir
        )
        XCTAssertNil(gsInvocation.env)
        XCTAssertTrue(gsInvocation.args.contains(epsFile.path))
        XCTAssertNil(gsInvocation.stagedOutput)
    }

    func testSpoofedMVGWithPNGExtensionIsRejectedByMagick() async throws {
        guard Tooling.find("magick") != nil else {
            throw XCTSkip("ImageMagick (magick) is not installed")
        }
        let magickICO = try XCTUnwrap(BuiltinRecipes.magick.first { $0.id == "magick.ico" })
        let spoofedPNG = tempDir.appendingPathComponent("spoofed.png")
        let mvgPayload = """
            push graphic-context
            viewbox 0 0 64 64
            image over 0,0 0,0 'http://127.0.0.1:9/ssrf-check'
            pop graphic-context
            """
        try Data(mvgPayload.utf8).write(to: spoofedPNG)

        do {
            _ = try await RecipeEngine.run(magickICO, files: [spoofedPNG], ctx: RunContext())
            XCTFail("Expected ImageMagick to reject MVG payload disguised as .png")
        } catch {
            // Expected failure: png: coder rejects non-PNG data and policy blocks MVG/HTTP.
            XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("spoofed.ico").path))
        }
    }
}
