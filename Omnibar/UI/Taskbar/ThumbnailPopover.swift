import AppKit
import Foundation

enum ThumbnailHoverFocus {
    /// Peek only windows already on screen. Minimized, hidden, and other-Space
    /// windows stay put until the card is clicked.
    static func shouldTemporarilyRaise(_ window: WindowInfo) -> Bool {
        window.isOnScreen && !window.isMinimized && !window.isHidden
    }
}

enum ThumbnailPaging {
    static let maxVisibleCards = 3

    static func visibleCount(windowCount: Int) -> Int {
        min(maxVisibleCards, windowCount)
    }

    static func initialOffset(activeIndex: Int, windowCount: Int) -> Int {
        let visible = visibleCount(windowCount: windowCount)
        let maxOffset = max(0, windowCount - visible)
        if activeIndex >= visible {
            return min(activeIndex - visible + 1, maxOffset)
        }
        return 0
    }

    static func page(offset: Int, delta: Int, windowCount: Int) -> Int {
        let visible = visibleCount(windowCount: windowCount)
        let maxOffset = max(0, windowCount - visible)
        return min(max(0, offset + delta), maxOffset)
    }
}

/// Tracks pointer position and expected frontmost application while a
/// `ThumbnailPopover` is visible so the preview does not stay stuck when the
/// pointer leaves (even if AppKit drops `mouseExited`) or focus moves elsewhere.
nonisolated struct ThumbnailDismissState: Sendable {
    enum Decision: Equatable, Sendable {
        case keepOpen
        case dismiss(restoreFocus: Bool)
    }

    private enum LastRegion: Sendable {
        case anchor
        case popover
    }

    static let leaveGraceDuration: TimeInterval = 0.2
    static let selfActivationWindow: TimeInterval = 0.75

    private(set) var popoverFrame: CGRect = .zero
    private(set) var anchorFrame: CGRect = .zero
    private(set) var expectedFrontPID: pid_t?
    private var lastRegion: LastRegion = .anchor
    private var leftAt: Date?
    private var recentSelfActivations: [(pid: pid_t, expiresAt: Date)] = []

    /// Vertical corridor connecting the taskbar tile to the popover above it.
    static func bridgeFrame(anchor: CGRect, popover: CGRect) -> CGRect {
        let minX = min(anchor.minX, popover.minX)
        let maxX = max(anchor.maxX, popover.maxX)
        let minY = min(anchor.maxY, popover.minY)
        let maxY = max(anchor.maxY, popover.minY)
        return CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }

    mutating func present(
        popoverFrame: CGRect,
        anchorFrame: CGRect,
        pointer: CGPoint,
        frontPID: pid_t?,
        now: Date = Date()
    ) {
        self.popoverFrame = popoverFrame
        self.anchorFrame = anchorFrame
        self.lastRegion = popoverFrame.contains(pointer) ? .popover : .anchor
        self.leftAt = nil
        pruneSelfActivations(now: now)
        self.expectedFrontPID = frontPID
    }

    mutating func updateAnchor(_ anchorFrame: CGRect) {
        self.anchorFrame = anchorFrame
    }

    mutating func reset() {
        popoverFrame = .zero
        anchorFrame = .zero
        expectedFrontPID = nil
        lastRegion = .anchor
        leftAt = nil
        recentSelfActivations.removeAll()
    }

    /// Call right before Omnibar activates an app for hover-peek or focus restore.
    mutating func noteSelfActivation(pid: pid_t, now: Date = Date()) {
        pruneSelfActivations(now: now)
        recentSelfActivations.removeAll { $0.pid == pid }
        recentSelfActivations.append((pid: pid, expiresAt: now.addingTimeInterval(Self.selfActivationWindow)))
    }

    /// Clicks inside the popover stay open; clicks outside dismiss without
    /// stealing focus back to the pre-hover window.
    static func handleMouseDown(insidePopover: Bool) -> Decision {
        insidePopover ? .keepOpen : .dismiss(restoreFocus: false)
    }

    /// Escape cancels the preview and restores any hover-peeked window; other
    /// keys indicate typing/shortcuts elsewhere and dismiss without stealing focus.
    static func handleKeyDown(keyCode: UInt16) -> Decision {
        keyCode == 53 ? .dismiss(restoreFocus: true) : .dismiss(restoreFocus: false)
    }

    /// Accept app activations initiated by hover-peek or hover-restore; any
    /// external activation dismisses without stealing focus back.
    mutating func handleActiveAppChanged(pid: pid_t, now: Date = Date()) -> Decision {
        pruneSelfActivations(now: now)
        if let index = recentSelfActivations.firstIndex(where: { $0.pid == pid }) {
            recentSelfActivations.remove(at: index)
            expectedFrontPID = pid
            return .keepOpen
        }
        if pid == expectedFrontPID {
            return .keepOpen
        }
        return .dismiss(restoreFocus: false)
    }

    mutating func handlePointer(_ pointer: CGPoint, now: Date = Date()) -> Decision {
        if popoverFrame.contains(pointer) {
            lastRegion = .popover
            leftAt = nil
            return .keepOpen
        }
        if anchorFrame.contains(pointer) {
            lastRegion = .anchor
            leftAt = nil
            return .keepOpen
        }
        let bridge = Self.bridgeFrame(anchor: anchorFrame, popover: popoverFrame)
        if lastRegion == .popover && !bridge.contains(pointer) {
            return .dismiss(restoreFocus: true)
        }
        if let leftAt {
            if now.timeIntervalSince(leftAt) >= Self.leaveGraceDuration {
                return .dismiss(restoreFocus: true)
            }
            return .keepOpen
        }
        leftAt = now
        return .keepOpen
    }

    mutating func poll(pointer: CGPoint, frontPID: pid_t?, now: Date = Date()) -> Decision {
        if let frontPID {
            let appDecision = handleActiveAppChanged(pid: frontPID, now: now)
            if case .dismiss = appDecision {
                return appDecision
            }
        }
        return handlePointer(pointer, now: now)
    }

    private mutating func pruneSelfActivations(now: Date) {
        recentSelfActivations.removeAll { $0.expiresAt < now }
    }
}

