import Foundation
import Combine

/// Installs optional engines (ffmpeg, pandoc …) through Homebrew without opening Terminal.
/// Nothing is bundled: the engines are installed from Homebrew on the user's request, which keeps
/// Mer free of GPL-licensed binaries.
@MainActor
public final class EngineInstaller: ObservableObject {
    public static let shared = EngineInstaller()

    public enum State: Equatable {
        case idle
        case installing(String)      // latest line of brew output
        case failed(String)
        case done
    }

    @Published public internal(set) var states: [String: State] = [:]
    @Published public private(set) var brewPath: String?
    @Published public private(set) var installedBinaries: Set<String> = []

    private var tasks: [String: Task<Void, Never>] = [:]
    private var lastProgressUpdate: [String: TimeInterval] = [:]
    private var pendingProgress: [String: String] = [:]
    private var progressFlushTasks: [String: Task<Void, Never>] = [:]

    private let findBinary: (String) -> String?
    private let now: () -> TimeInterval
    private let progressThrottleInterval: TimeInterval

    public convenience init() {
        self.init(findBinary: Tooling.find)
    }

    init(findBinary: @escaping (String) -> String? = Tooling.find,
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         progressThrottleInterval: TimeInterval = 0.1) {
        self.findBinary = findBinary
        self.now = now
        self.progressThrottleInterval = progressThrottleInterval
        refreshAvailability()
    }

    public func refreshAvailability() {
        let newBrewPath = findBinary("brew")
        if brewPath != newBrewPath { brewPath = newBrewPath }
        let newInstalled = Set(Engines.catalogue.compactMap { findBinary($0.binary) != nil ? $0.binary : nil })
        if installedBinaries != newInstalled { installedBinaries = newInstalled }
    }

    public func state(for engine: EngineInfo) -> State {
        if installedBinaries.contains(engine.binary), states[engine.binary] == nil || states[engine.binary] == .idle { return .done }
        return states[engine.binary] ?? .idle
    }

    public func install(_ engine: EngineInfo) {
        guard let brew = brewPath else {
            states[engine.binary] = .failed("Homebrew is not installed (see brew.sh)")
            return
        }
        guard tasks[engine.binary] == nil else { return }
        clearProgressState(for: engine.binary)
        states[engine.binary] = .installing("Starting…")

        let args = ["install"] + engine.brew.split(separator: " ").map(String.init)
        tasks[engine.binary] = Task { [weak self] in
            do {
                try await Shell.run(brew, args,
                                    env: ["HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ANALYTICS": "1", "HOMEBREW_NO_ENV_HINTS": "1",
                                          "NONINTERACTIVE": "1"],
                                    onStderr: { chunk in Task { @MainActor in self?.progress(engine, chunk) } },
                                    onStdout: { chunk in Task { @MainActor in self?.progress(engine, chunk) } })
                ActionRegistry.shared.reload()
                self?.clearProgressState(for: engine.binary)
                self?.refreshAvailability()
                let installed = self?.installedBinaries.contains(engine.binary) ?? engine.installed
                self?.states[engine.binary] = installed ? .done : .failed("Installed, but \(engine.binary) was not found")
            } catch is CancellationError {
                self?.clearProgressState(for: engine.binary)
                self?.states[engine.binary] = .idle
            } catch {
                self?.clearProgressState(for: engine.binary)
                self?.states[engine.binary] = .failed(error.localizedDescription)
            }
            self?.tasks[engine.binary] = nil
        }
    }

    public func cancel(_ engine: EngineInfo) {
        tasks[engine.binary]?.cancel()
        clearProgressState(for: engine.binary)
    }

    func progress(_ engine: EngineInfo, _ chunk: String) {
        // brew redraws progress bars with carriage returns; keep the last readable line
        let line = chunk.split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty && !$0.allSatisfy { "#=-> %.0123456789".contains($0) } }
        guard let line else { return }

        let binary = engine.binary
        guard case .installing(let current) = states[binary] else { return }
        let text = String(line.prefix(90))

        let nowTime = now()
        let elapsed = lastProgressUpdate[binary].map { nowTime - $0 } ?? progressThrottleInterval

        if elapsed >= progressThrottleInterval {
            pendingProgress[binary] = nil
            progressFlushTasks[binary]?.cancel()
            progressFlushTasks[binary] = nil
            guard text != current else { return }
            lastProgressUpdate[binary] = nowTime
            states[binary] = .installing(text)
        } else {
            guard text != (pendingProgress[binary] ?? current) else { return }
            pendingProgress[binary] = text
            guard progressFlushTasks[binary] == nil else { return }
            let remaining = max(0, progressThrottleInterval - elapsed)
            progressFlushTasks[binary] = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                self.flushPendingProgress(for: binary)
            }
        }
    }

    private func flushPendingProgress(for binary: String) {
        progressFlushTasks[binary] = nil
        guard let text = pendingProgress.removeValue(forKey: binary) else { return }
        guard case .installing(let current) = states[binary], text != current else { return }
        lastProgressUpdate[binary] = now()
        states[binary] = .installing(text)
    }

    private func clearProgressState(for binary: String) {
        progressFlushTasks[binary]?.cancel()
        progressFlushTasks[binary] = nil
        pendingProgress[binary] = nil
        lastProgressUpdate[binary] = nil
    }
}
