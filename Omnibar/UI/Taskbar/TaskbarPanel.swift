import AppKit
import Foundation

final class TaskbarPanel: NSPanel {
    private(set) var screenID: CGDirectDisplayID
    private var currentScreen: NSScreen
    private let effectView = NSVisualEffectView()
    private let overlay = NSView()
    private let taskbarView = TaskbarView()
    private let startMenu = StartMenuPanel()
    private let thumbnail = ThumbnailPopover()
    private var hoverWork: DispatchWorkItem?
    private var dismissWork: DispatchWorkItem?
    private(set) var isAutoHidden = false
    private(set) var isSuppressed = false
    private let managesPresentation: Bool
    private var hoverItem: TaskItem?
    nonisolated(unsafe) private var otherMouseMonitor: Any?

    init(screen: NSScreen, present: Bool = true) {
        currentScreen = screen
        screenID = screen.displayID
        managesPresentation = present
        let height = CGFloat(SettingsStore.shared.settings.taskbarHeight)
        let frame = ScreenGeometry.taskbarFrame(on: screen, height: height)
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        configureWindow()
        configureContent()
        taskbarView.onStartLeftClick = { [weak self] in self?.handleStartLeftClick() }
        taskbarView.onStartRightClick = { [weak self] event in self?.showStartActionMenu(event) }
        taskbarView.onShowDesktopClick = { [weak self] in self?.handleShowDesktopClick() }
        startMenu.onPresented = { [weak self] in self?.taskbarView.spinStartButton(opening: true) }
        startMenu.onDismissed = { [weak self] in self?.taskbarView.spinStartButton(opening: false) }
        thumbnail.onCancelPendingHover = { [weak self] in
            self?.clearPendingHover()
        }
        taskbarView.onItemClick = { [weak self] item in
            self?.cancelThumbnail(immediately: true, restoreFocus: false)
            WindowActions.handlePrimaryClick(item)
        }
        taskbarView.onItemMiddleClick = { [weak self] item in
            self?.openNewWindow(for: item)
        }
        taskbarView.onItemRightClick = { [weak self] item, event in
            self?.showContextMenu(for: item, event: event)
        }
        taskbarView.onItemHover = { [weak self] item in
            self?.scheduleThumbnail(for: item)
        }
        taskbarView.onItemHoverEnd = { [weak self] in
            self?.cancelThumbnail(immediately: false)
        }
        taskbarView.onDragBegan = { [weak self] in
            self?.cancelThumbnail(immediately: true, restoreFocus: false)
        }
        taskbarView.onReorder = { [weak self] items in
            self?.commitReorder(items)
        }
        if present {
            orderFrontRegardless()
        }
        applyAppearance()
        applySnapshot(WindowTracker.shared.snapshot)
        if present {
            installOtherMouseMonitor()
        }
    }

    deinit {
        if let otherMouseMonitor {
            NSEvent.removeMonitor(otherMouseMonitor)
        }
    }

    override func close() {
        removeOtherMouseMonitor()
        cancelThumbnail(immediately: true, restoreFocus: false)
        startMenu.close()
        super.close()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Prevent AppKit from clamping the borderless taskbar panel to `visibleFrame`
    /// horizontally or keeping it above the bottom edge when auto-hidden.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    private var activeScreen: NSScreen {
        NSScreen.screens.first { $0.displayID == screenID } ?? currentScreen
    }

    func updateScreen(_ screen: NSScreen) {
        currentScreen = screen
        screenID = screen.displayID
        layoutBar()
    }

    func applySnapshot(_ snapshot: TaskbarSnapshot) {
        let items = snapshot.items(for: screenID)
        taskbarView.update(
            items: items,
            settings: SettingsStore.shared.settings,
            currentSpace: snapshot.currentSpaces[screenID]
        )
        applyAppearance()
        if !taskbarView.isDragging {
            layoutBar()
        }
        reconcileThumbnail(with: items)
    }

    func setSuppressed(_ suppressed: Bool) {
        isSuppressed = suppressed
        if suppressed {
            orderOut(nil)
            startMenu.dismiss()
            cancelThumbnail(immediately: true, restoreFocus: false)
        } else if managesPresentation, !isAutoHidden {
            orderFrontRegardless()
        }
    }

    func setAutoHidden(_ hidden: Bool) {
        guard isAutoHidden != hidden else { return }
        isAutoHidden = hidden
        layoutBar()
        if hidden {
            startMenu.dismiss()
            cancelThumbnail(immediately: true, restoreFocus: true)
        }
    }

    func dismissThumbnail(restoreFocus: Bool = false) {
        cancelThumbnail(immediately: true, restoreFocus: restoreFocus)
    }

    func ownsCursor(_ point: NSPoint) -> Bool {
        frame.contains(point) || startMenu.isVisible && startMenu.frame.contains(point)
            || thumbnail.isVisible && thumbnail.frame.contains(point)
    }

