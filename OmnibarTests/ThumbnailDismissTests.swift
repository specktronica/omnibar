import XCTest
@testable import Omnibar

@MainActor
final class ThumbnailDismissTests: XCTestCase {
    private let anchor = CGRect(x: 200, y: 0, width: 60, height: 40)
    private let popover = CGRect(x: 110, y: 48, width: 240, height: 160)

    func testBridgeFrameSpansGapBetweenAnchorAndPopover() {
        let bridge = ThumbnailDismissState.bridgeFrame(anchor: anchor, popover: popover)
        XCTAssertEqual(bridge, CGRect(x: 110, y: 40, width: 240, height: 8))
    }

    func testPointerInAnchorAndPopoverStaysOpen() {
        var state = ThumbnailDismissState()
        let start = Date(timeIntervalSinceReferenceDate: 100)
        state.present(
            popoverFrame: popover,
            anchorFrame: anchor,
            pointer: CGPoint(x: 230, y: 20),
            frontPID: 100,
            now: start
        )

        XCTAssertEqual(state.handlePointer(CGPoint(x: 230, y: 20), now: start.addingTimeInterval(5)), .keepOpen)
        XCTAssertEqual(state.handlePointer(CGPoint(x: 200, y: 100), now: start.addingTimeInterval(6)), .keepOpen)
    }

    func testCrossingBridgeFromAnchorToPopoverWithinGraceStaysOpen() {
        var state = ThumbnailDismissState()
        let start = Date(timeIntervalSinceReferenceDate: 100)
        state.present(
            popoverFrame: popover,
            anchorFrame: anchor,
            pointer: CGPoint(x: 230, y: 20),
            frontPID: 100,
            now: start
        )

        // Move through the 8pt gap into the popover before grace expires.
        XCTAssertEqual(state.handlePointer(CGPoint(x: 230, y: 44), now: start.addingTimeInterval(0.05)), .keepOpen)
        XCTAssertEqual(state.handlePointer(CGPoint(x: 230, y: 60), now: start.addingTimeInterval(0.10)), .keepOpen)
        // Staying in the popover past the earlier leave timestamp must not dismiss.
        XCTAssertEqual(state.handlePointer(CGPoint(x: 230, y: 80), now: start.addingTimeInterval(1.0)), .keepOpen)
    }

    func testLeavingAnchorPastGraceDismissesAndRestoresFocus() {
        var state = ThumbnailDismissState()
        let start = Date(timeIntervalSinceReferenceDate: 100)
        state.present(
            popoverFrame: popover,
            anchorFrame: anchor,
            pointer: CGPoint(x: 230, y: 20),
            frontPID: 100,
            now: start
        )

        let outside = CGPoint(x: 500, y: 300)
        XCTAssertEqual(state.handlePointer(outside, now: start), .keepOpen)
        XCTAssertEqual(state.handlePointer(outside, now: start.addingTimeInterval(0.1)), .keepOpen)
        XCTAssertEqual(
            state.handlePointer(outside, now: start.addingTimeInterval(ThumbnailDismissState.leaveGraceDuration)),
            .dismiss(restoreFocus: true)
        )
    }

    func testLeavingPopoverAwayFromBridgeDismissesImmediately() {
        var state = ThumbnailDismissState()
        let start = Date(timeIntervalSinceReferenceDate: 100)
        state.present(
            popoverFrame: popover,
            anchorFrame: anchor,
            pointer: CGPoint(x: 230, y: 20),
            frontPID: 100,
            now: start
        )

        XCTAssertEqual(state.handlePointer(CGPoint(x: 200, y: 100), now: start), .keepOpen)
        // Exiting the top or side of the popover dismisses immediately.
        XCTAssertEqual(state.handlePointer(CGPoint(x: 200, y: 220), now: start.addingTimeInterval(0.01)), .dismiss(restoreFocus: true))
    }

    func testMovingFromPopoverBackToAnchorThroughBridgeStaysOpenAndResetsRegion() {
        var state = ThumbnailDismissState()
        let start = Date(timeIntervalSinceReferenceDate: 100)
        state.present(
            popoverFrame: popover,
            anchorFrame: anchor,
            pointer: CGPoint(x: 230, y: 20),
            frontPID: 100,
            now: start
        )

        // Enter popover, move down through the bridge, land back on anchor.
        XCTAssertEqual(state.handlePointer(CGPoint(x: 200, y: 100), now: start), .keepOpen)
        XCTAssertEqual(state.handlePointer(CGPoint(x: 220, y: 44), now: start.addingTimeInterval(0.05)), .keepOpen)
        XCTAssertEqual(state.handlePointer(CGPoint(x: 220, y: 20), now: start.addingTimeInterval(0.10)), .keepOpen)
        // Leaving the anchor horizontally now gets the normal grace window instead of immediate dismiss.
        XCTAssertEqual(state.handlePointer(CGPoint(x: 150, y: 20), now: start.addingTimeInterval(0.15)), .keepOpen)
    }

