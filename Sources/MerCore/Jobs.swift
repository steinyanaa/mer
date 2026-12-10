import Foundation
import Combine

public final class Job: ObservableObject, Identifiable {
    public enum State: Equatable {
        case queued, running, done
        case failed(String)
        case cancelled
    }

    public let id = UUID()
    public let action: MerAction
    public let inputs: [URL]
    public let params: [String: String]
    public let startedAt = Date()

    @Published public var state: State = .queued
    @Published public var progress: Double? = nil
    @Published public var outputs: [URL] = []

    fileprivate var task: Task<Void, Never>?

    init(action: MerAction, inputs: [URL], params: [String: String]) {
        self.action = action
        self.inputs = inputs
        self.params = params
    }

    public var title: String {
        let name = inputs.count == 1 ? inputs[0].lastPathComponent : "\(inputs.count) files"
        return "\(name) → \(action.displayTitle)"
    }

    public var isFinished: Bool {
        switch state {
        case .done, .failed, .cancelled: return true
        default: return false
        }
    }

    public func cancel() { task?.cancel() }
}

private actor Gate {
    private var free: Int
    private var waiters: [(id: UUID, cont: CheckedContinuation<Void, Error>)] = []

    init(_ n: Int) { free = n }

    func acquire() async throws {
        try Task.checkCancellation()
        if free > 0 {
            free -= 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    cont.resume(throwing: CancellationError())
                } else if free > 0 {
                    free -= 1
                    cont.resume()
                } else {
                    waiters.append((id: id, cont: cont))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    private func cancelWaiter(id: UUID) {
        if let idx = waiters.firstIndex(where: { $0.id == id }) {
            let waiter = waiters.remove(at: idx)
            waiter.cont.resume(throwing: CancellationError())
        }
    }

    func release() {
        if !waiters.isEmpty {
            waiters.removeFirst().cont.resume()
        } else {
            free += 1
        }
    }
}

private final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private let interval: TimeInterval
    private let publish: @MainActor (Double) -> Void
    private var latest: Double?
    private var lastPublishTime: TimeInterval
    private var immediateInFlight = false
    private var delayTask: Task<Void, Never>?
    private var stopped = false

    init(interval: TimeInterval = 0.065, publish: @escaping @MainActor (Double) -> Void) {
        self.interval = interval
        self.publish = publish
        self.lastPublishTime = -interval
    }

    func report(_ raw: Double) {
        guard raw.isFinite else { return }
        let value = min(max(raw, 0), 1)
        lock.lock()
        guard !stopped else { lock.unlock(); return }
        latest = value
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastPublishTime
        if value >= 1.0 || elapsed >= interval {
            delayTask?.cancel()
            delayTask = nil
            lastPublishTime = now
            if !immediateInFlight {
                immediateInFlight = true
                lock.unlock()
                Task { @MainActor [weak self] in
                    self?.flushImmediate()
                }
                return
            }
        } else if delayTask == nil && !immediateInFlight {
            let remaining = max(interval - elapsed, 0.001)
            delayTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                await self.flushDelayed()
            }
        }
        lock.unlock()
    }

    func stop() {
        lock.lock()
        stopped = true
        delayTask?.cancel()
        delayTask = nil
        lock.unlock()
    }

    @MainActor
    private func flushImmediate() {
        lock.lock()
        immediateInFlight = false
        let value = stopped ? nil : latest
        latest = nil
        lock.unlock()
        if let value { publish(value) }
    }

    @MainActor
    private func flushDelayed() {
        lock.lock()
        delayTask = nil
        let value = stopped ? nil : latest
        latest = nil
        if value != nil {
            lastPublishTime = ProcessInfo.processInfo.systemUptime
        }
        lock.unlock()
        if let value { publish(value) }
    }
}

@MainActor
public final class JobCenter: ObservableObject {
    public static let shared = JobCenter()

    @Published public private(set) var jobs: [Job] = []
    public var onJobFinished: ((Job) -> Void)?

    private let gate = Gate(2)

    public init() {}

    @discardableResult
    public func submit(_ action: MerAction,
                       inputs: [URL],
                       params: [String: String] = [:],
                       policy: OutputPolicy = OutputPolicy(),
                       trashOriginals: Bool = false) -> Job {
        let job = Job(action: action, inputs: inputs, params: params)
        jobs.insert(job, at: 0)
        if jobs.count > 50 { jobs = Array(jobs.prefix(50)) }
        UsageStats.record(action.id)

        job.task = Task { [gate] in
            do {
                try Task.checkCancellation()
                try await gate.acquire()
            } catch {
                self.setState(.cancelled, for: job)
                self.finish(job)
                return
            }
            defer { Task { await gate.release() } }
            if Task.isCancelled {
                self.setState(.cancelled, for: job)
                self.finish(job)
                return
            }
            self.setState(.running, for: job)

            let units = action.batch ? [inputs] : inputs.map { [$0] }
            var outputs: [URL] = []
            do {
                for (i, unit) in units.enumerated() {
                    try Task.checkCancellation()
                    let base = Double(i) / Double(units.count)
                    let span = 1.0 / Double(units.count)
                    let throttle = ProgressThrottle { value in
                        job.progress = value
                    }
                    defer { throttle.stop() }
                    let ctx = RunContext(policy: policy, params: params) { p in
                        guard p.isFinite else { return }
                        let clamped = min(max(p, 0), 1)
                        throttle.report(base + clamped * span)
                    }
                    outputs += try await action.work(unit, ctx)
                    if units.count > 1 {
                        job.progress = Double(i + 1) / Double(units.count)
                    }
                }
                job.outputs = outputs
                if trashOriginals {
                    for url in inputs where !outputs.contains(url) {
                        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    }
                }
                self.setState(.done, for: job)
            } catch is CancellationError {
                self.setState(.cancelled, for: job)
            } catch {
                self.setState(.failed(error.localizedDescription), for: job)
            }
            self.finish(job)
        }
        return job
    }

    private func setState(_ state: Job.State, for job: Job) {
        objectWillChange.send()
        job.state = state
    }

    private func finish(_ job: Job) {
        onJobFinished?(job)
        objectWillChange.send()
    }

    public func dismiss(_ job: Job) {
        jobs.removeAll { $0.id == job.id }
    }

    public func clearFinished() {
        jobs.removeAll { $0.isFinished }
    }

    /// Convenience used by the CLI: runs and awaits.
    public func runAndWait(_ action: MerAction, inputs: [URL],
                           params: [String: String] = [:],
                           policy: OutputPolicy = OutputPolicy()) async -> Job {
        let job = submit(action, inputs: inputs, params: params, policy: policy)
        _ = await job.task?.value
        return job
    }
}