    private func configureWindow() {
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)) - 1)
        sharingType = .readOnly
        animationBehavior = .utilityWindow
        ignoresMouseEvents = false
    }

    private func configureContent() {
        let host = NSView(frame: .zero)
        host.wantsLayer = true
        contentView = host

        effectView.material = .menu
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.autoresizingMask = [.width, .height]
        host.addSubview(effectView)

        overlay.wantsLayer = true
        overlay.autoresizingMask = [.width, .height]
        host.addSubview(overlay)

        taskbarView.autoresizingMask = [.width, .height]
        host.addSubview(taskbarView)
    }

    private func layoutBar() {
        let screen = activeScreen
        currentScreen = screen
        let settings = SettingsStore.shared.settings
        let height = CGFloat(settings.taskbarHeight)
        let frame = ScreenGeometry.taskbarPanelFrame(
            screenFrame: screen.frame,
            height: height,
            autoHidden: isAutoHidden && settings.autoHide && !isSuppressed
        )
        if self.frame != frame {
            setFrame(frame, display: true)
        }
        if managesPresentation, !isSuppressed, !isVisible {
            orderFrontRegardless()
        }
        let bounds = contentView?.bounds ?? .zero
        effectView.frame = bounds
        overlay.frame = bounds
        taskbarView.frame = bounds
        let alpha = max(0, min(1, 1 - settings.transparency))
        overlay.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(alpha * 0.92).cgColor
        if let contentView {
            contentView.wantsLayer = true
            contentView.layer?.cornerRadius = 0
        }
    }

    private func applyAppearance() {
        let settings = SettingsStore.shared.settings
        if settings.followSystemAppearance {
            appearance = nil
        } else if settings.forceDarkMode {
            appearance = NSAppearance(named: .darkAqua)
        } else {
            appearance = NSAppearance(named: .aqua)
        }
        startMenu.appearance = appearance
        thumbnail.appearance = appearance
    }

    private func handleShowDesktopClick() {
        startMenu.dismiss()
        cancelThumbnail(immediately: true, restoreFocus: false)
        ShowDesktopController.shared.toggle()
    }

    var isStartMenuVisible: Bool { startMenu.isVisible }

    func presentStartMenu() {
        guard !isSuppressed else { return }
        cancelThumbnail(immediately: true, restoreFocus: false)
        setAutoHidden(false)
        guard !startMenu.isVisible else { return }
        let button = taskbarView.convert(taskbarView.startButtonFrame(), to: nil)
        let rect = convertToScreen(button)
        startMenu.present(from: rect, screen: activeScreen)
    }

    func dismissStartMenu(restoreFrontApp: Bool = false) {
        startMenu.dismiss(restoreFrontApp: restoreFrontApp)
    }

    private func handleStartLeftClick() {
        cancelThumbnail(immediately: true, restoreFocus: false)
        switch SettingsStore.shared.settings.startButtonAction {
        case .startMenu:
            if startMenu.isVisible {
                dismissStartMenu()
            } else {
                presentStartMenu()
            }
        case .launchpad:
            taskbarView.spinStartButton(opening: true)
            StartMenuPanel.openLaunchpad()
        case .spotlight:
            taskbarView.spinStartButton(opening: true)
            StartMenuPanel.openSpotlight()
        }
    }

    private func showStartActionMenu(_ event: NSEvent) {
        cancelThumbnail(immediately: true, restoreFocus: false)
        let menu = NSMenu()
        for action in StartButtonAction.allCases {
            let item = NSMenuItem(
                title: action.title,
                action: #selector(selectStartAction(_:)),
                keyEquivalent: ""
            )
            item.representedObject = action.rawValue
            item.state = SettingsStore.shared.settings.startButtonAction == action ? .on : .off
            item.target = self
            menu.addItem(item)
        }
        NSMenu.popUpContextMenu(menu, with: event, for: taskbarView)
    }

    @objc private func selectStartAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let action = StartButtonAction(rawValue: raw) else { return }
        SettingsStore.shared.update { $0.startButtonAction = action }
    }

    private func showContextMenu(for item: TaskItem, event: NSEvent) {
        cancelThumbnail(immediately: true, restoreFocus: false)
        let menu = TaskContextMenu.build(
            item: item,
            displayID: screenID,
            currentSpace: taskbarView.currentSpace
        )
        NSMenu.popUpContextMenu(menu, with: event, for: taskbarView)
    }

    private func openNewWindow(for item: TaskItem) {
        cancelThumbnail(immediately: true, restoreFocus: false)
        WindowActions.handleMiddleClick(item)
    }

    private func installOtherMouseMonitor() {
        removeOtherMouseMonitor()
        otherMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown) { [weak self] event in
            guard let self, event.buttonNumber == 2 else { return event }
            guard self.isVisible, !self.isSuppressed else { return event }
            guard let item = self.taskbarView.item(at: event) else { return event }
            self.openNewWindow(for: item)
            return nil
        }
    }

    private func removeOtherMouseMonitor() {
        if let otherMouseMonitor {
            NSEvent.removeMonitor(otherMouseMonitor)
            self.otherMouseMonitor = nil
        }
    }

    private func clearPendingHover() {
        hoverWork?.cancel()
        hoverWork = nil
        dismissWork?.cancel()
        dismissWork = nil
        hoverItem = nil
    }

    private func scheduleThumbnail(for item: TaskItem) {
        guard !item.windows.isEmpty else {
            cancelThumbnail(immediately: false)
            return
        }
        guard isVisible, !isSuppressed, !isAutoHidden, !startMenu.isVisible, !taskbarView.isDragging else {
            cancelThumbnail(immediately: true, restoreFocus: false)
            return
        }
        dismissWork?.cancel()
        dismissWork = nil
        hoverItem = item
        hoverWork?.cancel()
        let itemID = item.id
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let space = taskbarView.currentSpace
        let delay = SettingsStore.shared.settings.thumbnailDelay
        let work = DispatchWorkItem { [weak self] in
            self?.showThumbnail(forItemID: itemID, expectedFrontPID: frontPID, expectedSpace: space)
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelThumbnail(immediately: Bool, restoreFocus: Bool = true) {
        hoverWork?.cancel()
        hoverWork = nil
        dismissWork?.cancel()
        dismissWork = nil
        hoverItem = nil
        if immediately {
            thumbnail.dismiss(restoreFocus: restoreFocus)
        } else {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.dismissWork = nil
                guard self.hoverItem == nil else { return }
                guard !self.thumbnail.frame.contains(NSEvent.mouseLocation) else { return }
                self.thumbnail.dismiss(restoreFocus: restoreFocus)
            }
            dismissWork = work
            DispatchQueue.main.asyncAfter(
                deadline: .now() + ThumbnailDismissState.leaveGraceDuration,
                execute: work
            )
        }
    }

    private func showThumbnail(forItemID itemID: String, expectedFrontPID: pid_t?, expectedSpace: UInt64?) {
        hoverWork = nil
        guard isVisible, !isSuppressed, !isAutoHidden, !startMenu.isVisible, !taskbarView.isDragging else {
            hoverItem = nil
            return
        }
        guard hoverItem?.id == itemID else { return }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == expectedFrontPID,
              taskbarView.currentSpace == expectedSpace else {
            hoverItem = nil
            return
        }
        guard let item = taskbarView.item(forID: itemID), !item.windows.isEmpty else {
            hoverItem = nil
            return
        }
        guard let view = taskbarView.view(forItemID: itemID) else {
            hoverItem = nil
            return
        }
        let rect = convertToScreen(view.frame)
        guard rect.contains(NSEvent.mouseLocation) else {
            hoverItem = nil
            return
        }
        ScreenMonitor.shared.dismissThumbnails(except: screenID)
        thumbnail.present(item: item, anchor: rect, currentSpace: taskbarView.currentSpace)
    }

    private func reconcileThumbnail(with items: [TaskItem]) {
        if let hoverID = hoverItem?.id,
           !items.contains(where: { $0.id == hoverID && !$0.windows.isEmpty }) {
            hoverWork?.cancel()
            hoverWork = nil
            hoverItem = nil
        }
        guard thumbnail.isVisible, let shownID = thumbnail.presentedItemID else { return }
        guard items.contains(where: { $0.id == shownID && !$0.windows.isEmpty }),
              let view = taskbarView.view(forItemID: shownID) else {
            cancelThumbnail(immediately: true, restoreFocus: false)
            return
        }
        taskbarView.layoutSubtreeIfNeeded()
        thumbnail.updateAnchor(convertToScreen(view.frame))
    }

    private func commitReorder(_ items: [TaskItem]) {
        var pinIDs: [String] = []
        var windowKeys: [String] = []
        for item in items {
            switch item.kind {
            case .pinned(let id, _, _, _):
                pinIDs.append(id)
            case .window(let window):
                if let bundle = window.bundleID, PinStore.shared.isPinned(bundle) {
                    if !pinIDs.contains(bundle) { pinIDs.append(bundle) }
                }
                windowKeys.append(window.orderKey)
            case .grouped(let bundleID, _, let windows, _):
                if let bundleID, PinStore.shared.isPinned(bundleID), !pinIDs.contains(bundleID) {
                    pinIDs.append(bundleID)
                }
                windowKeys.append(contentsOf: windows.map(\.orderKey))
            }
        }
        if !pinIDs.isEmpty {
            let existing = PinStore.shared.pinnedBundleIDs
            let remaining = existing.filter { !pinIDs.contains($0) }
            PinStore.shared.replace(pinIDs + remaining)
        }
        OrderStore.shared.replace(windowKeys)
        WindowTracker.shared.rebuildFromLastScan()
    }
}
