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
    @Published public var progress: Double = 0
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

    init(_ n: Int) { free = max(1, n) }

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
                    waiters.append((id, cont))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        if let idx = waiters.firstIndex(where: { $0.id == id }) {
            let waiter = waiters.remove(at: idx)
            waiter.cont.resume(throwing: CancellationError())
        }
    }

    func release() {
        if waiters.isEmpty {
            free += 1
        } else {
            waiters.removeFirst().cont.resume()
        }
    }
}

@MainActor
private final class ProgressTracker {
    private var unitProgress: [Double]
    private let job: Job

    init(count: Int, job: Job) {
        self.unitProgress = Array(repeating: 0.0, count: count)
        self.job = job
    }

    func markRunning() {
        if job.state == .queued {
            job.state = .running
        }
    }

    func update(unit index: Int, value: Double) {
        guard index < unitProgress.count else { return }
        let clamped = min(max(value, 0.0), 1.0)
        if clamped > unitProgress[index] {
            unitProgress[index] = clamped
            let total = unitProgress.reduce(0.0, +) / Double(unitProgress.count)
            if total > job.progress {
                job.progress = total
            }
        }
    }
}

@MainActor
public final class JobCenter: ObservableObject {
    public static let shared = JobCenter()

    @Published public private(set) var jobs: [Job] = []
    public var onJobFinished: ((Job) -> Void)?

    private static let concurrencyLimit = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount))
    private let gate = Gate(concurrencyLimit)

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
            if Task.isCancelled { job.state = .cancelled; self.finish(job); return }

            let units = action.batch ? [inputs] : inputs.map { [$0] }
            let tracker = ProgressTracker(count: units.count, job: job)
            var ordered = Array(repeating: [URL](), count: units.count)
            do {
                if units.isEmpty {
                    job.state = .running
                } else {
                    try await withThrowingTaskGroup(of: (Int, [URL]).self) { group in
                        for (index, unit) in units.enumerated() {
                            group.addTask {
                                try await gate.acquire()
                                let unitOutputs: [URL]
                                do {
                                    try Task.checkCancellation()
                                    await tracker.markRunning()
                                    let ctx = RunContext(policy: policy, params: params) { p in
                                        Task { @MainActor in tracker.update(unit: index, value: p) }
                                    }
                                    unitOutputs = try await action.work(unit, ctx)
                                } catch {
                                    await gate.release()
                                    throw error
                                }
                                await gate.release()
                                await tracker.update(unit: index, value: 1.0)
                                return (index, unitOutputs)
                            }
                        }
                        for try await (index, unitOutputs) in group {
                            ordered[index] = unitOutputs
                        }
                    }
                }
                let outputs = ordered.flatMap { $0 }
                job.outputs = outputs
                if trashOriginals {
                    for url in inputs where !outputs.contains(url) {
                        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    }
                }
                job.state = .done
            } catch is CancellationError {
                job.state = .cancelled
            } catch {
                job.state = .failed(error.localizedDescription)
            }
            self.finish(job)
        }
        return job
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
