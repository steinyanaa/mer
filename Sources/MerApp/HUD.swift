import AppKit
import SwiftUI
import Combine
import MerCore

/// Small floating job list in the bottom-right corner.
@MainActor
final class HUDController: ObservableObject {
    static let shared = HUDController()

    @Published var message: String?
    @Published var focusRequestID = 0
    private var panel: GlassSurfacePanel?
    private var hideTask: Task<Void, Never>?
    private var pendingHideDelay: Double = 5
    private var isKeyFocused = false
    private var isVoiceOverFocused = false
    private var cancellables = Set<AnyCancellable>()

    private var isInteractionActive: Bool {
        isKeyFocused || isVoiceOverFocused || (panel?.isKeyWindow ?? false)
    }

    private init() {
        JobCenter.shared.onJobFinished = { [weak self] job in
            guard let self else { return }
            if case .done = job.state, AppSettings.shared.revealWhenDone, !job.outputs.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting(job.outputs)
            }
            if case .failed = job.state { self.scheduleHide(after: 20) }   // errors must be readable, not flash by
            else { self.scheduleHide() }
        }
    }

    func toast(_ text: String) {
        message = text
        show()
        scheduleHide(after: 2.2)
    }

    func show() {
        hideTask?.cancel()
        if panel == nil { makePanel() }
        updatePanelTitle()
        position()
        panel?.orderFrontRegardless()
        scheduleHide()
    }

    /// Focuses the floating HUD for keyboard navigation and pauses auto-hide while focused.
    func focusPanel() {
        guard !JobCenter.shared.jobs.isEmpty || message != nil else { return }
        hideTask?.cancel()
        if panel == nil { makePanel() }
        updatePanelTitle()
        position()
        panel?.beginKeyFocus()
        focusRequestID += 1
    }

    func setVoiceOverFocused(_ focused: Bool) {
        guard isVoiceOverFocused != focused else { return }
        isVoiceOverFocused = focused
        if focused {
            hideTask?.cancel()
            if let panel, !panel.allowsKeyFocus {
                panel.beginKeyFocus()
            }
        } else if !isInteractionActive {
            scheduleHide(after: pendingHideDelay)
        }
    }

    private func handleKeyFocusChange(_ focused: Bool) {
        isKeyFocused = focused
        if focused {
            hideTask?.cancel()
        } else if !isInteractionActive {
            scheduleHide(after: pendingHideDelay)
        }
    }

    private func updatePanelTitle() {
        let title = Loc.t("Mer Activity")
        panel?.title = title
        panel?.setAccessibilityTitle(title)
    }

    private func makePanel() {
        let p = GlassSurfacePanel(size: CGSize(width: 360, height: 100), level: .statusBar)
        p.onKeyFocusChange = { [weak self] focused in
            self?.handleKeyFocusChange(focused)
        }
        let host = NSHostingView(rootView: HUDView(hud: self, center: JobCenter.shared))
        host.sizingOptions = [.intrinsicContentSize]
        p.contentView = host
        panel = p
        updatePanelTitle()

        // Keep the panel fitted to its content.
        JobCenter.shared.objectWillChange.merge(with: objectWillChange).sink { [weak self] _ in
            DispatchQueue.main.async { self?.position() }
        }.store(in: &cancellables)
    }

    private func position() {
        guard let panel, let host = panel.contentView as? NSHostingView<HUDView> else { return }
        let size = host.fittingSize
        guard size.height > 1 else { return }
        let screen = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        panel.setFrame(NSRect(x: screen.maxX - size.width - 22 + GlassSurface.shadowPad, y: screen.minY + 22 - GlassSurface.shadowPad, width: size.width, height: size.height), display: true)
    }

    private func scheduleHide(after seconds: Double = 5) {
        pendingHideDelay = seconds
        hideTask?.cancel()
        guard !isInteractionActive else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            if self.isInteractionActive { return }
            let busy = JobCenter.shared.jobs.contains { !$0.isFinished }
            if busy { self.scheduleHide(after: 2); return }
            self.message = nil
            self.panel?.resignKeyFocus(restorePreviousApp: false)
            self.panel?.orderOut(nil)
        }
    }
}

