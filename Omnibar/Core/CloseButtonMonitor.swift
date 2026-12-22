import AppKit
import CoreGraphics
import Foundation

/// Decides when a click on an app's own red close button should quit the app:
/// once the clicked window is gone and Omnibar lists no other window for it.
struct CloseButtonQuitTracker {
    struct Pending: Equatable {
        let windowID: CGWindowID
        let pid: pid_t
        let expiresAt: Date
        /// Every window Omnibar has listed for the app while waiting, the
        /// clicked one included.
        var knownWindowIDs: Set<CGWindowID>
        var closedAt: Date?
    }

    /// Long enough to answer a "save changes?" dialog before the window closes.
    static let closeTimeout: TimeInterval = 60
    /// After the clicked window is gone, how long to wait for the app's other
    /// windows to go too. Tabs in that window close with it, possibly a scan later.
    static let settleTime: TimeInterval = 3

    private(set) var pending: [Pending] = []
    var hasPending: Bool { !pending.isEmpty }

    /// Only windows Omnibar lists, so a palette, a blacklisted app, or a system
    /// window is never watched.
    static func shouldWatch(
        windowID: CGWindowID,
        pid: pid_t,
        windows: [WindowInfo],
        settings: AppSettings
    ) -> Bool {
        guard settings.quitAppOnLastWindowClose,
              let window = windows.first(where: { $0.id == windowID && $0.pid == pid }) else {
            return false
        }
        if let bundleID = window.bundleID, WindowActions.neverQuitOnLastWindowClose.contains(bundleID) {
            return false
        }
        return true
    }

    mutating func watch(windowID: CGWindowID, pid: pid_t, windows: [WindowInfo], now: Date = Date()) {
        pending.removeAll { $0.windowID == windowID && $0.pid == pid }
        let known = Set(windows.filter { $0.pid == pid }.map(\.id)).union([windowID])
        pending.append(Pending(
            windowID: windowID,
            pid: pid,
            expiresAt: now.addingTimeInterval(Self.closeTimeout),
            knownWindowIDs: known
        ))
    }

    mutating func cancelAll() {
        pending.removeAll()
    }

    /// Call after each scan. `confirm` double-checks a quit against the
    /// window server and the app, since a scan can miss windows of a slow app.
    mutating func update(
        windows: [WindowInfo],
        now: Date = Date(),
        confirm: (Pending) -> Bool,
        quit: (pid_t) -> Void
    ) {
        var kept: [Pending] = []
        var quitPIDs = Set<pid_t>()
        for var entry in pending {
            if quitPIDs.contains(entry.pid) { continue }
            let appWindows = windows.filter { $0.pid == entry.pid }
            entry.knownWindowIDs.formUnion(appWindows.map(\.id))

            if appWindows.contains(where: { $0.id == entry.windowID }) {
                // Still open, or back after a scan that missed it.
                entry.closedAt = nil
                if now < entry.expiresAt {
                    kept.append(entry)
                }
                continue
            }

            let closedAt = entry.closedAt ?? now
            entry.closedAt = closedAt
            if appWindows.isEmpty, confirm(entry) {
                quitPIDs.insert(entry.pid)
                quit(entry.pid)
                continue
            }
            if now < closedAt.addingTimeInterval(Self.settleTime) {
                kept.append(entry)
            }
        }
        pending = kept.filter { !quitPIDs.contains($0.pid) }
    }
}

/// Watches clicks on other apps' red close buttons. With
/// `quitAppOnLastWindowClose` on, the app quits once that click has closed its
/// last window. The click itself always goes through, so the app closes the
/// window as usual and can ask about unsaved changes first.
final class CloseButtonMonitor {
    static let shared = CloseButtonMonitor()

    private var monitor: Any?
    private var settingsObserver: NSObjectProtocol?
    private var tracker = CloseButtonQuitTracker()
    private let hitTestQueue = DispatchQueue(label: "io.specktronica.omnibar.close-button", qos: .userInitiated)

    func start() {
        if settingsObserver == nil {
            settingsObserver = NotificationCenter.default.addObserver(
                forName: .omnibarSettingsDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.syncMonitorWithSettings()
                }
            }
        }
        syncMonitorWithSettings()
    }

    func stop() {
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
            self.settingsObserver = nil
        }
        removeMonitor()
        tracker.cancelAll()
    }

    private func syncMonitorWithSettings() {
        if SettingsStore.shared.settings.quitAppOnLastWindowClose {
            installMonitorIfNeeded()
        } else {
            removeMonitor()
            tracker.cancelAll()
        }
    }

    private func installMonitorIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { event in
            let location = closeButtonClickLocation(event)
            Task { @MainActor in
                CloseButtonMonitor.shared.handleClick(at: location)
            }
        }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    /// Called by `WindowTracker` after every scan.
    func scanDidFinish(windows: [WindowInfo]) {
        guard tracker.hasPending else { return }
        guard SettingsStore.shared.settings.quitAppOnLastWindowClose else {
            tracker.cancelAll()
            return
        }
        tracker.update(windows: windows, confirm: Self.confirmClosed, quit: { pid in
            WindowActions.quit(pid: pid)
        })
    }

    private func handleClick(at location: CGPoint?) {
        guard SettingsStore.shared.settings.quitAppOnLastWindowClose,
              let location else {
            return
        }
        let windows = WindowTracker.shared.snapshot.windows
        // A close button sits inside its window, so skip clicks over nothing Omnibar lists.
        guard windows.contains(where: { $0.isOnScreen && $0.frame.contains(location) }) else {
            return
        }
        // Hit-testing asks the clicked app, which can be slow, so keep it off the main thread.
        hitTestQueue.async {
            guard let hit = AXBridge.closeButtonWindow(at: location) else {
                return
            }
            Task { @MainActor in
                CloseButtonMonitor.shared.watch(pid: hit.pid, windowID: hit.windowID, windows: windows)
            }
        }
    }

    /// `windows` is the list at click time, in case a scan finished in between.
    private func watch(pid: pid_t, windowID: CGWindowID, windows: [WindowInfo]) {
        guard pid != ProcessInfo.processInfo.processIdentifier else {
            return
        }
        guard CloseButtonQuitTracker.shouldWatch(
            windowID: windowID,
            pid: pid,
            windows: windows,
            settings: SettingsStore.shared.settings
        ) else {
            return
        }
        tracker.watch(windowID: windowID, pid: pid, windows: windows)
    }

    /// The window server must agree the clicked window is gone, and the app
    /// must answer and report none of the windows Omnibar saw for it.
    private static func confirmClosed(_ entry: CloseButtonQuitTracker.Pending) -> Bool {
        if CGSBridge.shared.isWindowOrderedIn(entry.windowID) == true {
            return false
        }
        guard let open = AXBridge.windowIDsIfAnswered(forApp: entry.pid) else {
            return false
        }
        return open.intersection(entry.knownWindowIDs).isEmpty
    }
}

/// Global CG coordinates (top-left origin), the space Accessibility hit-tests in.
private nonisolated func closeButtonClickLocation(_ event: NSEvent) -> CGPoint? {
    event.cgEvent?.location
}
