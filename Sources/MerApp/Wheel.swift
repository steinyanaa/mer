import AppKit
import SwiftUI
import MerCore

struct WheelItem {
    enum Payload {
        case action(MerAction)
        case file(FileAction)
        case more, back
    }
    let title: String
    let symbol: String?
    let payload: Payload
}

// MARK: - Glass model & view

final class WheelGlassModel: ObservableObject {
    struct Entry: Identifiable { let id: Int; let title: String; let symbol: String }
    @Published var entries: [Entry] = []
    @Published var hover: Int?
    @Published var layerTitle = Loc.t("Convert")
    @Published var fileLabel = ""
    @Published var fileIcon: NSImage?
    @Published var hint = ""
    @Published var emptyMessage = ""
    @Published var shown = false
}

/// One petal of the ring: constant-width gaps between neighbours and softly rounded corners.
struct SectorShape: Shape {
    let index: Int, count: Int
    let inner: CGFloat, outer: CGFloat
    var gap: CGFloat = 7
    var rounding: CGFloat = 11

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let step = 360.0 / Double(max(count, 1))
        let r0 = inner + rounding, r1 = outer - rounding
        let h = Double(count > 1 ? gap / 2 + rounding : 0)          // perpendicular offset of each side edge
        // an edge offset by h from the radial line meets a circle of radius R at angle asin(h / R) from it
        func inset(_ r: CGFloat) -> Double { asin(min(h / Double(r), 0.99)) * 180 / .pi }
        let s0 = -90 + Double(index) * step, s1 = s0 + step
        func pt(_ r: CGFloat, _ deg: Double) -> CGPoint {
            CGPoint(x: c.x + r * CGFloat(cos(deg * .pi / 180)), y: c.y + r * CGFloat(sin(deg * .pi / 180)))
        }
        var p = Path()
        p.addArc(center: c, radius: r1, startAngle: .degrees(s0 + inset(r1)), endAngle: .degrees(s1 - inset(r1)), clockwise: false)
        p.addLine(to: pt(r0, s1 - inset(r0)))
        p.addArc(center: c, radius: r0, startAngle: .degrees(s1 - inset(r0)), endAngle: .degrees(s0 + inset(r0)), clockwise: true)
        p.closeSubpath()
        let rim = p.strokedPath(StrokeStyle(lineWidth: rounding * 2, lineCap: .round, lineJoin: .round))
        return p.union(rim)
    }
}

struct WheelGlassView: View {
    @ObservedObject var model: WheelGlassModel
    private let d: CGFloat = (WheelView.outerRadius + 6) * 2