struct HUDView: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject var hud: HUDController
    @ObservedObject var center: JobCenter
    @FocusState private var focusedJobID: UUID?
    @AccessibilityFocusState private var isVoiceOverFocused: Bool

    var body: some View {
        let recent = Array(center.jobs.prefix(3))
        GlassGroup(spacing: 10) {
            VStack(alignment: .trailing, spacing: 8) {
                if let m = hud.message {
                    Label(m, systemImage: "checkmark.circle.fill")
                        .symbolRenderingMode(.multicolor)
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .glassCard(Capsule())
                }
                ForEach(recent) { job in
                    JobRow(job: job, compact: true, focusTarget: $focusedJobID)
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        .glassCard(RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: recent.map(\.id))
        }
        .frame(width: 360, alignment: .trailing)
        .padding(GlassSurface.shadowPad)
        .fontDesign(.rounded)
        .opacity(recent.isEmpty && hud.message == nil ? 0 : 1)
        .accessibilityFocused($isVoiceOverFocused)
        .onChange(of: isVoiceOverFocused) { _, focused in
            hud.setVoiceOverFocused(focused)
        }
        .onChange(of: hud.focusRequestID) { _, _ in
            if let first = recent.first(where: { Self.hasTrailingAction($0) }) {
                focusedJobID = first.id
            }
        }
    }

    private static func hasTrailingAction(_ job: Job) -> Bool {
        switch job.state {
        case .done, .running, .queued, .failed: return true
        case .cancelled: return false
        }
    }
}

struct JobRow: View {
    @ObservedObject var job: Job
    var compact = false
    var focusTarget: FocusState<UUID?>.Binding? = nil

    var body: some View {
        HStack(spacing: 10) {
            icon
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.title).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                switch job.state {
                case .queued: Text(Loc.t("Waiting…")).font(.caption).foregroundStyle(.secondary)
                case .running: ProgressView(value: max(job.progress, 0.02)).progressViewStyle(.linear).tint(Theme.accent)
                        .animation(.easeOut(duration: 0.2), value: job.progress)
                case .done:
                    Text(job.outputs.count == 1 ? job.outputs[0].lastPathComponent : Loc.f("%d files", job.outputs.count))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                case .failed(let msg): Text(Loc.message(msg)).font(.caption).foregroundStyle(.red).lineLimit(compact ? 2 : 4)
                case .cancelled: Text(Loc.t("Cancelled")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            trailing
        }
    }

    @ViewBuilder private var icon: some View {
        switch job.state {
        case .done: Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").font(.title3).foregroundStyle(.red)
        case .cancelled: Image(systemName: "xmark.circle").foregroundStyle(.secondary)
        default: Image(systemName: job.action.symbol ?? job.action.category.symbol).font(.title3)
            .symbolRenderingMode(.hierarchical).foregroundStyle(Theme.accent)
        }
    }

    @ViewBuilder private var trailing: some View {
        switch job.state {
        case .done:
            JobActionButton(
                systemImage: "magnifyingglass",
                label: Loc.t("Reveal in Finder"),
                hint: job.title,
                focusTarget: focusTarget,
                jobID: job.id
            ) {
                NSWorkspace.shared.activateFileViewerSelecting(job.outputs)
            }
        case .running, .queued:
            JobActionButton(
                systemImage: "xmark",
                label: Loc.t("Cancel"),
                hint: job.title,
                focusTarget: focusTarget,
                jobID: job.id
            ) {
                job.cancel()
            }
        case .failed:
            JobActionButton(
                systemImage: "xmark.circle.fill",
                label: Loc.t("Dismiss"),
                hint: job.title,
                color: .secondary,
                focusTarget: focusTarget,
                jobID: job.id
            ) {
                JobCenter.shared.dismiss(job)
            }
        default: EmptyView()
        }
    }
}

private struct JobActionButton: View {
    let systemImage: String
    let label: String
    let hint: String
    var color: Color = .primary
    var focusTarget: FocusState<UUID?>.Binding?
    let jobID: UUID
    let action: () -> Void
    @FocusState private var localFocused: Bool

    private var isFocused: Bool {
        if let focusTarget {
            return focusTarget.wrappedValue == jobID
        }
        return localFocused
    }

    var body: some View {
        let button = Button(action: action) {
            Image(systemName: systemImage)
                .frame(minWidth: 22, minHeight: 22)
                .contentShape(Circle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(color)
        .overlay {
            if isFocused {
                Circle()
                    .strokeBorder(Theme.accentDeep, lineWidth: 2)
                    .padding(-2)
            }
        }
        .accessibilityLabel(label)
        .accessibilityHint(hint)
        .help(label)

        if let focusTarget {
            button.focused(focusTarget, equals: jobID)
        } else {
            button.focused($localFocused)
        }
    }
}
