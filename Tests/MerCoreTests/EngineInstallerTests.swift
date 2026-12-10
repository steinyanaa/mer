import Combine
import XCTest
@testable import MerCore

@MainActor
final class EngineInstallerTests: XCTestCase {
    private var ffmpeg: EngineInfo {
        Engines.catalogue.first { $0.binary == "ffmpeg" }!
    }

    func testRefreshAvailabilityUpdatesCachedStatusAndState() {
        var available: Set<String> = []
        let installer = EngineInstaller(findBinary: { binary in
            available.contains(binary) ? "/opt/homebrew/bin/\(binary)" : nil
        })

        XCTAssertNil(installer.brewPath)
        XCTAssertTrue(installer.installedBinaries.isEmpty)
        XCTAssertEqual(installer.state(for: ffmpeg), .idle)

        // Mutating underlying availability does not change cached values until refreshAvailability() is called.
        available = ["brew", "ffmpeg"]
        XCTAssertNil(installer.brewPath)
        XCTAssertTrue(installer.installedBinaries.isEmpty)
        XCTAssertEqual(installer.state(for: ffmpeg), .idle)

        installer.refreshAvailability()
        XCTAssertEqual(installer.brewPath, "/opt/homebrew/bin/brew")
        XCTAssertEqual(installer.installedBinaries, ["ffmpeg"])
        XCTAssertEqual(installer.state(for: ffmpeg), .done)

        // Removing the binary and refreshing updates cached status back to idle.
        available = ["brew"]
        installer.refreshAvailability()
        XCTAssertEqual(installer.brewPath, "/opt/homebrew/bin/brew")
        XCTAssertTrue(installer.installedBinaries.isEmpty)
        XCTAssertEqual(installer.state(for: ffmpeg), .idle)
    }

    func testProgressSkipsDuplicateLines() {
        var nowTime: TimeInterval = 1.0
        let installer = EngineInstaller(
            findBinary: { _ in nil },
            now: { nowTime },
            progressThrottleInterval: 0.1
        )
        let binary = ffmpeg.binary
        installer.states[binary] = .installing("Starting…")

        var publishedLines: [String] = []
        let cancellable = installer.$states
            .dropFirst()
            .sink { states in
                if case .installing(let line) = states[binary] {
                    publishedLines.append(line)
                }
            }
        defer { cancellable.cancel() }

        installer.progress(ffmpeg, "==> Fetching ffmpeg\n")
        nowTime += 0.02
        installer.progress(ffmpeg, "==> Fetching ffmpeg\n")
        nowTime += 0.5
        installer.progress(ffmpeg, "==> Fetching ffmpeg\n")

        XCTAssertEqual(publishedLines, ["==> Fetching ffmpeg"])
        XCTAssertEqual(installer.states[binary], .installing("==> Fetching ffmpeg"))
    }

    func testProgressCoalescesRapidChunks() async throws {
        var nowTime: TimeInterval = 10.0
        let installer = EngineInstaller(
            findBinary: { _ in nil },
            now: { nowTime },
            progressThrottleInterval: 0.05
        )
        let binary = ffmpeg.binary
        installer.states[binary] = .installing("Starting…")

        var publishedLines: [String] = []
        let cancellable = installer.$states
            .dropFirst()
            .sink { states in
                if case .installing(let line) = states[binary] {
                    publishedLines.append(line)
                }
            }
        defer { cancellable.cancel() }

        // First line publishes immediately.
        installer.progress(ffmpeg, "==> Fetching ffmpeg\n")
        XCTAssertEqual(publishedLines, ["==> Fetching ffmpeg"])

        // Rapid subsequent chunks within the throttle window coalesce to the latest line.
        nowTime += 0.01
        installer.progress(ffmpeg, "==> Downloading bottle\n")
        nowTime += 0.01
        installer.progress(ffmpeg, "==> Pouring bottle\n")
        XCTAssertEqual(publishedLines, ["==> Fetching ffmpeg"])

        nowTime += 0.1
        try await Task.sleep(nanoseconds: 120_000_000)

        XCTAssertEqual(publishedLines, ["==> Fetching ffmpeg", "==> Pouring bottle"])
        XCTAssertEqual(installer.states[binary], .installing("==> Pouring bottle"))
    }

    func testProgressIgnoresProgressBarsAndNonInstallingStates() {
        var nowTime: TimeInterval = 1.0
        let installer = EngineInstaller(
            findBinary: { _ in nil },
            now: { nowTime },
            progressThrottleInterval: 0.1
        )

        // Ignored while idle.
        installer.progress(ffmpeg, "==> Fetching ffmpeg\n")
        XCTAssertNil(installer.states[ffmpeg.binary])

        // Progress-bar-only chunks are ignored while installing.
        installer.states[ffmpeg.binary] = .installing("Starting…")
        installer.progress(ffmpeg, "##### 42.5%\r=== 100.0%\r")
        XCTAssertEqual(installer.states[ffmpeg.binary], .installing("Starting…"))

        nowTime += 1.0
        installer.progress(ffmpeg, "  ==> Pouring ffmpeg  \r### 100%")
        XCTAssertEqual(installer.states[ffmpeg.binary], .installing("==> Pouring ffmpeg"))
    }
}