    var body: some View {
        ZStack(alignment: .topLeading) {
            GlassGroup(spacing: 0) {
                ZStack {
                    ForEach(model.entries) { e in sector(e) }
                    core
                }
                .frame(width: d, height: d)
            }
            .position(x: WheelView.size.width / 2, y: WheelView.size.height - WheelView.ringCenter.y)

            if model.entries.isEmpty {
                Text(model.emptyMessage).font(.system(size: 13, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
                    .position(x: WheelView.size.width / 2, y: WheelView.size.height - WheelView.ringCenter.y + 110)
            }
            if !model.hint.isEmpty {
                Text(model.hint).font(.system(size: 11, weight: .medium, design: .rounded))
                    .padding(.horizontal, 15).padding(.vertical, 6)
                    .glassCard(Capsule())
                    .position(x: WheelView.size.width / 2, y: WheelView.size.height - 23)
            }
        }
        .frame(width: WheelView.size.width, height: WheelView.size.height)
        .scaleEffect(model.shown ? 1 : 0.86, anchor: UnitPoint(x: 0.5, y: 1 - WheelView.ringCenter.y / WheelView.size.height))
        .opacity(model.shown ? 1 : 0)
        .animation(.spring(response: 0.34, dampingFraction: 0.72), value: model.shown)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .environment(\.controlActiveState, .key)      // non-key panels get a flatter, more frosted glass
    }

    private func sector(_ e: WheelGlassModel.Entry) -> some View {
        let n = model.entries.count
        let hovered = model.hover == e.id
        let step = 360.0 / Double(n)
        let mid = (-90 + (Double(e.id) + 0.5) * step) * .pi / 180
        let r = (WheelView.outerRadius + WheelView.innerRadius) / 2 + 4
        let c = d / 2
        let shape = SectorShape(index: e.id, count: n, inner: WheelView.innerRadius + 4, outer: WheelView.outerRadius + 4)
        return ZStack {
            VStack(spacing: 3) {
                Image(systemName: e.symbol).font(.system(size: hovered ? 22 : 20, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                Text(e.title).font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .lineLimit(2).multilineTextAlignment(.center).frame(width: n >= 9 ? 74 : 92)
            }
            .foregroundStyle(Color.primary)
            .position(x: c + cos(mid) * r, y: c + sin(mid) * r)
        }
        .frame(width: d, height: d)
        .glassShape(shape, tint: hovered ? Theme.accent.opacity(0.55) : nil, interactive: true, clear: true)
        .overlay { sheen(shape, hovered: hovered) }
        .overlay { rim(shape, hovered: hovered) }
        .background { shape.fill(Color.black.opacity(hovered ? 0.14 : 0.08)).blur(radius: 10).offset(y: 8) }
        .animation(.easeOut(duration: 0.16), value: hovered)
    }

    /// Thick-glass reflection: a soft diagonal highlight across the upper half and a faint caustic along the bottom.
    private func sheen<S: Shape>(_ shape: S, hovered: Bool) -> some View {
        shape.fill(LinearGradient(stops: [.init(color: .white.opacity(hovered ? 0.55 : 0.34), location: 0),
                                          .init(color: .white.opacity(0.06), location: 0.42),
                                          .init(color: .clear, location: 0.62),
                                          .init(color: .white.opacity(0.16), location: 1)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing))
            .allowsHitTesting(false)
    }

    /// Specular rim: bright on the upper-left edge, fading across, with a faint return light bottom-right.
    private func rim<S: Shape>(_ shape: S, hovered: Bool) -> some View {
        shape.stroke(
            LinearGradient(stops: [.init(color: .white.opacity(hovered ? 0.95 : 0.75), location: 0),
                                   .init(color: .white.opacity(0.08), location: 0.45),
                                   .init(color: .white.opacity(0.35), location: 1)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            lineWidth: 1.6)
    }

    private var core: some View {
        VStack(spacing: 2) {
            if let icon = model.fileIcon { Image(nsImage: icon).resizable().frame(width: 46, height: 46) }
            Text(model.layerTitle.uppercased()).font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.accentDeep).padding(.top, 2)
            Text(model.fileLabel).font(.system(size: 10, design: .rounded)).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).frame(width: WheelView.innerRadius * 1.6)
        }
        .frame(width: WheelView.innerRadius * 2 - 6, height: WheelView.innerRadius * 2 - 6)
        .glassShape(Circle(), tint: Theme.accent.opacity(0.30), clear: true)
        .overlay { sheen(Circle(), hovered: false) }
        .overlay { rim(Circle(), hovered: false) }
        .background { Circle().fill(Color.black.opacity(0.10)).blur(radius: 9).offset(y: 6) }
    }
}

// MARK: - Drag & interaction layer (transparent; hit-testing, drop, keyboard, and accessibility)

private final class WheelSectorAccessibilityElement: NSAccessibilityElement {
    let index: Int
    private weak var owner: WheelView?
    private let onPress: @MainActor () -> Bool

    @MainActor
    init(parent: WheelView, index: Int, title: String, onPress: @escaping @MainActor () -> Bool) {
        self.index = index
        self.owner = parent
        self.onPress = onPress
        super.init()
        setAccessibilityParent(parent)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        setAccessibilityTitle(title)
        setAccessibilityEnabled(true)
    }

    override func accessibilityFrame() -> NSRect {
        MainActor.assumeIsolated {
            owner?.sectorScreenFrame(at: index) ?? .zero
        }
    }

    override func accessibilityPerformPress() -> Bool {
        MainActor.assumeIsolated {
            onPress()
        }
    }
}

final class WheelView: NSView {
    static let size = NSSize(width: 440, height: 490)
    static let ringCenter = NSPoint(x: 220, y: 270)
    static let outerRadius: CGFloat = 200
    static let innerRadius: CGFloat = 76
    private var center: NSPoint { Self.ringCenter }

    let model: WheelGlassModel
    var items: [WheelItem] = [] {
        didSet {
            hover = nil
            model.entries = items.enumerated().map { i, item in
                let symbol: String
                switch item.payload {
                case .more: symbol = "chevron.right.circle"
                case .back: symbol = "chevron.left.circle"
                default: symbol = item.symbol ?? "circle"
                }
                return .init(id: i, title: item.title, symbol: symbol)
            }
            rebuildAccessibilityElements()
        }
    }
    var onSelect: ((WheelItem) -> Void)?
    var onPage: ((WheelItem.Payload) -> Void)?
    var onCancel: (() -> Void)?
    var onSwitchLayer: ((WheelLayer) -> Void)?

    private(set) var hover: Int? {
        didSet {
            guard hover != oldValue else { return }
            model.hover = hover
            dwell?.invalidate()
            for (i, element) in sectorAccessibilityElements.enumerated() {
                element.setAccessibilityFocused(hover == i)
            }
            if let h = hover, h < sectorAccessibilityElements.count {
                NSAccessibility.post(element: sectorAccessibilityElements[h], notification: .focusedUIElementChanged)
            } else {
                NSAccessibility.post(element: self, notification: .focusedUIElementChanged)
            }
        }
    }
    private var dwell: Timer?
    private var sectorAccessibilityElements: [WheelSectorAccessibilityElement] = []

    init(frame: NSRect, model: WheelGlassModel) {
        self.model = model
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func debugHover(_ i: Int?) { hover = i }

    func moveHover(by delta: Int) {
        guard !items.isEmpty else { hover = nil; return }
        if let current = hover {
            hover = (current + delta + items.count) % items.count
        } else {
            hover = delta >= 0 ? 0 : items.count - 1
        }
    }

    @discardableResult
    func activate(at index: Int) -> Bool {
        guard index >= 0, index < items.count else { return false }
        dwell?.invalidate()
        let item = items[index]
        switch item.payload {
        case .more, .back:
            onPage?(item.payload)
        case .action, .file:
            onSelect?(item)
        }
        return true
    }

    @discardableResult
    func activateHovered() -> Bool {
        guard let h = hover else { return false }
        return activate(at: h)
    }

    // MARK: Keyboard & pointer

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 124, 125: // Right Arrow, Down Arrow
            moveHover(by: 1)
        case 123, 126: // Left Arrow, Up Arrow
            moveHover(by: -1)
        case 48: // Tab
            moveHover(by: event.modifierFlags.contains(.shift) ? -1 : 1)
        case 36, 76, 49: // Return, Numpad Enter, Space
            _ = activateHovered()
        case 53: // Escape
            if let onCancel { onCancel() } else { WheelController.shared.hide() }
        default:
            switch event.charactersIgnoringModifiers {
            case "\u{19}": // BackTab (Shift+Tab)
                moveHover(by: -1)
            case "1":
                onSwitchLayer?(.convert)
            case "2":
                onSwitchLayer?(.tool)
            case "3":
                onSwitchLayer?(.file)
            default:
                super.keyDown(with: event)
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        hover = index(at: pt)
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard let i = index(at: pt) else { return }
        hover = i
        activate(at: i)
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { model.layerTitle }
    override func accessibilityChildren() -> [Any]? { sectorAccessibilityElements }

    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        guard let window else { return super.accessibilityHitTest(point) }
        let winPt = window.convertPoint(fromScreen: point)
        let localPt = convert(winPt, from: nil)
        if let i = index(at: localPt), i < sectorAccessibilityElements.count {
            return sectorAccessibilityElements[i]
        }
        return super.accessibilityHitTest(point)
    }

    private func rebuildAccessibilityElements() {
        sectorAccessibilityElements = items.enumerated().map { i, item in
            WheelSectorAccessibilityElement(
                parent: self,
                index: i,
                title: item.title,
                onPress: { [weak self] in
                    guard let self else { return false }
                    self.hover = i
                    return self.activate(at: i)
                }
            )
        }
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    func sectorLocalFrame(at index: Int) -> NSRect {
        guard index >= 0, index < items.count else { return .zero }
        let n = items.count
        if n == 1 {
            return NSRect(x: center.x - Self.outerRadius, y: center.y - Self.outerRadius,
                          width: Self.outerRadius * 2, height: Self.outerRadius * 2)
        }
        let step = 2 * Double.pi / Double(n)
        let a0 = Double(index) * step
        let a1 = a0 + step
        let mid = (a0 + a1) / 2
        let angles = [a0, mid, a1]
        let radii = [Self.innerRadius, Self.outerRadius]
        var minX = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        for angle in angles {
            let sx = CGFloat(sin(angle)), cy = CGFloat(cos(angle))
            for radius in radii {
                let px = center.x + radius * sx
                let py = center.y + radius * cy
                minX = min(minX, px)
                maxX = max(maxX, px)
                minY = min(minY, py)
                maxY = max(maxY, py)
            }
        }
        return NSRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }

    func sectorScreenFrame(at index: Int) -> NSRect {
        let local = sectorLocalFrame(at: index)
        guard let window else { return local }
        return window.convertToScreen(convert(local, to: nil))
    }

    // MARK: Hit testing

    private func index(at point: NSPoint) -> Int? {
        guard !items.isEmpty else { return nil }
        let dx = point.x - center.x, dy = point.y - center.y
        let r = hypot(dx, dy)
        guard r >= Self.innerRadius && r <= Self.outerRadius + 10 else { return nil }
        var angle = atan2(dx, dy)           // clockwise from 12 o'clock
        if angle < 0 { angle += 2 * .pi }
        let i = Int(angle / (2 * .pi / Double(items.count)))
        return min(i, items.count - 1)
    }

    private func scheduleDwell() {
        dwell?.invalidate()
        guard let h = hover, h < items.count else { return }
        switch items[h].payload {
        case .more, .back:
            let payload = items[h].payload
            dwell = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
                self?.onPage?(payload)
            }
        default: break
        }
    }

    // MARK: Drag destination

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        DragLog.write("draggingEntered wheel")
        return track(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { track(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { hover = nil }

    private func track(_ sender: NSDraggingInfo) -> NSDragOperation {
        let next = index(at: convert(sender.draggingLocation, from: nil))
        if next != hover {
            hover = next
            scheduleDwell()
        }
        return hover == nil ? [] : .copy
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { hover != nil }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        DragLog.write("performDragOperation at \(convert(sender.draggingLocation, from: nil))")
        guard let i = index(at: convert(sender.draggingLocation, from: nil)), i < items.count else { return false }
        let item = items[i]
        switch item.payload {
        case .more, .back: onPage?(item.payload); return false   // paging is hover-only; a drop there does nothing
        default: onSelect?(item); return true
        }
    }
}

// MARK: - Controller

/// Becomes key without activating the app, so Liquid Glass renders in its full (active-window) form
/// while the drag keeps belonging to Finder.
private final class GlassPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class WheelController {
    static let shared = WheelController()

    private let panel: GlassPanel
    private let model = WheelGlassModel()
    private let view: WheelView
    private(set) var isVisible = false
    private var files: [URL] = []
    private var layer: WheelLayer = .convert
    private var convertActions: [MerAction] = []
    private var toolActions: [MerAction] = []
    private var all: [WheelItem] = []
    private var page = 0

    private init() {
        panel = GlassPanel(contentRect: NSRect(origin: .zero, size: WheelView.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        view = WheelView(frame: NSRect(origin: .zero, size: WheelView.size), model: model)
        let container = NSView(frame: NSRect(origin: .zero, size: WheelView.size))
        let host = NSHostingView(rootView: WheelGlassView(model: model))
        host.frame = container.bounds
        host.sizingOptions = []
        container.addSubview(host)
        container.addSubview(view)
        panel.contentView = container

        view.onSelect = { [weak self] item in self?.handle(item) }
        view.onPage = { [weak self] payload in
            guard let self else { return }
            if case .more = payload { self.page += 1 } else { self.page = max(0, self.page - 1) }
            self.refreshPage()
        }
        view.onCancel = { [weak self] in self?.hide() }
        view.onSwitchLayer = { [weak self] newLayer in self?.setLayer(newLayer) }
    }

    func show(files: [URL], layer: WheelLayer, at mouse: NSPoint) {
        self.files = files
        let actions = ActionRegistry.shared.actions(for: files, kind: nil)
        self.convertActions = actions.filter { $0.kind == .convert }
        self.toolActions = actions.filter { $0.kind == .tool }
        var origin = NSPoint(x: mouse.x - 220, y: mouse.y - 270)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main {
            let f = screen.visibleFrame
            origin.x = min(max(origin.x, f.minX - 10), f.maxX - WheelView.size.width + 10)
            origin.y = min(max(origin.y, f.minY - 30), f.maxY - WheelView.size.height + 10)
        }
        panel.setFrameOrigin(origin)

        model.fileIcon = NSWorkspace.shared.icon(forFile: files[0].path)
        model.fileLabel = files.count == 1 ? files[0].lastPathComponent : Loc.f("%d files", files.count)
        setLayer(layer)

        if !isVisible {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            panel.makeKey()
            panel.makeFirstResponder(view)
            isVisible = true
            DispatchQueue.main.async { self.model.shown = true }
        } else {
            panel.makeFirstResponder(view)
        }
    }

    func setLayer(_ newLayer: WheelLayer) {
        layer = newLayer
        page = 0
        let s = AppSettings.shared
        model.layerTitle = newLayer.title
        let others = WheelLayer.allCases.filter { $0 != newLayer && s.key(for: $0) != .none }
        let hint = others.map { "\(s.key(for: $0).label.prefix(1))  \($0.title)" }.joined(separator: "      ")
        model.hint = hint

        switch newLayer {
        case .convert, .tool:
            let actions = newLayer == .convert ? convertActions : toolActions
            all = actions.map {
                WheelItem(title: $0.displayTitle, symbol: $0.symbol ?? $0.category.symbol, payload: .action($0))
            }
            model.emptyMessage = newLayer == .convert ? Loc.t("No conversions for this file") : Loc.t("No tools for this file")
        case .file:
            all = FileAction.allCases.map { WheelItem(title: $0.title, symbol: $0.symbol, payload: .file($0)) }
        }
        refreshPage()
    }

    private func refreshPage() {
        view.items = Self.paginate(all, page: page)
    }

    /// 9 slots per page: items plus ‹ Back / More › sectors where needed.
    static func paginate(_ items: [WheelItem], page: Int, slots: Int = 9) -> [WheelItem] {
        if items.count <= slots { return items }
        let more = WheelItem(title: Loc.t("More"), symbol: nil, payload: .more)
        let back = WheelItem(title: Loc.t("Back"), symbol: nil, payload: .back)
        var start = 0
        for p in 0..<page { start += (p == 0 ? slots - 1 : slots - 2) }
        let firstPage = page == 0
        let capacity = firstPage ? slots - 1 : slots - 2
        let remaining = items.count - start
        if remaining <= (firstPage ? slots : slots - 1) {
            let slice = Array(items[start...])
            return firstPage ? slice : [back] + slice
        }
        let slice = Array(items[start..<(start + capacity)])
        return firstPage ? slice + [more] : [back] + slice + [more]
    }

    /// Debug: highlight a slice without dragging.
    func debugHover(_ i: Int?) { view.debugHover(i) }

    func hide() {
        guard isVisible else { return }
        isVisible = false
        model.shown = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, !self.isVisible else { return }
            self.panel.orderOut(nil)
        }
    }

    private func handle(_ item: WheelItem) {
        let urls = files
        hide()
        switch item.payload {
        case .action(let action):
            ActionLauncher.launch(action, files: urls)
        case .file(let fa):
            // Let the drag session finish before presenting UI.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { fa.perform(urls) }
        default: break
        }
    }
}

// MARK: - Diagnostics

/// Appends to ~/Library/Logs/Mer/drag.log so drag-detection problems can be diagnosed without a debugger.
enum DragLog {
    private static let url: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Mer", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("drag.log")
    }()
    private static let formatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f
    }()

    static func write(_ message: String) {
        let line = "\(formatter.string(from: Date()))  \(message)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

// MARK: - Drag watcher

@MainActor
final class DragWatcher {
    static let shared = DragWatcher()

    private var monitors: [Any] = []
    private var downCount = 0
    private var tracking = false
    private var timer: Timer?
    private var urls: [URL] = []
    private var currentLayer: WheelLayer?
    private var sawDragThisPress = false

    func start() {
        guard monitors.isEmpty else { return }
        let s = AppSettings.shared
        DragLog.write("watcher start — wheelEnabled=\(s.wheelEnabled) keys: convert=\(s.convertKey.rawValue) tool=\(s.toolKey.rawValue) file=\(s.fileKey.rawValue)")
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] e in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(e.type) } }
        }) { monitors.append(m); DragLog.write("global monitor installed") }
        else { DragLog.write("global monitor FAILED to install") }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        endTracking()
    }

    private func handle(_ type: NSEvent.EventType) {
        guard AppSettings.shared.wheelEnabled else { return }
        switch type {
        case .leftMouseDown:
            downCount = NSPasteboard(name: .drag).changeCount
            sawDragThisPress = false
        case .leftMouseDragged:
            guard !tracking else { return }
            let pb = NSPasteboard(name: .drag)
            if !sawDragThisPress {
                sawDragThisPress = true
                DragLog.write("first drag event — pasteboard changeCount \(downCount) → \(pb.changeCount), types=\(pb.types?.map(\.rawValue).prefix(4) ?? [])")
            }
            guard pb.changeCount != downCount else { return }
            downCount = pb.changeCount
            let found = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
            DragLog.write("drag pasteboard changed — file URLs: \(found.count)")
            guard !found.isEmpty else { return }
            urls = found
            beginTracking()
        case .leftMouseUp:
            endTracking()
        default: break
        }
    }

    private func beginTracking() {
        DragLog.write("tracking drag of \(urls.count) file(s) — hold a modifier key to open the wheel")
        tracking = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func endTracking() {
        let wasTracking = tracking
        tracking = false
        currentLayer = nil
        timer?.invalidate(); timer = nil
        // Give performDragOperation a moment to read the hover state before hiding.
        if wasTracking && WheelController.shared.isVisible {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { WheelController.shared.hide() }
        }
    }

    private func tick() {
        guard tracking else { return }
        if NSEvent.pressedMouseButtons & 1 == 0 { endTracking(); return }
        let wanted = AppSettings.shared.layer(for: NSEvent.modifierFlags)
        if let wanted, wanted != currentLayer {
            DragLog.write("modifier → layer \(wanted) (visible=\(WheelController.shared.isVisible))")
            currentLayer = wanted
            if WheelController.shared.isVisible { WheelController.shared.setLayer(wanted) }
            else { WheelController.shared.show(files: urls, layer: wanted, at: NSEvent.mouseLocation) }
        }
    }
}
