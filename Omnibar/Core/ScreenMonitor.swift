import AppKit
import Foundation

final class ScreenMonitor {
    static let shared = ScreenMonitor()

    private var panels: [CGDirectDisplayID: TaskbarPanel] = [:]
    private var observers: [NSObjectProtocol] = []
    private var globalMouse: Any?
    private var localMouse: Any?
    private var hideWork: [CGDirectDisplayID: DispatchWorkItem] = [:]

    func start() {
        stop()
        rebuild()
        let names: [Notification.Name] = [
            NSApplication.didChangeScreenParametersNotification,
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
            .omnibarSettingsDidChange,
            .omnibarSnapshotDidChange
        ]
        for name in names {
            let center: NotificationCenter = (name == NSWorkspace.didWakeNotification || name == NSWorkspace.screensDidWakeNotification)
                ? NSWorkspace.shared.notificationCenter
                : .default
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    if name == NSApplication.didChangeScreenParametersNotification
                        || name == NSWorkspace.didWakeNotification
                        || name == NSWorkspace.screensDidWakeNotification {
                        self?.rebuild(recreate: true)
                    } else {
                        self?.apply()
                    }
                }
            }
            observers.append(token)
        }
        updateMouseMonitors()
    }

    func stop() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
        removeMouseMonitors()
        panels.values.forEach { $0.close() }
        panels.removeAll()
    }

    func dismissThumbnails(except excludedDisplayID: CGDirectDisplayID? = nil, restoreFocus: Bool = false) {
        for (id, panel) in panels where id != excludedDisplayID {
            panel.dismissThumbnail(restoreFocus: restoreFocus)
        }
    }

    func panel(for displayID: CGDirectDisplayID) -> TaskbarPanel? {
        panels[displayID]
    }

    var isAnyStartMenuVisible: Bool {
        panels.values.contains(where: \.isStartMenuVisible)
    }

    /// Close every open Start Menu and return the keyboard to the app that was frontmost.
    func dismissStartMenus() {
        cancelScheduledHides()
        for panel in panels.values where panel.isStartMenuVisible {
            panel.dismissStartMenu(restoreFrontApp: true)
        }
        updateAutoHide(cursor: NSEvent.mouseLocation)
    }

    /// Open the Start Menu on the display under the pointer, or the next visible bar.
    func presentStartMenu() {
        guard !isAnyStartMenuVisible else { return }
        dismissThumbnails()
        cancelScheduledHides()
        guard let id = StartMenuShortcutTarget.presentationDisplayID(
            cursorDisplayID: cursorDisplayID(),
            visibleDisplayIDs: visibleTaskbarDisplayIDs(),
            preferredDisplayID: NSScreen.main?.displayID
        ) else { return }
        panels[id]?.presentStartMenu()
    }

    private func cursorDisplayID() -> CGDirectDisplayID? {
        let point = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(point) }?.displayID
    }

    private func visibleTaskbarDisplayIDs() -> [CGDirectDisplayID] {
        NSScreen.screens.compactMap { screen in
            let id = screen.displayID
            guard let panel = panels[id], !panel.isSuppressed else { return nil }
            return id
        }
    }

    /// True when a bar is shown on that display (not hidden by settings or a
    /// fullscreen Space). Auto-hidden bars still count; they own the edge.
    func showsTaskbar(on displayID: CGDirectDisplayID) -> Bool {
        guard let panel = panels[displayID] else { return false }
        return !panel.isSuppressed
    }

    func rebuild(recreate: Bool = false) {
        if recreate {
            panels.values.forEach { $0.close() }
            panels.removeAll()
        }
        let settings = SettingsStore.shared.settings
        let screens: [NSScreen]
        if settings.mainDisplayOnly {
            screens = [NSScreen.main ?? NSScreen.screens.first].compactMap { $0 }
        } else {
            screens = NSScreen.screens
        }
        let wanted = Set(screens.map(\.displayID))
        for id in panels.keys where !wanted.contains(id) {
            panels[id]?.close()
            panels.removeValue(forKey: id)
        }
        for screen in screens {
            if panels[screen.displayID] == nil {
                let panel = TaskbarPanel(screen: screen)
                panels[screen.displayID] = panel
            } else {
                panels[screen.displayID]?.updateScreen(screen)
            }
        }
        apply()
    }

    func apply() {
        let settings = SettingsStore.shared.settings
        let snapshot = WindowTracker.shared.snapshot
        for (id, panel) in panels {
            let hidden = settings.isDisplayHidden(id)
            let fullscreen = snapshot.isFullscreen(id)
            panel.applySnapshot(snapshot)
            panel.setSuppressed(hidden || fullscreen)
        }
        updateMouseMonitors()
        updateAutoHide(cursor: NSEvent.mouseLocation)
    }

    private func updateMouseMonitors() {
        if SettingsStore.shared.settings.autoHide {
            installMouseMonitors()
        } else {
            removeMouseMonitors()
        }
    }

    private func installMouseMonitors() {
        guard globalMouse == nil, localMouse == nil else { return }
        globalMouse = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            let point = NSEvent.mouseLocation
            Task { @MainActor in
                self?.updateAutoHide(cursor: point)
            }
        }
        localMouse = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            let point = NSEvent.mouseLocation
            Task { @MainActor in
                self?.updateAutoHide(cursor: point)
            }
            return event
        }
    }

    private func removeMouseMonitors() {
        if let globalMouse { NSEvent.removeMonitor(globalMouse) }
        if let localMouse { NSEvent.removeMonitor(localMouse) }
        globalMouse = nil
        localMouse = nil
        cancelScheduledHides()
    }

    private func cancelScheduledHides() {
        for work in hideWork.values {
            work.cancel()
        }
        hideWork.removeAll()
    }

    private func cancelScheduledHide(for id: CGDirectDisplayID) {
        hideWork[id]?.cancel()
        hideWork[id] = nil
    }

    private func scheduleHide(_ panel: TaskbarPanel, id: CGDirectDisplayID) {
        cancelScheduledHide(for: id)
        let work = DispatchWorkItem { [weak panel] in
            guard let panel, !panel.isStartMenuVisible else { return }
            panel.setAutoHidden(true)
        }
        hideWork[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func updateAutoHide(cursor: NSPoint) {
        let settings = SettingsStore.shared.settings
        guard settings.autoHide else {
            cancelScheduledHides()
            for panel in panels.values where !panel.isSuppressed {
                panel.setAutoHidden(false)
            }
            return
        }
        for (id, panel) in panels {
            if panel.isSuppressed {
                cancelScheduledHide(for: id)
                panel.setAutoHidden(true)
                continue
            }
            guard let screen = NSScreen.screens.first(where: { $0.displayID == id }) else { continue }
            let inPanel = panel.frame.insetBy(dx: 0, dy: -2).contains(cursor)
            let inRelated = panel.ownsCursor(cursor)
            let bar = ScreenGeometry.taskbarFrame(
                on: screen,
                height: CGFloat(settings.taskbarHeight)
            )
            let hot = CGRect(x: bar.minX, y: screen.frame.minY, width: bar.width, height: 3)
            let inHot = hot.contains(cursor)
            // An open menu keeps its bar on screen. Hiding would dismiss the menu.
            if inPanel || inRelated || inHot || panel.isStartMenuVisible {
                cancelScheduledHide(for: id)
                panel.setAutoHidden(false)
            } else {
                scheduleHide(panel, id: id)
            }
        }
    }
}
