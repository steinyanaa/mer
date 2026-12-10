import Foundation
import XCTest
@testable import MerCore

private final class CaptureBox: @unchecked Sendable {
    private let lock = NSLock()
    var invoked = false
    var executable: String?
    var args: [String] = []
    var argfilePath: String?
    var argfilePermissions: Int?
    var tempDirPermissions: Int?
    var argfileContents: String?
    var receivedParams: [String: String] = [:]

    func update(_ body: (CaptureBox) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        body(self)
    }

    func snapshot<T>(_ body: (CaptureBox) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(self)
    }
}

final class QPDFSecurityTests: XCTestCase {
    private func makeFixtureInput() throws -> (dir: URL, input: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mer-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let input = dir.appendingPathComponent("sample.pdf")
        try Data("%PDF-1.4\n".utf8).write(to: input)
        return (dir, input)
    }

    private func posixPermissions(atPath path: String) throws -> Int? {
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        return (attrs[.posixPermissions] as? NSNumber)?.intValue
    }

    private func qpdfRecipe(id: String) throws -> Recipe {
        try XCTUnwrap(BuiltinRecipes.qpdf.first(where: { $0.id == id }))
    }

    func testQPDFRecipesUseSecretParamsAndArgfile() throws {
        let decrypt = try qpdfRecipe(id: "qpdf.decrypt")
        let encrypt = try qpdfRecipe(id: "qpdf.encrypt")

        XCTAssertEqual(decrypt.params?.first(where: { $0.key == "password" })?.type, "secret")
        XCTAssertEqual(encrypt.params?.first(where: { $0.key == "password" })?.type, "secret")

        XCTAssertFalse(decrypt.command.contains(where: { $0.contains("{param:password}") }))
        XCTAssertFalse(encrypt.command.contains(where: { $0.contains("{param:password}") }))
        XCTAssertTrue(decrypt.command.contains("@{argfile}"))
        XCTAssertTrue(encrypt.command.contains("@{argfile}"))
        XCTAssertEqual(decrypt.argfile, ["--password={param:password}"])
        XCTAssertEqual(encrypt.argfile, ["--encrypt", "{param:password}", "{param:password}", "256", "--"])

        XCTAssertEqual(RecipeEngine.paramKind(for: "secret"), .secret)
        XCTAssertEqual(RecipeEngine.paramKind(for: "SECRET"), .secret)
        XCTAssertEqual(RecipeEngine.paramKind(for: "password"), .secret)
        XCTAssertEqual(RecipeEngine.paramKind(for: "Password"), .secret)
        XCTAssertEqual(RecipeEngine.paramKind(for: "number"), .number)
        XCTAssertEqual(RecipeEngine.paramKind(for: "text"), .text)
        XCTAssertEqual(RecipeEngine.paramKind(for: nil), .text)
    }

    func testMakeTempDirHas0700Permissions() throws {
        let dir = try OutputNamer.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let perms = try posixPermissions(atPath: dir.path)
        XCTAssertEqual(perms, 0o700)
    }

    func testQPDFEncryptUses0600ArgfileAndCleansUp() async throws {
        let (dir, input) = try makeFixtureInput()
        defer { try? FileManager.default.removeItem(at: dir) }

        let recipe = try qpdfRecipe(id: "qpdf.encrypt")
        let password = #"s3cret "quoted" -flag with spaces"#
        let capture = CaptureBox()

        let outputs = try await RecipeEngine.run(
            recipe,
            files: [input],
            ctx: RunContext(policy: OutputPolicy(directory: dir), params: ["password": password]),
            toolPath: "/usr/local/bin/qpdf",
            runner: { executable, args, _ in
                let argfileToken = try XCTUnwrap(args.first(where: { $0.hasPrefix("@") }))
                let argfilePath = String(argfileToken.dropFirst())
                let argfileURL = URL(fileURLWithPath: argfilePath)
                let argfilePerms = (try? FileManager.default.attributesOfItem(atPath: argfilePath)[.posixPermissions] as? NSNumber)?.intValue
                let dirPerms = (try? FileManager.default.attributesOfItem(atPath: argfileURL.deletingLastPathComponent().path)[.posixPermissions] as? NSNumber)?.intValue
                let contents = try String(contentsOf: argfileURL, encoding: .utf8)

                capture.update {
                    $0.invoked = true
                    $0.executable = executable
                    $0.args = args
                    $0.argfilePath = argfilePath
                    $0.argfilePermissions = argfilePerms
                    $0.tempDirPermissions = dirPerms
                    $0.argfileContents = contents
                }

                let outputPath = try XCTUnwrap(args.last)
                try Data("%PDF-1.4\n".utf8).write(to: URL(fileURLWithPath: outputPath))
            }
        )

        XCTAssertEqual(outputs.count, 1)
        XCTAssertTrue(capture.snapshot(\.invoked))
        let args = capture.snapshot(\.args)
        XCTAssertFalse(args.contains(where: { $0.contains(password) }))
        XCTAssertEqual(capture.snapshot(\.argfilePermissions), 0o600)
        XCTAssertEqual(capture.snapshot(\.tempDirPermissions), 0o700)
        XCTAssertEqual(capture.snapshot(\.argfileContents), "--encrypt\n\(password)\n\(password)\n256\n--\n")

        let argfilePath = try XCTUnwrap(capture.snapshot(\.argfilePath))
        XCTAssertTrue(argfilePath.hasSuffix("/qpdf.args"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: argfilePath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: URL(fileURLWithPath: argfilePath).deletingLastPathComponent().path))
    }

