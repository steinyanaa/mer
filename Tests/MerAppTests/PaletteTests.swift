import AppKit
import Foundation
import MerCore
import XCTest
@testable import MerApp

final class PaletteTests: XCTestCase {
    private func makeAction(id: String, kind: ActionKind, title: String, category: Category = .image) -> MerAction {
        MerAction(
            id: id,
            kind: kind,
            title: title,
            category: category,
            engine: "test",
            accepts: { _ in true },
            work: { inputs, _ in inputs }
        )
    }

    @MainActor
    func testPaletteModelCachesActionsIconAndResultsAcrossMoves() {
        let sampleActions = [
            makeAction(id: "conv.jpg", kind: .convert, title: "JPG"),
            makeAction(id: "conv.webp", kind: .convert, title: "WebP"),
            makeAction(id: "tool.resize", kind: .tool, title: "Resize"),
        ]
        let file = URL(fileURLWithPath: "/tmp/sample.png")

        var actionsCalls = 0
        var searchCalls = 0
        var iconCalls = 0

        let model = PaletteModel(
            files: [file],
            pending: nil,
            actionsProvider: { _ in
                actionsCalls += 1
                return sampleActions
            },
            searchProvider: { query, actions in
                searchCalls += 1
                return ActionRegistry.shared.search(query, in: actions)
            },
            iconProvider: { _ in
                iconCalls += 1
                return NSImage()
            }
        )

        XCTAssertEqual(actionsCalls, 1)
        XCTAssertEqual(iconCalls, 1)
        XCTAssertEqual(searchCalls, 1)
        XCTAssertEqual(model.results.map(\.id), ["conv.jpg", "conv.webp", "tool.resize"])

        // Arrow navigation and repeated reads must not recompute actions, icon, or search results.
        model.move(1)
        XCTAssertEqual(model.selected, 1)
        model.move(1)
        XCTAssertEqual(model.selected, 2)
        model.move(1)
        XCTAssertEqual(model.selected, 0)
        model.move(-1)
        XCTAssertEqual(model.selected, 2)
        _ = model.results
        XCTAssertEqual(actionsCalls, 1)
        XCTAssertEqual(iconCalls, 1)
        XCTAssertEqual(searchCalls, 1)

        // Setting the same query value is a no-op.
        model.query = ""
        XCTAssertEqual(searchCalls, 1)

        // Changing query refreshes cached results without reloading baseActions.
        model.query = "jpg"
        XCTAssertEqual(actionsCalls, 1)
        XCTAssertEqual(searchCalls, 2)
        XCTAssertEqual(model.results.map(\.id), ["conv.jpg"])

        model.query = ""
        XCTAssertEqual(searchCalls, 3)
        XCTAssertEqual(model.results.count, 3)

        // Changing scope filters cached baseActions in memory.
        model.scope = .convert
        XCTAssertEqual(actionsCalls, 1)
        XCTAssertEqual(searchCalls, 4)
        XCTAssertEqual(model.results.map(\.id), ["conv.jpg", "conv.webp"])

        model.scope = .tool
        XCTAssertEqual(actionsCalls, 1)
        XCTAssertEqual(searchCalls, 5)
        XCTAssertEqual(model.results.map(\.id), ["tool.resize"])

        model.cycleScope()
        XCTAssertEqual(model.scope, .all)
        XCTAssertEqual(model.selected, 0)
        XCTAssertEqual(actionsCalls, 1)
        XCTAssertEqual(searchCalls, 6)
        XCTAssertEqual(model.results.count, 3)
    }

    @MainActor
    func testPaletteControllerCloseRemovesObserverToken() {
        let nc = NotificationCenter()
        let controller = PaletteController(notificationCenter: nc)

        // Closing when nothing is open must be a safe no-op.
        controller.close()
        XCTAssertFalse(controller.hasResignKeyObserver)

        let firstWindow = NSObject()
        controller.installResignKeyObserver(for: firstWindow)
        XCTAssertTrue(controller.hasResignKeyObserver)

        // Closing removes the stored observer token.
        controller.close()
        XCTAssertFalse(controller.hasResignKeyObserver)

        // Re-installing an observer before close must remove the prior observer.
        let secondWindow = NSObject()
        controller.installResignKeyObserver(for: firstWindow)
        controller.installResignKeyObserver(for: secondWindow)
        XCTAssertTrue(controller.hasResignKeyObserver)

        nc.post(name: NSWindow.didResignKeyNotification, object: firstWindow)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(controller.hasResignKeyObserver)

        nc.post(name: NSWindow.didResignKeyNotification, object: secondWindow)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertFalse(controller.hasResignKeyObserver)
    }
}
