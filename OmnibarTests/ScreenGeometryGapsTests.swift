import AppKit
import XCTest
@testable import Omnibar

@MainActor
final class ScreenGeometryGapsTests: XCTestCase {
    func testCocoaRectFlipsYAgainstPrimaryHeight() {
        let rect = CGRect(x: 10, y: 20, width: 100, height: 50)
        let cocoa = ScreenGeometry.cocoaRect(fromCGRect: rect, primaryHeight: 1080)
        XCTAssertEqual(cocoa.origin.x, 10)
        XCTAssertEqual(cocoa.origin.y, 1080 - 20 - 50)
        XCTAssertEqual(cocoa.size, CGSize(width: 100, height: 50))
    }

    func testDisplayIDUsesLargestIntersectionWhenCenterMisses() {
        let screens: [(id: CGDirectDisplayID, frame: CGRect)] = [
            (1, CGRect(x: 0, y: 0, width: 800, height: 600)),
            (2, CGRect(x: 1000, y: 0, width: 800, height: 600))
        ]
        // CG y is flipped to cocoa y = 1080 - 0 - 200 = 880, which still misses both
        // frames (they occupy cocoa y 0...600). Intersection is empty too, so this
        // would return nil. Use a CG rect whose flipped center is in the gap
        // while the frame overlaps both screens.
        let overlapping = ScreenGeometry.displayID(
            containingCGRect: CGRect(x: 600, y: 480, width: 500, height: 100),
            screens: screens,
            cocoaPrimaryHeight: 1080
        )
        // cocoa: y = 1080-480-100=500, height 100 → y 500-600.
        // center x = 850 (gap), y = 550.
        // left intersection width 200, right 100 → display 1.
        XCTAssertEqual(overlapping, 1)
    }

    func testTaskbarFrameAlwaysSpansFullScreenWidth() {
        let screens = [
            CGRect(x: 0, y: 0, width: 1600, height: 900),
            CGRect(x: -2560, y: 0, width: 2560, height: 1440),
            CGRect(x: 2560, y: 0, width: 2560, height: 1440),
            CGRect(x: 1440, y: -300, width: 1920, height: 1080)
        ]
        for screen in screens {
            let bar = ScreenGeometry.taskbarFrame(screenFrame: screen, height: 50)
            XCTAssertEqual(bar, CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: 50))
            XCTAssertEqual(bar.minX, screen.minX)
            XCTAssertEqual(bar.maxX, screen.maxX)
        }
    }

    func testTaskbarPanelFrameKeepsFullWidthWhenAutoHidden() {
        let screen = CGRect(x: 2560, y: 0, width: 2560, height: 1440)
        let shown = ScreenGeometry.taskbarPanelFrame(screenFrame: screen, height: 50, autoHidden: false)
        XCTAssertEqual(shown, CGRect(x: 2560, y: 0, width: 2560, height: 50))

        let hidden = ScreenGeometry.taskbarPanelFrame(screenFrame: screen, height: 50, autoHidden: true)
        XCTAssertEqual(hidden, CGRect(x: 2560, y: -48, width: 2560, height: 50))
        XCTAssertEqual(hidden.minX, screen.minX)
        XCTAssertEqual(hidden.maxX, screen.maxX)
    }

    func testTaskbarFrameOnLiveScreensIgnoresHorizontalVisibleFrameInsets() {
        // Guards against macOS horizontal visibleFrame insets (e.g. a side Dock
        // that still reserves visibleFrame width even when auto-hidden).
        for screen in NSScreen.screens {
            let bar = ScreenGeometry.taskbarFrame(on: screen, height: 50)
            XCTAssertEqual(bar.minX, screen.frame.minX, "Left edge gap on \(screen.localizedName)")
            XCTAssertEqual(bar.maxX, screen.frame.maxX, "Right edge gap on \(screen.localizedName)")
            XCTAssertEqual(bar.width, screen.frame.width, "Width mismatch on \(screen.localizedName)")
            XCTAssertEqual(bar.minY, screen.frame.minY)
            XCTAssertEqual(bar.height, 50)
        }
    }

    func testTaskbarPanelFillsFullScreenWidthWithoutClamping() {
        let height = CGFloat(SettingsStore.shared.settings.taskbarHeight)
        for screen in NSScreen.screens {
            let panel = TaskbarPanel(screen: screen, present: false)
            defer { panel.close() }

            let expected = ScreenGeometry.taskbarFrame(on: screen, height: height)
            XCTAssertEqual(panel.frame, expected, "Panel frame gap on \(screen.localizedName)")
            XCTAssertEqual(panel.constrainFrameRect(expected, to: screen), expected)

            let autoHidden = ScreenGeometry.taskbarPanelFrame(
                screenFrame: screen.frame,
                height: height,
                autoHidden: true
            )
            XCTAssertEqual(panel.constrainFrameRect(autoHidden, to: screen), autoHidden)

            guard let contentView = panel.contentView else {
                XCTFail("Missing contentView on \(screen.localizedName)")
                continue
            }
            contentView.layoutSubtreeIfNeeded()
            XCTAssertEqual(contentView.bounds.width, screen.frame.width)
            XCTAssertEqual(contentView.bounds.height, height)
            for subview in contentView.subviews {
                XCTAssertEqual(subview.frame, contentView.bounds)
            }
            if let taskbarView = contentView.subviews.compactMap({ $0 as? TaskbarView }).first,
               SettingsStore.shared.settings.showDesktopButton {
                XCTAssertEqual(taskbarView.showDesktopButtonFrame().maxX, screen.frame.width)
            }
        }
    }

    func testDisplayIDReturnsNilWhenNoOverlap() {
        let screens: [(id: CGDirectDisplayID, frame: CGRect)] = [
            (1, CGRect(x: 0, y: 0, width: 800, height: 600))
        ]
        let missed = ScreenGeometry.displayID(
            containingCGRect: CGRect(x: 9000, y: 0, width: 100, height: 100),
            screens: screens,
            cocoaPrimaryHeight: 1080
        )
        XCTAssertNil(missed)
    }
}
