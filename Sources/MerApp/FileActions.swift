import MerCore
import AppKit
import SwiftUI

/// Actions that work on any selection (folders, mixed files, unknown types) and never touch the conversion engines.
enum FileAction: String, CaseIterable, Identifiable {
    case airdrop, float, copy, move, copyPath, terminal, reveal

    var id: String { rawValue }

    var title: String {
        switch self {
        case .airdrop: return Loc.t("AirDrop")
        case .float: return Loc.t("Float")
        case .copy: return Loc.t("Copy")
        case .move: return Loc.t("Move…")
        case .copyPath: return Loc.t("Copy Path")
        case .terminal: return Loc.t("Terminal")
        case .reveal: return Loc.t("Reveal")
        }
    }

    var symbol: String {
        switch self {
        case .airdrop: return "airplayaudio"
        case .float: return "pip"
        case .copy: return "doc.on.doc"
        case .move: return "folder"
        case .copyPath: return "link"
        case .terminal: return "terminal"
        case .reveal: return "magnifyingglass"
        }
    }

    @MainActor
    func perform(_ urls: [URL]) {
        switch self {
        case .airdrop:
            NSApp.activate(ignoringOtherApps: true)
            NSSharingService(named: .sendViaAirDrop)?.perform(withItems: urls)
        case .float:
            FloatShelf.shared.add(urls)
        case .copy:
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects(urls as [NSURL])
            HUDController.shared.toast(Loc.f("Copied %@", urls.count == 1 ? urls[0].lastPathComponent : Loc.f("%d files", urls.count)))
        case .move:
            NSApp.activate(ignoringOtherApps: true)
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.prompt = Loc.t("Move Here")
            guard panel.runModal() == .OK, let dir = panel.url else { return }
            var moved = 0
            for url in urls {
                var dest = dir.appendingPathComponent(url.lastPathComponent)
                var n = 2
                while FileManager.default.fileExists(atPath: dest.path) {
                    let ext = url.pathExtension
                    let base = url.deletingPathExtension().lastPathComponent
                    dest = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
                    n += 1
                }
                if (try? FileManager.default.moveItem(at: url, to: dest)) != nil { moved += 1 }
            }
            HUDController.shared.toast(Loc.f(moved == 1 ? "Moved %d item to %@" : "Moved %d items to %@", moved, dir.lastPathComponent))
        case .copyPath:
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
            HUDController.shared.toast(Loc.t("Path copied"))
        case .terminal:
            let first = urls[0]
            let dir = first.isDirectory ? first : first.deletingLastPathComponent()
            if let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
                NSWorkspace.shared.open([dir], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
            }
        case .reveal:
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        }
    }
}

// MARK: - Float shelf: an always-on-top mini window you can drag files back out of

@MainActor
private final class FloatCardState: ObservableObject {
    @Published var isPanelFocused = false
    @Published var focusRequestID = 0
}

@MainActor
final class FloatShelf {
    static let shared = FloatShelf()
    private var entries: [(panel: GlassSurfacePanel, state: FloatCardState)] = []

    func add(_ urls: [URL]) {
        for url in urls {
            let panel = GlassSurfacePanel(size: CGSize(width: 132, height: 150), level: .floating)
            panel.isMovableByWindowBackground = true
            panel.title = url.lastPathComponent
            panel.setAccessibilityTitle(url.lastPathComponent)

            let state = FloatCardState()
            let closePanel: () -> Void = { [weak self, weak panel] in
                guard let panel else { return }
                let shouldRestore = panel.allowsKeyFocus || panel.isKeyWindow
                panel.resignKeyFocus(restorePreviousApp: shouldRestore)
                panel.close()
                self?.entries.removeAll { $0.panel === panel }
            }

            panel.onCloseCommand = closePanel
            panel.onEscapeCommand = closePanel
            panel.onKeyFocusChange = { [weak state] focused in
                state?.isPanelFocused = focused
            }

            let card = FloatCard(
                url: url,
                state: state,
                onRequestKeyFocus: { [weak panel] in
                    panel?.beginKeyFocus()
                },
                close: closePanel
            )
            let host = NSHostingView(rootView: card)
            host.sizingOptions = [.intrinsicContentSize]
            panel.contentView = host
            panel.setContentSize(host.fittingSize)
            let screen = NSScreen.main?.visibleFrame ?? .zero
            let offset = CGFloat(entries.count % 6) * 28
            let pad = GlassSurface.shadowPad
            panel.setFrameOrigin(NSPoint(x: screen.maxX - 166 - pad - offset, y: screen.maxY - 44 + pad - panel.frame.height - offset))
            panel.orderFrontRegardless()
            entries.append((panel: panel, state: state))
        }
    }

