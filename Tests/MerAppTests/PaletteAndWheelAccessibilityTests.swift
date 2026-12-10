import XCTest
import AppKit
@testable import MerApp
@testable import MerCore

@MainActor
final class PaletteAndWheelAccessibilityTests: XCTestCase {
    private let sampleFile = URL(fileURLWithPath: "/tmp/example.png")

    // MARK: - PaletteModel FileAction tests

    func testPaletteModelIncludesAllFileActionsInFileAndAllScopes() {
        let model = PaletteModel(files: [sampleFile], pending: nil)

        model.scope = .file
        let fileScopeActions = model.results.compactMap { item -> FileAction? in
            if case .file(let fa) = item { return fa }
            return nil
        }
        XCTAssertEqual(fileScopeActions, FileAction.allCases)
        XCTAssertEqual(model.results.count, FileAction.allCases.count)

        model.scope = .all
        let allScopeFileActions = model.results.compactMap { item -> FileAction? in
            if case .file(let fa) = item { return fa }
            return nil
        }
        XCTAssertEqual(allScopeFileActions, FileAction.allCases)

        model.scope = .convert
        XCTAssertTrue(model.results.allSatisfy {
            if case .action(let a) = $0 { return a.kind == .convert }
            return false
        })

        model.scope = .tool
        XCTAssertTrue(model.results.allSatisfy {
            if case .action(let a) = $0 { return a.kind == .tool }
            return false
        })
    }

    func testPaletteModelFiltersFileActionsByQuery() {
        let model = PaletteModel(files: [sampleFile], pending: nil)
        model.scope = .file
        model.query = "airdrop"

        let matches = model.results.compactMap { item -> FileAction? in
            if case .file(let fa) = item { return fa }
            return nil
        }
        XCTAssertEqual(matches, [.airdrop])

        model.scope = .all
        model.query = "copy path"
        let allMatches = model.results.compactMap { item -> FileAction? in
            if case .file(let fa) = item { return fa }
            return nil
        }
        XCTAssertEqual(allMatches, [.copyPath])
    }

    func testPaletteModelClosesBeforePerformingFileAction() {
        let model = PaletteModel(files: [sampleFile], pending: nil)
        model.scope = .file

        var events: [String] = []
        model.onClose = { events.append("close") }
        model.performFileAction = { action, urls in
            events.append("perform:\(action.rawValue):\(urls.count)")
        }

        model.selected = 0
        model.chooseSelected()

        XCTAssertEqual(events, ["close", "perform:\(FileAction.allCases[0].rawValue):1"])
    }

    func testPaletteModelReturnsEmptyResultsWhenNoFiles() {
        let model = PaletteModel(files: [], pending: nil)
        model.scope = .file
        XCTAssertTrue(model.results.isEmpty)
        model.scope = .all
        XCTAssertTrue(model.results.isEmpty)
    }

    // MARK: - WheelController pagination tests

    func testWheelControllerPaginate() {
        let small = makeItems(count: 7)
        let smallPage = WheelController.paginate(small, page: 0, slots: 9)
        XCTAssertEqual(smallPage.map(\.title), small.map(\.title))

        let many = makeItems(count: 17)

        // Page 0: 8 items + More
        let p0 = WheelController.paginate(many, page: 0, slots: 9)
        XCTAssertEqual(p0.count, 9)
        XCTAssertEqual(p0.first?.title, "Item 0")
        XCTAssertEqual(p0[7].title, "Item 7")
        if case .more = p0[8].payload {} else { XCTFail("Expected .more on page 0") }

        // Page 1: Back + 7 items + More (indices 8..14)
        let p1 = WheelController.paginate(many, page: 1, slots: 9)
        XCTAssertEqual(p1.count, 9)
        if case .back = p1[0].payload {} else { XCTFail("Expected .back on page 1") }
        XCTAssertEqual(p1[1].title, "Item 8")
        XCTAssertEqual(p1[7].title, "Item 14")
        if case .more = p1[8].payload {} else { XCTFail("Expected .more on page 1") }

        // Page 2: Back + remaining 2 items (indices 15..16)
        let p2 = WheelController.paginate(many, page: 2, slots: 9)
        XCTAssertEqual(p2.count, 3)
        if case .back = p2[0].payload {} else { XCTFail("Expected .back on page 2") }
        XCTAssertEqual(p2[1].title, "Item 15")
        XCTAssertEqual(p2[2].title, "Item 16")
    }

    // MARK: - WheelView keyboard, click, and accessibility tests

