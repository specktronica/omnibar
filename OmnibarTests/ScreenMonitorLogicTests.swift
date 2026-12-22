import AppKit
import CoreGraphics
import XCTest
@testable import Omnibar

final class ScreenMonitorLogicTests: XCTestCase {
    func testDesiredDisplayIDsReturnsAllWhenMainDisplayOnlyIsOff() {
        let ids = ScreenMonitorLogic.desiredDisplayIDs(
            allDisplayIDs: [10, 20, 30],
            mainDisplayID: 20,
            mainDisplayOnly: false
        )
        XCTAssertEqual(ids, [10, 20, 30])
    }

    func testDesiredDisplayIDsReturnsMainWhenMainDisplayOnlyIsOn() {
        let ids = ScreenMonitorLogic.desiredDisplayIDs(
            allDisplayIDs: [10, 20, 30],
            mainDisplayID: 20,
            mainDisplayOnly: true
        )
        XCTAssertEqual(ids, [20])
    }

    func testDesiredDisplayIDsFallsBackToFirstWhenMainMissing() {
        let nilMain = ScreenMonitorLogic.desiredDisplayIDs(
            allDisplayIDs: [10, 20],
            mainDisplayID: nil,
            mainDisplayOnly: true
        )
        XCTAssertEqual(nilMain, [10])

        let unknownMain = ScreenMonitorLogic.desiredDisplayIDs(
            allDisplayIDs: [10, 20],
            mainDisplayID: 99,
            mainDisplayOnly: true
        )
        XCTAssertEqual(unknownMain, [10])

        let empty = ScreenMonitorLogic.desiredDisplayIDs(
            allDisplayIDs: [],
            mainDisplayID: 10,
            mainDisplayOnly: true
        )
        XCTAssertEqual(empty, [])
    }

    func testAutoHideDecisionShowsWhenPointerInsideOrMenuOpen() {
        XCTAssertEqual(
            ScreenMonitorLogic.autoHideDecision(
                keepVisible: true,
                isAutoHidden: true,
                hasScheduledHide: false
            ),
            .show
        )
        XCTAssertEqual(
            ScreenMonitorLogic.autoHideDecision(
                keepVisible: true,
                isAutoHidden: false,
                hasScheduledHide: true
            ),
            .show
        )
    }

    func testAutoHideDecisionDoesNotRescheduleWhileTimerPendingOrAlreadyHidden() {
        XCTAssertEqual(
            ScreenMonitorLogic.autoHideDecision(
                keepVisible: false,
                isAutoHidden: false,
                hasScheduledHide: false
            ),
            .scheduleHide
        )
        XCTAssertEqual(
            ScreenMonitorLogic.autoHideDecision(
                keepVisible: false,
                isAutoHidden: false,
                hasScheduledHide: true
            ),
            .keep
        )
        XCTAssertEqual(
            ScreenMonitorLogic.autoHideDecision(
                keepVisible: false,
                isAutoHidden: true,
                hasScheduledHide: false
            ),
            .keep
        )
    }

    @MainActor
    func testTaskItemViewUpdatesAlphaWithoutDrawingAndKeepsItemFresh() {
        let initial = stubWindow(id: 1, title: "Doc", minimized: true, frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        let item1 = TaskItem(id: initial.orderKey, kind: .window(initial))
        let view = TaskItemView(item: item1, settings: .default)
        XCTAssertEqual(view.alphaValue, 0.55, accuracy: 0.001)

        // Frame changes do not change the visual token, yet the stored item should stay current.
        let moved = stubWindow(id: 1, title: "Doc", minimized: true, frame: CGRect(x: 120, y: 80, width: 400, height: 300))
        let item2 = TaskItem(id: moved.orderKey, kind: .window(moved))
        view.apply(item: item2, settings: .default)
        XCTAssertEqual(view.item.primaryWindow?.frame.origin.x, 120)

        let restored = stubWindow(id: 1, title: "Doc", minimized: false)
        view.apply(item: TaskItem(id: restored.orderKey, kind: .window(restored)), settings: .default)
        XCTAssertEqual(view.alphaValue, 1.0, accuracy: 0.001)
    }
}