    func testQPDFDecryptWithPasswordUses0600ArgfileAndCleansUp() async throws {
        let (dir, input) = try makeFixtureInput()
        defer { try? FileManager.default.removeItem(at: dir) }

        let recipe = try qpdfRecipe(id: "qpdf.decrypt")
        let password = "unlock-s3cret-pw"
        let capture = CaptureBox()

        let outputs = try await RecipeEngine.run(
            recipe,
            files: [input],
            ctx: RunContext(policy: OutputPolicy(directory: dir), params: ["password": password]),
            toolPath: "/usr/local/bin/qpdf",
            runner: { _, args, _ in
                let argfileToken = try XCTUnwrap(args.first(where: { $0.hasPrefix("@") }))
                let argfilePath = String(argfileToken.dropFirst())
                let argfileURL = URL(fileURLWithPath: argfilePath)
                let argfilePerms = (try? FileManager.default.attributesOfItem(atPath: argfilePath)[.posixPermissions] as? NSNumber)?.intValue
                let contents = try String(contentsOf: argfileURL, encoding: .utf8)

                capture.update {
                    $0.args = args
                    $0.argfilePath = argfilePath
                    $0.argfilePermissions = argfilePerms
                    $0.argfileContents = contents
                }

                let outputPath = try XCTUnwrap(args.last)
                try Data("%PDF-1.4\n".utf8).write(to: URL(fileURLWithPath: outputPath))
            }
        )

        XCTAssertEqual(outputs.count, 1)
        let args = capture.snapshot(\.args)
        XCTAssertFalse(args.contains(where: { $0.contains(password) }))
        XCTAssertTrue(args.contains("--decrypt"))
        XCTAssertEqual(capture.snapshot(\.argfilePermissions), 0o600)
        XCTAssertEqual(capture.snapshot(\.argfileContents), "--password=\(password)\n")

        let argfilePath = try XCTUnwrap(capture.snapshot(\.argfilePath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: argfilePath))
    }

    func testQPDFDecryptWithEmptyPasswordWorks() async throws {
        let (dir, input) = try makeFixtureInput()
        defer { try? FileManager.default.removeItem(at: dir) }

        let recipe = try qpdfRecipe(id: "qpdf.decrypt")
        let capture = CaptureBox()

        let outputs = try await RecipeEngine.run(
            recipe,
            files: [input],
            ctx: RunContext(policy: OutputPolicy(directory: dir), params: ["password": ""]),
            toolPath: "/usr/local/bin/qpdf",
            runner: { _, args, _ in
                let argfileToken = try XCTUnwrap(args.first(where: { $0.hasPrefix("@") }))
                let argfilePath = String(argfileToken.dropFirst())
                let contents = try String(contentsOf: URL(fileURLWithPath: argfilePath), encoding: .utf8)
                capture.update {
                    $0.argfilePath = argfilePath
                    $0.argfileContents = contents
                }
                let outputPath = try XCTUnwrap(args.last)
                try Data("%PDF-1.4\n".utf8).write(to: URL(fileURLWithPath: outputPath))
            }
        )

        XCTAssertEqual(outputs.count, 1)
        XCTAssertEqual(capture.snapshot(\.argfileContents), "--password=\n")
        let argfilePath = try XCTUnwrap(capture.snapshot(\.argfilePath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: argfilePath))
    }