    func testWheelViewKeyboardNavigationAndActivation() {
        let model = WheelGlassModel()
        let view = WheelView(frame: NSRect(origin: .zero, size: WheelView.size), model: model)
        XCTAssertTrue(view.acceptsFirstResponder)
        XCTAssertTrue(view.acceptsFirstMouse(for: nil))

        view.items = [
            WheelItem(title: "AirDrop", symbol: "airplayaudio", payload: .file(.airdrop)),
            WheelItem(title: "Copy", symbol: "doc.on.doc", payload: .file(.copy)),
            WheelItem(title: "More", symbol: nil, payload: .more),
        ]

        var selectedTitle: String?
        var pagedPayload: WheelItem.Payload?
        var cancelled = false
        var switchedLayers: [WheelLayer] = []

        view.onSelect = { selectedTitle = $0.title }
        view.onPage = { pagedPayload = $0 }
        view.onCancel = { cancelled = true }
        view.onSwitchLayer = { switchedLayers.append($0) }

        // Right arrow moves hover from nil -> 0 -> 1
        view.keyDown(with: makeKeyEvent(keyCode: 124))
        XCTAssertEqual(view.hover, 0)
        view.keyDown(with: makeKeyEvent(keyCode: 124))
        XCTAssertEqual(view.hover, 1)

        // Return activates hovered item ("Copy")
        view.keyDown(with: makeKeyEvent(keyCode: 36, chars: "\r"))
        XCTAssertEqual(selectedTitle, "Copy")

        // Tab moves hover to index 2 ("More"), Space triggers onPage immediately
        view.keyDown(with: makeKeyEvent(keyCode: 48, chars: "\t"))
        XCTAssertEqual(view.hover, 2)
        view.keyDown(with: makeKeyEvent(keyCode: 49, chars: " "))
        if case .more = pagedPayload {} else { XCTFail("Expected .more page payload on Space") }

        // Shift+Tab wraps backwards to index 1
        view.keyDown(with: makeKeyEvent(keyCode: 48, chars: "\t", modifiers: .shift))
        XCTAssertEqual(view.hover, 1)

        // Layer-switch keys 1, 2, 3
        view.keyDown(with: makeKeyEvent(keyCode: 18, chars: "1"))
        view.keyDown(with: makeKeyEvent(keyCode: 19, chars: "2"))
        view.keyDown(with: makeKeyEvent(keyCode: 20, chars: "3"))
        XCTAssertEqual(switchedLayers, [.convert, .tool, .file])

        // Escape cancels
        view.keyDown(with: makeKeyEvent(keyCode: 53, chars: "\u{1b}"))
        XCTAssertTrue(cancelled)
    }

    func testWheelViewSingleClickActivatesSector() {
        let model = WheelGlassModel()
        let view = WheelView(frame: NSRect(origin: .zero, size: WheelView.size), model: model)
        view.items = [
            WheelItem(title: "AirDrop", symbol: "airplayaudio", payload: .file(.airdrop)),
            WheelItem(title: "Copy", symbol: "doc.on.doc", payload: .file(.copy)),
            WheelItem(title: "Reveal", symbol: "magnifyingglass", payload: .file(.reveal)),
            WheelItem(title: "Terminal", symbol: "terminal", payload: .file(.terminal)),
        ]

        var selectedTitle: String?
        view.onSelect = { selectedTitle = $0.title }

        // Sector 0 midpoint (45° clockwise from 12 o'clock at mid-radius)
        let midRadius = (WheelView.innerRadius + WheelView.outerRadius) / 2
        let angle = Double.pi / 4
        let clickPoint = NSPoint(
            x: WheelView.ringCenter.x + midRadius * CGFloat(sin(angle)),
            y: WheelView.ringCenter.y + midRadius * CGFloat(cos(angle))
        )
        let upEvent = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: clickPoint,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1.0
        )!
        view.mouseUp(with: upEvent)
        XCTAssertEqual(selectedTitle, "AirDrop")
    }

    func testWheelViewAccessibilityChildrenAndPress() {
        let model = WheelGlassModel()
        let view = WheelView(frame: NSRect(origin: .zero, size: WheelView.size), model: model)
        view.items = FileAction.allCases.map {
            WheelItem(title: $0.title, symbol: $0.symbol, payload: .file($0))
        }

        XCTAssertFalse(view.isAccessibilityElement())
        XCTAssertEqual(view.accessibilityRole(), .group)

        let children = view.accessibilityChildren() as? [NSAccessibilityElement]
        XCTAssertEqual(children?.count, FileAction.allCases.count)

        let labels = children?.compactMap { $0.accessibilityLabel() }
        XCTAssertEqual(labels, FileAction.allCases.map(\.title))

        for child in children ?? [] {
            XCTAssertEqual(child.accessibilityRole(), .button)
            let frame = child.accessibilityFrame()
            XCTAssertGreaterThan(frame.width, 0)
            XCTAssertGreaterThan(frame.height, 0)
        }

        var pressedTitle: String?
        view.onSelect = { pressedTitle = $0.title }
        XCTAssertTrue(children?[2].accessibilityPerformPress() == true)
        XCTAssertEqual(pressedTitle, FileAction.allCases[2].title)
    }

    // MARK: - Helpers

    private func makeItems(count: Int) -> [WheelItem] {
        (0..<count).map { i in
            WheelItem(title: "Item \(i)", symbol: "circle", payload: .file(.copy))
        }
    }

    private func makeKeyEvent(keyCode: UInt16, chars: String = "", modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: chars,
            charactersIgnoringModifiers: chars,
            isARepeat: false,
            keyCode: keyCode
        )!
    }
}
