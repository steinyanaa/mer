import AppKit

/// Shared VoiceOver / NSAccessibility announcement helper with per-channel debouncing and deduplication.
///
/// Priority mapping follows WCAG 2.2 SC 4.1.3 techniques:
/// - `.medium` for status and completion updates (ARIA22)
/// - `.high` for errors and alerts (ARIA19)
/// - `.low` for throttled progress, search counts, and live key-test changes (ARIA23)
@MainActor
final class AccessibilityAnnouncer {
    static let shared = AccessibilityAnnouncer()

    private var pendingTasks: [String: Task<Void, Never>] = [:]
    private var lastAnnounced: [String: String] = [:]

    private init() {}

    /// Posts a spoken announcement on a named channel without activating Mer or moving keyboard focus.
    /// - Parameters:
    ///   - message: Localized text to announce. Empty or whitespace-only strings are ignored.
    ///   - priority: VoiceOver announcement priority. Defaults to `.medium`.
    ///   - channel: Stable channel identifier used to scope debouncing and deduplication.
    ///   - debounce: Delay in seconds before posting. Subsequent calls on the same channel cancel pending posts.
    ///   - deduplicate: When `true`, skips posting if `message` matches the last announcement on `channel`.
    func announce(
        _ message: String,
        priority: NSAccessibilityPriorityLevel = .medium,
        channel: String = "default",
        debounce: TimeInterval = 0,
        deduplicate: Bool = true
    ) {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        pendingTasks[channel]?.cancel()
        pendingTasks[channel] = nil

        if debounce > 0 {
            let nanoseconds = UInt64(debounce * 1_000_000_000)
            pendingTasks[channel] = Task { [weak self] in
                try? await Task.sleep(nanoseconds: nanoseconds)
                guard !Task.isCancelled, let self else { return }
                self.pendingTasks[channel] = nil
                self.deliver(text, priority: priority, channel: channel, deduplicate: deduplicate)
            }
        } else {
            deliver(text, priority: priority, channel: channel, deduplicate: deduplicate)
        }
    }

    /// Cancels any pending debounced announcement and clears deduplication state for `channel`.
    func reset(channel: String) {
        pendingTasks[channel]?.cancel()
        pendingTasks[channel] = nil
        lastAnnounced.removeValue(forKey: channel)
    }

    private func deliver(
        _ text: String,
        priority: NSAccessibilityPriorityLevel,
        channel: String,
        deduplicate: Bool
    ) {
        if deduplicate, lastAnnounced[channel] == text { return }
        lastAnnounced[channel] = text

        // Fall back to NSApp when Mer runs in accessory mode with non-activating panels.
        let target: NSResponder = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApplication.shared
        NSAccessibility.post(
            element: target,
            notification: .announcementRequested,
            userInfo: [
                .announcement: text,
                .priority: priority.rawValue
            ]
        )
    }
}