final class ThumbnailPopover: NSPanel {
    private static let maxVisibleCards = ThumbnailPaging.maxVisibleCards
    private static let cardGap: CGFloat = 8
    private static let verticalInset: CGFloat = 4
    private static let compactHorizontalInset: CGFloat = 4
    fileprivate static let pagingHorizontalInset: CGFloat = 44
    private static let hoverFocusDelay: TimeInterval = 0.12
    private static let watchdogInterval: TimeInterval = 0.2

    var onCancelPendingHover: (() -> Void)?

    private let effect = ThumbnailRootView()
    private let cards: [ThumbnailCardView] = (0..<maxVisibleCards).map { _ in ThumbnailCardView() }
    private let reel = ReelOverlayView()
    private var tracking: NSTrackingArea?
    private var flagsMonitor: Any?
    private var globalFlagsMonitor: Any?
    private var localEventMonitor: Any?
    private var globalEventMonitor: Any?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var watchdogTimer: Timer?
    private var leaveWork: DispatchWorkItem?
    private var dismissState = ThumbnailDismissState()
    private(set) var isHovered = false
    var presentedItemID: String? { item?.id }
    private var windows: [WindowInfo] = []
    private var item: TaskItem?
    private var currentSpace: UInt64?
    private var offset = 0
    private var thumbnailSize: CGFloat = 240
    private var refreshTask: Task<Void, Never>?
    private var hoverFocusWork: DispatchWorkItem?
    private var restoreWork: DispatchWorkItem?
    private var hoverFocusedWindowID: CGWindowID?
    private var restoreWindow: WindowInfo?
    private var restoreFrontPID: pid_t?
    private var restoreZOrder: [(id: CGWindowID, pid: pid_t)] = []
    private var didTemporarilyRaise = false
    private var hoverFocusCommitted = false