    func testMouseDownOutsideDismissesWithoutRestoringFocus() {
        XCTAssertEqual(ThumbnailDismissState.handleMouseDown(insidePopover: true), .keepOpen)
        XCTAssertEqual(ThumbnailDismissState.handleMouseDown(insidePopover: false), .dismiss(restoreFocus: false))
    }

    func testKeyDownEscapeRestoresFocusWhileOtherKeysDoNot() {
        XCTAssertEqual(ThumbnailDismissState.handleKeyDown(keyCode: 53), .dismiss(restoreFocus: true))
        XCTAssertEqual(ThumbnailDismissState.handleKeyDown(keyCode: 48), .dismiss(restoreFocus: false))
    }

    func testExternalAppActivationDismissesWithoutRestoringFocus() {
        var state = ThumbnailDismissState()
        let start = Date(timeIntervalSinceReferenceDate: 100)
        state.present(
            popoverFrame: popover,
            anchorFrame: anchor,
            pointer: CGPoint(x: 230, y: 20),
            frontPID: 100,
            now: start
        )

        XCTAssertEqual(state.handleActiveAppChanged(pid: 100, now: start), .keepOpen)
        XCTAssertEqual(state.handleActiveAppChanged(pid: 200, now: start.addingTimeInterval(0.1)), .dismiss(restoreFocus: false))
    }

    func testSelfInitiatedHoverPeekActivationIsAllowed() {
        var state = ThumbnailDismissState()
        let start = Date(timeIntervalSinceReferenceDate: 100)
        state.present(
            popoverFrame: popover,
            anchorFrame: anchor,
            pointer: CGPoint(x: 200, y: 100),
            frontPID: 100,
            now: start
        )

        state.noteSelfActivation(pid: 200, now: start)
        // Before macOS finishes activating 200, polling still sees 100.
        XCTAssertEqual(state.poll(pointer: CGPoint(x: 200, y: 100), frontPID: 100, now: start.addingTimeInterval(0.05)), .keepOpen)
        // Notification arrives for 200 -> accepted and becomes the new expected front PID.
        XCTAssertEqual(state.handleActiveAppChanged(pid: 200, now: start.addingTimeInterval(0.10)), .keepOpen)
        XCTAssertEqual(state.expectedFrontPID, 200)
        // Later external switch to 300 dismisses without stealing focus.
        XCTAssertEqual(state.handleActiveAppChanged(pid: 300, now: start.addingTimeInterval(0.20)), .dismiss(restoreFocus: false))
    }

    func testPollAcceptsSelfActivationThenIgnoresDuplicateNotification() {
        var state = ThumbnailDismissState()
        let start = Date(timeIntervalSinceReferenceDate: 100)
        state.present(
            popoverFrame: popover,
            anchorFrame: anchor,
            pointer: CGPoint(x: 200, y: 100),
            frontPID: 100,
            now: start
        )

        state.noteSelfActivation(pid: 200, now: start)
        XCTAssertEqual(state.poll(pointer: CGPoint(x: 200, y: 100), frontPID: 200, now: start.addingTimeInterval(0.1)), .keepOpen)
        XCTAssertEqual(state.handleActiveAppChanged(pid: 200, now: start.addingTimeInterval(0.12)), .keepOpen)
    }

    func testExpiredSelfActivationDoesNotSuppressExternalFocusChange() {
        var state = ThumbnailDismissState()
        let start = Date(timeIntervalSinceReferenceDate: 100)
        state.present(
            popoverFrame: popover,
            anchorFrame: anchor,
            pointer: CGPoint(x: 200, y: 100),
            frontPID: 100,
            now: start
        )

        state.noteSelfActivation(pid: 200, now: start)
        let afterWindow = start.addingTimeInterval(ThumbnailDismissState.selfActivationWindow + 0.1)
        XCTAssertEqual(state.handleActiveAppChanged(pid: 200, now: afterWindow), .dismiss(restoreFocus: false))
    }

    func testPollDismissesOnExternalFocusChangeEvenWhilePointerStaysOnAnchor() {
        var state = ThumbnailDismissState()
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let inAnchor = CGPoint(x: 230, y: 20)
        state.present(
            popoverFrame: popover,
            anchorFrame: anchor,
            pointer: inAnchor,
            frontPID: 100,
            now: start
        )

        XCTAssertEqual(
            state.poll(pointer: inAnchor, frontPID: 300, now: start.addingTimeInterval(0.2)),
            .dismiss(restoreFocus: false)
        )
    }
}
