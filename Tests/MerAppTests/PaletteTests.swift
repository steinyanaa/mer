import AppKit
import Foundation
import XCTest
@testable import MerApp
@testable import MerCore

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0

    var value: Int {
        lock.lock(); defer { lock.unlock() }
        return _value
    }

    func increment() {
        lock.lock(); _value += 1; lock.unlock()
    }
}

final class PaletteTests: XCTestCase {
    private func makeAction(
        id: String,
        kind: ActionKind,
        title: String,
        category: Category = .image,
        counter: CallCounter? = nil
    ) -> MerAction {
        MerAction(
            id: id,
            kind: kind,
            title: title,
            category: category,
            engine: "test",
            accepts: { _ in
                counter?.increment()
                return true
            },
            work: { inputs, _ in inputs }
        )
    }

    @MainActor
    func testPaletteModelCachesActionsIconAndResultsAcrossMoves() {
        let acceptsCounter = CallCounter()
        let sampleActions = [
            makeAction(id: "conv.jpg", kind: .convert, title: "JPG", counter: acceptsCounter),
            makeAction(id: "conv.webp", kind: .convert, title: "WebP", counter: acceptsCounter),
            makeAction(id: "tool.resize", kind: .tool, title: "Resize", counter: acceptsCounter),
        ]
        let registry = ActionRegistry(actions: sampleActions)
        let file = URL(fileURLWithPath: "/tmp/sample.png")

        var iconCalls = 0

        let model = PaletteModel(
            files: [file],
            pending: nil,
            registry: registry,
            iconProvider: { _ in
                iconCalls += 1
                return NSImage()
            }
        )

        XCTAssertEqual(acceptsCounter.value, sampleActions.count)
        XCTAssertEqual(iconCalls, 1)
        XCTAssertEqual(model.results.map(\.id), ["conv.jpg", "conv.webp", "tool.resize"])

        // Arrow navigation and repeated reads must not recompute actions or icon.
        model.move(1)
        XCTAssertEqual(model.selected, 1)
        model.move(1)
        XCTAssertEqual(model.selected, 2)
        model.move(1)
        XCTAssertEqual(model.selected, 0)
        model.move(-1)
        XCTAssertEqual(model.selected, 2)
        _ = model.results
        XCTAssertEqual(acceptsCounter.value, sampleActions.count)
        XCTAssertEqual(iconCalls, 1)

        // Setting the same query value is a no-op.
        model.query = ""
        XCTAssertEqual(acceptsCounter.value, sampleActions.count)
        XCTAssertEqual(model.results.count, 3)

        // Changing query refreshes cached results without reloading actions from registry.
        model.query = "jpg"
        XCTAssertEqual(acceptsCounter.value, sampleActions.count)
        XCTAssertEqual(model.results.map(\.id), ["conv.jpg"])

        model.query = ""
        XCTAssertEqual(acceptsCounter.value, sampleActions.count)
        XCTAssertEqual(model.results.count, 3)

        // Changing scope serves from pre-partitioned cached arrays without reloading actions.
        model.scope = .convert
        XCTAssertEqual(acceptsCounter.value, sampleActions.count)
        XCTAssertEqual(model.results.map(\.id), ["conv.jpg", "conv.webp"])

        model.scope = .tool
        XCTAssertEqual(acceptsCounter.value, sampleActions.count)
        XCTAssertEqual(model.results.map(\.id), ["tool.resize"])

        model.cycleScope()
        XCTAssertEqual(model.scope, .all)
        XCTAssertEqual(model.selected, 0)
        XCTAssertEqual(acceptsCounter.value, sampleActions.count)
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
