import AppKit
import CoreGraphics
import Foundation

enum ScreenGeometry {
    static var cocoaPrimaryHeight: CGFloat {
        NSScreen.screens.first { $0.frame.origin == .zero }?.frame.height
            ?? NSScreen.screens.first?.frame.height
            ?? 0
    }

    static func cocoaRect(fromCGRect rect: CGRect) -> CGRect {
        cocoaRect(fromCGRect: rect, primaryHeight: cocoaPrimaryHeight)
    }

    nonisolated static func cocoaRect(fromCGRect rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.origin.x,
            y: primaryHeight - rect.origin.y - rect.height,
            width: rect.width,
            height: rect.height
        )
    }

    static func displayID(containingCGRect rect: CGRect) -> CGDirectDisplayID? {
        let screens = NSScreen.screens.map { (id: $0.displayID, frame: $0.frame) }
        return displayID(
            containingCGRect: rect,
            screens: screens,
            cocoaPrimaryHeight: cocoaPrimaryHeight
        ) ?? NSScreen.main?.displayID
    }

    nonisolated static func displayID(
        containingCGRect rect: CGRect,
        screens: [(id: CGDirectDisplayID, frame: CGRect)],
        cocoaPrimaryHeight: CGFloat
    ) -> CGDirectDisplayID? {
        let cocoa = cocoaRect(fromCGRect: rect, primaryHeight: cocoaPrimaryHeight)
        let center = CGPoint(x: cocoa.midX, y: cocoa.midY)
        if let screen = screens.first(where: { $0.frame.contains(center) }) {
            return screen.id
        }
        var best: (CGDirectDisplayID, CGFloat)?
        for screen in screens {
            let intersection = screen.frame.intersection(cocoa)
            let area = intersection.isNull ? 0 : intersection.width * intersection.height
            if area > 0, best == nil || area > best!.1 {
                best = (screen.id, area)
            }
        }
        return best?.0
    }

    static func taskbarFrame(on screen: NSScreen, height: CGFloat) -> CGRect {
        taskbarFrame(screenFrame: screen.frame, height: height)
    }

    /// Full-width bottom strip of the display. Always spans `screenFrame`
    /// horizontally rather than `visibleFrame`: macOS can keep a horizontal
    /// `visibleFrame` inset on the Dock's edge even when the Dock is
    /// auto-hidden (or with Stage Manager), which would leave a visible gap
    /// at the screen edge and pull the Show Desktop slice away from the corner.
    nonisolated static func taskbarFrame(screenFrame: CGRect, height: CGFloat) -> CGRect {
        CGRect(
            x: screenFrame.minX,
            y: screenFrame.minY,
            width: max(0, screenFrame.width),
            height: max(0, height)
        )
    }

    /// Panel frame for a taskbar on `screenFrame`, sliding off the bottom edge
    /// to a 2-point lip when auto-hidden while keeping the full display width.
    nonisolated static func taskbarPanelFrame(
        screenFrame: CGRect,
        height: CGFloat,
        autoHidden: Bool
    ) -> CGRect {
        var frame = taskbarFrame(screenFrame: screenFrame, height: height)
        if autoHidden {
            frame.origin.y = screenFrame.minY - frame.height + 2
        }
        return frame
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        guard let num = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return 0
        }
        return CGDirectDisplayID(num.uint32Value)
    }
}