    /// Cycles keyboard focus across open Float Shelf cards without stealing focus during passive presentation.
    func focusNextPanel() {
        entries.removeAll { !$0.panel.isVisible }
        guard !entries.isEmpty else { return }
        let currentIndex = entries.firstIndex { $0.panel.isKeyWindow }
        let currentPanel = currentIndex.map { entries[$0].panel }
        let nextIndex = currentIndex.map { ($0 + 1) % entries.count } ?? 0
        let target = entries[nextIndex]
        target.panel.beginKeyFocus(inheritingPreviousAppFrom: currentPanel)
        target.state.focusRequestID += 1
    }
}

private struct FloatCard: View {
    private enum Control: Hashable { case open, actions, close }
    private static let menuActions: [FileAction] = [.copy, .move, .reveal, .airdrop]

    let url: URL
    @ObservedObject var state: FloatCardState
    let onRequestKeyFocus: () -> Void
    let close: () -> Void

    @State private var hover = false
    @FocusState private var focusedControl: Control?
    @AccessibilityFocusState private var isVoiceOverFocused: Bool

    private var closeVisible: Bool {
        hover || state.isPanelFocused || focusedControl == .close
    }

    var body: some View {
        VStack(spacing: 4) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 52, height: 52)
                .accessibilityHidden(true)
            Text(url.lastPathComponent)
                .font(.caption)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Text(Loc.t("Open"))
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
                .focused($focusedControl, equals: .open)
                .overlay {
                    if focusedControl == .open {
                        Capsule()
                            .strokeBorder(Theme.accentDeep, lineWidth: 2)
                            .padding(-2)
                    }
                }
                .accessibilityLabel(Loc.t("Open"))
                .accessibilityHint(url.lastPathComponent)
                .help(Loc.t("Open"))

                Menu {
                    ForEach(Self.menuActions) { action in
                        Button {
                            action.perform([url])
                        } label: {
                            Label(action.title, systemImage: action.symbol)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 24, height: 22)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                        .contentShape(Capsule())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .focused($focusedControl, equals: .actions)
                .overlay {
                    if focusedControl == .actions {
                        Capsule()
                            .strokeBorder(Theme.accentDeep, lineWidth: 2)
                            .padding(-2)
                    }
                }
                .accessibilityLabel(Loc.t("File actions"))
                .accessibilityHint(url.lastPathComponent)
                .help(Loc.t("File actions"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .frame(width: 124, height: 142)
        .glassCard(RoundedRectangle(cornerRadius: 26, style: .continuous), interactive: true)
        .overlay(alignment: .topTrailing) {
            Button(action: close) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(closeVisible ? 1 : 0.45)
            .focused($focusedControl, equals: .close)
            .overlay {
                if focusedControl == .close {
                    Circle()
                        .strokeBorder(Theme.accentDeep, lineWidth: 2)
                        .padding(-2)
                }
            }
            .padding(6)
            .accessibilityLabel(Loc.t("Close"))
            .accessibilityHint(url.lastPathComponent)
            .help(Loc.t("Close"))
        }
        .padding(GlassSurface.shadowPad)
        .onHover { hover = $0 }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
        .accessibilityFocused($isVoiceOverFocused)
        .onChange(of: isVoiceOverFocused) { _, focused in
            if focused { onRequestKeyFocus() }
        }
        .onChange(of: state.focusRequestID) { _, _ in
            focusedControl = .open
        }
        .help(Loc.t("Drag me into any app · double-click to open"))
    }
}