    func testQPDFArgfileDeletedOnFailure() async throws {
        let (dir, input) = try makeFixtureInput()
        defer { try? FileManager.default.removeItem(at: dir) }

        let recipe = try qpdfRecipe(id: "qpdf.encrypt")
        let capture = CaptureBox()

        do {
            _ = try await RecipeEngine.run(
                recipe,
                files: [input],
                ctx: RunContext(policy: OutputPolicy(directory: dir), params: ["password": "fail-secret"]),
                toolPath: "/usr/local/bin/qpdf",
                runner: { _, args, _ in
                    let argfileToken = try XCTUnwrap(args.first(where: { $0.hasPrefix("@") }))
                    let argfilePath = String(argfileToken.dropFirst())
                    let argfilePerms = (try? FileManager.default.attributesOfItem(atPath: argfilePath)[.posixPermissions] as? NSNumber)?.intValue
                    capture.update {
                        $0.argfilePath = argfilePath
                        $0.argfilePermissions = argfilePerms
                    }
                    throw MerError.failed("simulated qpdf failure")
                }
            )
            XCTFail("Expected RecipeEngine.run to throw")
        } catch {
            // Expected failure
        }

        let argfilePath = try XCTUnwrap(capture.snapshot(\.argfilePath))
        XCTAssertEqual(capture.snapshot(\.argfilePermissions), 0o600)
        XCTAssertFalse(FileManager.default.fileExists(atPath: argfilePath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: URL(fileURLWithPath: argfilePath).deletingLastPathComponent().path))
    }

    func testQPDFRejectsLineBreaksAndNulInPassword() async throws {
        let (dir, input) = try makeFixtureInput()
        defer { try? FileManager.default.removeItem(at: dir) }

        let recipes = [try qpdfRecipe(id: "qpdf.encrypt"), try qpdfRecipe(id: "qpdf.decrypt")]
        let invalidPasswords = ["line1\n--decrypt", "line1\r--decrypt", "line1\r\n--decrypt", "null\0byte"]

        for recipe in recipes {
            for badPassword in invalidPasswords {
                let capture = CaptureBox()
                do {
                    _ = try await RecipeEngine.run(
                        recipe,
                        files: [input],
                        ctx: RunContext(policy: OutputPolicy(directory: dir), params: ["password": badPassword]),
                        toolPath: "/usr/local/bin/qpdf",
                        runner: { _, _, _ in
                            capture.update { $0.invoked = true }
                        }
                    )
                    XCTFail("Expected \(recipe.id) to reject invalid password")
                } catch {
                    XCTAssertFalse(capture.snapshot(\.invoked))
                }
            }
        }
    }

    @MainActor
    func testJobCenterRedactsSecretParamsWhilePassingLiveValueToWork() async throws {
        let (dir, input) = try makeFixtureInput()
        defer { try? FileManager.default.removeItem(at: dir) }

        let capture = CaptureBox()
        let action = MerAction(
            id: "test.secret.action",
            kind: .tool,
            title: "Test Secret Action",
            category: .pdf,
            engine: "test",
            params: [
                Param(key: "password", label: "Password", kind: .secret),
                Param(key: "pages", label: "Pages", kind: .text),
            ],
            accepts: { _ in true },
            work: { inputs, ctx in
                capture.update { $0.receivedParams = ctx.params }
                return inputs
            }
        )

        let center = JobCenter()
        let job = await center.runAndWait(
            action,
            inputs: [input],
            params: ["password": "super-secret-value", "pages": "1-3"]
        )

        XCTAssertEqual(job.state, .done)
        XCTAssertEqual(job.params["password"], "[redacted]")
        XCTAssertNotEqual(job.params["password"], "super-secret-value")
        XCTAssertEqual(job.params["pages"], "1-3")
        XCTAssertEqual(capture.snapshot(\.receivedParams)["password"], "super-secret-value")
        XCTAssertEqual(capture.snapshot(\.receivedParams)["pages"], "1-3")

        let emptyRedacted = JobCenter.redactedParams(["password": "", "pages": "1"], for: action)
        XCTAssertEqual(emptyRedacted["password"], "")
        XCTAssertEqual(emptyRedacted["pages"], "1")
    }
}