    private var visibleCount: Int { min(Self.maxVisibleCards, windows.count) }
    private var needsPaging: Bool { windows.count > Self.maxVisibleCards }
    private var horizontalInset: CGFloat {
        needsPaging ? Self.pagingHorizontalInset : Self.compactHorizontalInset
    }

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 160),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isFloatingPanel = true
        // Stay above the taskbar, but below NSMenu so the item context menu is not covered.
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)) - 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 10
        effect.layer?.masksToBounds = true
        contentView = effect
        for card in cards {
            effect.addSubview(card)
            card.onHover = { [weak self] window in
                self?.focusHoveredPreview(window)
            }
            card.onHoverEnd = { [weak self] in
                self?.unfocusHoveredPreview()
            }
            card.onRaise = { [weak self] window in
                self?.commitHoverFocus()
                self?.dismiss(restoreFocus: false, cancelPendingHover: true)
                WindowActions.raise(window)
            }
            card.onClose = { [weak self] window in
                self?.commitHoverFocus()
                self?.dismiss(restoreFocus: false, cancelPendingHover: true)
                WindowActions.close(window)
            }
            card.onMinimize = { [weak self] window in
                self?.commitHoverFocus()
                self?.dismiss(restoreFocus: false, cancelPendingHover: true)
                WindowActions.minimize(window)
            }
            card.onZoom = { [weak self] window in
                let fullscreen = NSEvent.modifierFlags.contains(.option) || window.isFullscreen
                self?.commitHoverFocus()
                self?.dismiss(restoreFocus: false, cancelPendingHover: true)
                if fullscreen {
                    WindowActions.fullscreen(window)
                } else {
                    WindowActions.zoom(window)
                }
            }
        }
        reel.onPage = { [weak self] delta in
            self?.page(by: delta)
        }
        effect.addSubview(reel)
    }

    override var canBecomeKey: Bool { false }

    func present(item: TaskItem, anchor: NSRect, currentSpace: UInt64? = nil) {
        guard !item.windows.isEmpty else { return }
        hoverFocusWork?.cancel()
        hoverFocusWork = nil
        restoreWork?.cancel()
        restoreWork = nil
        leaveWork?.cancel()
        leaveWork = nil
        if !didTemporarilyRaise {
            restoreWindow = WindowTracker.shared.snapshot.windows.first(where: \.isActive)
            restoreFrontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        }
        captureZOrderIfNeeded(for: item)
        hoverFocusCommitted = false
        hoverFocusedWindowID = item.windows.first(where: \.isActive)?.id
        self.item = item
        self.currentSpace = currentSpace
        windows = item.windows
        let visible = visibleCount
        let activeIndex = windows.firstIndex(where: \.isActive) ?? 0
        offset = ThumbnailPaging.initialOffset(activeIndex: activeIndex, windowCount: windows.count)

        let settings = SettingsStore.shared.settings
        thumbnailSize = CGFloat(settings.thumbnailSize)
        let cardSize = ThumbnailCardView.preferredSize(for: thumbnailSize)
        let width = horizontalInset + CGFloat(visible) * cardSize.width + CGFloat(max(0, visible - 1)) * Self.cardGap + horizontalInset
        let height = cardSize.height + Self.verticalInset * 2
        var frame = NSRect(
            x: anchor.midX - width / 2,
            y: anchor.maxY + 8,
            width: width,
            height: height
        )
        if let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchor) }) ?? NSScreen.main {
            if frame.maxX > screen.visibleFrame.maxX {
                frame.origin.x = screen.visibleFrame.maxX - width - 8
            }
            if frame.minX < screen.visibleFrame.minX {
                frame.origin.x = screen.visibleFrame.minX + 8
            }
        }
        setFrame(frame, display: true)
        layoutCards()
        let pointer = NSEvent.mouseLocation
        isHovered = frame.contains(pointer)
        reel.setVisible(isHovered && windows.count > 3)
        dismissState.present(
            popoverFrame: frame,
            anchorFrame: anchor,
            pointer: pointer,
            frontPID: NSWorkspace.shared.frontmostApplication?.processIdentifier
        )
        installTracking()
        installFlagsMonitor()
        installDismissMonitors()
        orderFrontRegardless()
        startRefresh()
    }

    func updateAnchor(_ anchor: NSRect) {
        guard isVisible else { return }
        dismissState.updateAnchor(anchor)
    }

    func dismiss(restoreFocus: Bool = true, cancelPendingHover: Bool = false) {
        hoverFocusWork?.cancel()
        hoverFocusWork = nil
        restoreWork?.cancel()
        restoreWork = nil
        leaveWork?.cancel()
        leaveWork = nil
        refreshTask?.cancel()
        refreshTask = nil
        removeFlagsMonitor()
        removeDismissMonitors()
        orderOut(nil)
        if restoreFocus {
            restorePreviousFocusIfNeeded()
        }
        hoverFocusedWindowID = nil
        restoreWindow = nil
        restoreFrontPID = nil
        restoreZOrder = []
        didTemporarilyRaise = false
        hoverFocusCommitted = false
        item = nil
        windows = []
        isHovered = false
        dismissState.reset()
        reel.setVisible(false)
        if cancelPendingHover {
            onCancelPendingHover?()
        }
    }

    override func close() {
        dismiss(restoreFocus: false)
        super.close()
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        reel.setVisible(windows.count > 3)
        NSCursor.arrow.set()
        evaluatePointer(NSEvent.mouseLocation)
    }

    override func mouseMoved(with event: NSEvent) {
        NSCursor.arrow.set()
        _ = event
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.arrow.set()
        _ = event
    }

    override func mouseExited(with event: NSEvent) {
        let pointer = NSEvent.mouseLocation
        // Nested tracking areas on the traffic lights can send a false exit.
        guard !frame.contains(pointer) else { return }
        evaluatePointer(pointer)
    }

    private func focusHoveredPreview(_ window: WindowInfo) {
        guard ThumbnailHoverFocus.shouldTemporarilyRaise(window) else {
            hoverFocusWork?.cancel()
            hoverFocusWork = nil
            return
        }
        restoreWork?.cancel()
        restoreWork = nil
        guard window.id != hoverFocusedWindowID else { return }
        hoverFocusWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isVisible, !self.hoverFocusCommitted else { return }
            guard self.frame.contains(NSEvent.mouseLocation) else { return }
            self.dismissState.noteSelfActivation(pid: window.pid)
            WindowActions.raise(window)
            self.didTemporarilyRaise = true
            self.hoverFocusedWindowID = window.id
            self.orderFrontRegardless()
        }
        hoverFocusWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverFocusDelay, execute: work)
    }

    private func unfocusHoveredPreview() {
        hoverFocusWork?.cancel()
        hoverFocusWork = nil
        restoreWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.restorePreviousFocusIfNeeded()
        }
        restoreWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverFocusDelay, execute: work)
    }

    private func commitHoverFocus() {
        hoverFocusCommitted = true
        hoverFocusWork?.cancel()
        hoverFocusWork = nil
        restoreWork?.cancel()
        restoreWork = nil
    }

    private func restorePreviousFocusIfNeeded() {
        guard didTemporarilyRaise, !hoverFocusCommitted else { return }
        didTemporarilyRaise = false
        hoverFocusedWindowID = restoreWindow?.id
        restorePeekedStacking()
        if let window = restoreWindow {
            dismissState.noteSelfActivation(pid: window.pid)
            WindowActions.raise(window)
        } else if let pid = restoreFrontPID {
            dismissState.noteSelfActivation(pid: pid)
            NSRunningApplication(processIdentifier: pid)?.unhide()
            NSRunningApplication(processIdentifier: pid)?.activate(options: [.activateIgnoringOtherApps])
        }
        if isVisible {
            orderFrontRegardless()
        }
    }

    private func captureZOrderIfNeeded(for item: TaskItem) {
        let pids = Set(item.windows.map(\.pid))
        let captured = Set(restoreZOrder.map(\.pid))
        let newPIDs = pids.subtracting(captured)
        guard !newPIDs.isEmpty else { return }
        restoreZOrder.append(contentsOf: CGSBridge.shared.onScreenFrontToBackIDs(ownerPIDs: newPIDs))
    }

    private func restorePeekedStacking() {
        guard restoreZOrder.count >= 2 else { return }
        let pids = Set(restoreZOrder.map(\.pid))
        let current = CGSBridge.shared.onScreenFrontToBackIDs(ownerPIDs: pids)
        if current.map(\.id) == restoreZOrder.map(\.id) { return }
        WindowActions.restack(frontToBack: restoreZOrder)
    }

    private func page(by delta: Int) {
        let next = ThumbnailPaging.page(offset: offset, delta: delta, windowCount: windows.count)
        guard next != offset else { return }
        hoverFocusWork?.cancel()
        hoverFocusWork = nil
        offset = next
        layoutCards()
        startRefresh()
    }

    private func layoutCards() {
        guard let item else { return }
        let settings = SettingsStore.shared.settings
        let cardSize = ThumbnailCardView.preferredSize(for: thumbnailSize)
        let visible = visibleCount
        let showTitle = settings.showTitleInThumbnail
        let option = NSEvent.modifierFlags.contains(.option)
        for index in 0..<cards.count {
            let card = cards[index]
            if index < visible {
                let window = windows[offset + index]
                card.isHidden = false
                card.optionHeld = option
                card.frame = NSRect(
                    x: horizontalInset + CGFloat(index) * (cardSize.width + Self.cardGap),
                    y: Self.verticalInset,
                    width: cardSize.width,
                    height: cardSize.height
                )
                card.configure(
                    window: window,
                    item: item,
                    size: thumbnailSize,
                    showTitle: showTitle,
                    currentSpace: currentSpace
                )
            } else {
                card.isHidden = true
            }
        }
        reel.frame = effect.bounds
        reel.update(windowCount: windows.count, offset: offset, visibleCount: visible)
    }

    private func startRefresh() {
        refreshTask?.cancel()
        let size = thumbnailSize
        let windowIDs = Array(windows[offset..<(offset + visibleCount)].map(\.id))
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                for (index, windowID) in windowIDs.enumerated() {
                    let image = await ThumbnailService.shared.capture(windowID: windowID, maxSize: size)
                    await MainActor.run {
                        guard let self, index < self.cards.count, self.cards[index].windowID == windowID else { return }
                        if let image {
                            self.cards[index].update(image: image)
                        }
                    }
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    private func installTracking() {
        if let tracking { contentView?.removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: contentView?.bounds ?? .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        contentView?.addTrackingArea(area)
        tracking = area
    }

    private func installFlagsMonitor() {
        removeFlagsMonitor()
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.applyOptionHeld(event.modifierFlags.contains(.option))
            return event
        }
        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let option = event.modifierFlags.contains(.option)
            Task { @MainActor in
                self?.applyOptionHeld(option)
            }
        }
    }

    private func applyOptionHeld(_ option: Bool) {
        for card in cards {
            card.optionHeld = option
        }
    }

    private func removeFlagsMonitor() {
        if let flagsMonitor {
            NSEvent.removeMonitor(flagsMonitor)
            self.flagsMonitor = nil
        }
        if let globalFlagsMonitor {
            NSEvent.removeMonitor(globalFlagsMonitor)
            self.globalFlagsMonitor = nil
        }
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        let mask: NSEvent.EventTypeMask = [
            .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .mouseMoved, .leftMouseDragged
        ]
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self, self.isVisible else { return event }
            return self.handleLocalEvent(event)
        }
        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            let type = event.type
            let keyCode: UInt16? = (type == .keyDown) ? event.keyCode : nil
            let pointer = NSEvent.mouseLocation
            Task { @MainActor in
                guard let self, self.isVisible else { return }
                self.handleGlobalEvent(type: type, keyCode: keyCode, pointer: pointer)
            }
        }
        let ws = NSWorkspace.shared.notificationCenter
        let activateToken = ws.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            Task { @MainActor in
                guard let self, self.isVisible, let pid else { return }
                if case .dismiss(let restoreFocus) = self.dismissState.handleActiveAppChanged(pid: pid) {
                    self.dismiss(restoreFocus: restoreFocus, cancelPendingHover: true)
                }
            }
        }
        workspaceObservers.append(activateToken)
        let dismissNames: [NSNotification.Name] = [
            NSWorkspace.activeSpaceDidChangeNotification,
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification
        ]
        for name in dismissNames {
            let token = ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.isVisible else { return }
                    self.dismiss(restoreFocus: false, cancelPendingHover: true)
                }
            }
            workspaceObservers.append(token)
        }
        watchdogTimer = Timer.scheduledTimer(withTimeInterval: Self.watchdogInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollDismissState()
            }
        }
    }

    private func removeDismissMonitors() {
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
        if let globalEventMonitor {
            NSEvent.removeMonitor(globalEventMonitor)
            self.globalEventMonitor = nil
        }
        let ws = NSWorkspace.shared.notificationCenter
        for token in workspaceObservers {
            ws.removeObserver(token)
        }
        workspaceObservers.removeAll()
        watchdogTimer?.invalidate()
        watchdogTimer = nil
    }

    private func handleLocalEvent(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .otherMouseDown:
            let inside = isInsidePopover(event)
            if inside, event.buttonNumber == 2, let card = card(at: event) {
                card.handleMiddleClick()
                return nil
            }
            if case .dismiss(let restoreFocus) = ThumbnailDismissState.handleMouseDown(insidePopover: inside) {
                dismiss(restoreFocus: restoreFocus, cancelPendingHover: true)
            }
            return event
        case .leftMouseDown, .rightMouseDown:
            if case .dismiss(let restoreFocus) = ThumbnailDismissState.handleMouseDown(
                insidePopover: isInsidePopover(event)
            ) {
                dismiss(restoreFocus: restoreFocus, cancelPendingHover: true)
            }
            return event
        case .keyDown:
            if case .dismiss(let restoreFocus) = ThumbnailDismissState.handleKeyDown(keyCode: event.keyCode) {
                dismiss(restoreFocus: restoreFocus, cancelPendingHover: true)
            }
            return event
        case .mouseMoved, .leftMouseDragged:
            evaluatePointer(NSEvent.mouseLocation)
            return event
        default:
            return event
        }
    }

    private func handleGlobalEvent(type: NSEvent.EventType, keyCode: UInt16?, pointer: NSPoint) {
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            dismiss(restoreFocus: false, cancelPendingHover: true)
        case .keyDown:
            guard let keyCode else { return }
            if case .dismiss(let restoreFocus) = ThumbnailDismissState.handleKeyDown(keyCode: keyCode) {
                dismiss(restoreFocus: restoreFocus, cancelPendingHover: true)
            }
        case .mouseMoved, .leftMouseDragged:
            evaluatePointer(pointer)
        default:
            break
        }
    }

    private func pollDismissState() {
        guard isVisible else { return }
        let pointer = NSEvent.mouseLocation
        syncHoverState(for: pointer)
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        switch dismissState.poll(pointer: pointer, frontPID: frontPID) {
        case .keepOpen:
            scheduleLeaveCheckIfNeeded(for: pointer)
        case .dismiss(let restoreFocus):
            dismiss(restoreFocus: restoreFocus, cancelPendingHover: !restoreFocus)
        }
    }

    private func evaluatePointer(_ pointer: NSPoint) {
        guard isVisible else { return }
        syncHoverState(for: pointer)
        switch dismissState.handlePointer(pointer) {
        case .keepOpen:
            scheduleLeaveCheckIfNeeded(for: pointer)
        case .dismiss(let restoreFocus):
            dismiss(restoreFocus: restoreFocus)
        }
    }

    private func syncHoverState(for pointer: NSPoint) {
        let inside = frame.contains(pointer)
        if inside != isHovered {
            isHovered = inside
            reel.setVisible(inside && windows.count > 3)
            if !inside {
                unfocusHoveredPreview()
            }
        }
    }

    private func scheduleLeaveCheckIfNeeded(for pointer: NSPoint) {
        if frame.contains(pointer) || dismissState.anchorFrame.contains(pointer) {
            leaveWork?.cancel()
            leaveWork = nil
            return
        }
        guard leaveWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.leaveWork = nil
            self.evaluatePointer(NSEvent.mouseLocation)
        }
        leaveWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + ThumbnailDismissState.leaveGraceDuration + 0.01,
            execute: work
        )
    }

    private func isInsidePopover(_ event: NSEvent) -> Bool {
        if event.window === self { return true }
        if let window = event.window {
            let screen = window.convertToScreen(NSRect(origin: event.locationInWindow, size: .zero)).origin
            return frame.contains(screen)
        }
        return frame.contains(NSEvent.mouseLocation)
    }

    private func card(at event: NSEvent) -> ThumbnailCardView? {
        let locationInPopover: NSPoint
        if event.window == self {
            locationInPopover = event.locationInWindow
        } else if let window = event.window {
            let screen = window.convertToScreen(NSRect(origin: event.locationInWindow, size: .zero)).origin
            guard frame.contains(screen) else { return nil }
            locationInPopover = convertFromScreen(NSRect(origin: screen, size: .zero)).origin
        } else {
            guard frame.contains(NSEvent.mouseLocation) else { return nil }
            locationInPopover = convertFromScreen(NSRect(origin: NSEvent.mouseLocation, size: .zero)).origin
        }
        return cards.first { card in
            !card.isHidden && card.bounds.contains(card.convert(locationInPopover, from: nil))
        }
    }
}

private final class ThumbnailRootView: NSVisualEffectView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }
}

private final class ReelOverlayView: NSView {
    var onPage: ((Int) -> Void)?

    private let leftButton = ReelArrowButton(symbolName: "arrowtriangle.left.fill")
    private let rightButton = ReelArrowButton(symbolName: "arrowtriangle.right.fill")
    private var windowCount = 0
    private var offset = 0
    private var visibleCount = 0
    private var pagingEnabled = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        alphaValue = 0
        leftButton.onClick = { [weak self] in self?.onPage?(-1) }
        rightButton.onClick = { [weak self] in self?.onPage?(1) }
        addSubview(leftButton)
        addSubview(rightButton)
    }

    required init?(coder: NSCoder) { nil }

    func update(windowCount: Int, offset: Int, visibleCount: Int) {
        self.windowCount = windowCount
        self.offset = offset
        self.visibleCount = visibleCount
        let canPage = windowCount > 3
        leftButton.isEnabled = canPage && offset > 0
        rightButton.isEnabled = canPage && offset < max(0, windowCount - visibleCount)
        if !canPage {
            setVisible(false)
        }
        needsLayout = true
    }

    func setVisible(_ visible: Bool) {
        let show = visible && windowCount > 3
        pagingEnabled = show
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            animator().alphaValue = show ? 1 : 0
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard pagingEnabled, windowCount > 3 else { return nil }
        if leftButton.frame.contains(point) { return leftButton }
        if rightButton.frame.contains(point) { return rightButton }
        return nil
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    override func layout() {
        super.layout()
        let size = ReelArrowButton.diameter
        let gutter = ThumbnailPopover.pagingHorizontalInset
        let y = (bounds.height - size) / 2
        let x = (gutter - size) / 2
        leftButton.frame = NSRect(x: x, y: y, width: size, height: size)
        rightButton.frame = NSRect(x: bounds.width - gutter + x, y: y, width: size, height: size)
    }
}

private final class ReelArrowButton: NSView {
    static let diameter: CGFloat = 28

    var onClick: (() -> Void)?
    var isEnabled = true {
        didSet {
            if isEnabled != oldValue {
                alphaValue = isEnabled ? 1 : 0.35
                needsDisplay = true
            }
        }
    }

    private let iconView = NSImageView()
    private var hovered = false
    private var pressed = false

    init(symbolName: String) {
        super.init(frame: .zero)
        wantsLayer = true
        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .bold)
        iconView.contentTintColor = .white
        iconView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(iconView)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(symbolName.contains("left") ? "Previous windows" : "Next windows")
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func layout() {
        super.layout()
        iconView.frame = bounds.insetBy(dx: 6, dy: 6)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.arrow.set()
        _ = event
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
        NSCursor.arrow.set()
        _ = event
    }

    override func mouseMoved(with event: NSEvent) {
        NSCursor.arrow.set()
        _ = event
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        pressed = false
        needsDisplay = true
        _ = event
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pressed = true
        needsDisplay = true
        _ = event
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        if isEnabled, pressed, inside {
            onClick?()
        }
        pressed = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let fill = NSColor.black.withAlphaComponent(pressed ? 0.62 : (hovered ? 0.52 : 0.42))
        fill.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}
