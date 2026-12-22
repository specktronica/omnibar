import AppKit
import SwiftUI

enum OnboardingWindow {
    static var isShowing = false

    private static let pollOwner = "onboarding"
    private static var controller: NSWindowController?
    private static let windowDelegate = OnboardingWindowDelegate()
    private static var grantObserver: NSObjectProtocol?
    private static var suppressReopen = false
    private static var reopenSuppressWork: DispatchWorkItem?

    static var shouldIgnoreReopen: Bool { suppressReopen }

    static func show() {
        isShowing = true
        PermissionsManager.shared.startPolling(owner: pollOwner)
        PermissionsManager.shared.refreshConflictingCopy()
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        windowDelegate.startObservingSystemSettings()
        startObservingPermissionGrants()
        if controller == nil {
            let window = makeWindow()
            window.delegate = windowDelegate
            controller = NSWindowController(window: window)
        } else {
            controller?.window?.canHide = false
        }
        reveal()
    }

    static func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: PermissionsView())
        hosting.sizingOptions = [.preferredContentSize]
        let fitting = hosting.sizeThatFits(
            in: NSSize(width: OnboardingLogic.windowWidth, height: CGFloat.greatestFiniteMagnitude)
        )
        let window = NSWindow(contentViewController: hosting)
        window.title = "Omnibar Setup"
        window.styleMask = [.titled, .closable]
        window.setContentSize(NSSize(
            width: max(OnboardingLogic.windowWidth, ceil(fitting.width)),
            height: max(1, ceil(fitting.height))
        ))
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.canHide = false
        window.center()
        return window
    }

    static func reveal() {
        guard isShowing, let window = controller?.window else { return }
        if NSApp.isHidden {
            NSApp.unhide(nil)
        }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        controller?.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        if !NSApp.isActive {
            NSApp.activate()
        }
        // LSUIElement apps are not activated at launch, and cooperative
        // activation on macOS 14+ can be refused while another app is active.
        // makeKeyAndOrderFront keeps an inactive app's window behind the active
        // app, so force it above other apps' windows as the last step.
        window.orderFrontRegardless()
    }

    static func dismiss() {
        guard isShowing else { return }
        controller?.window?.canHide = true
        controller?.close()
    }

    static func finish() {
        guard isShowing else { return }
        isShowing = false
        windowDelegate.stopObservingSystemSettings()
        stopObservingPermissionGrants()
        PermissionsManager.shared.stopPolling(owner: pollOwner)
        beginReopenSuppression()
        if !AppRelaunch.isInProgress && NSApp.activationPolicy() != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
        if OnboardingLogic.shouldPostPermissionsDidChange(
            relaunchInProgress: AppRelaunch.isInProgress,
            accessibilityTrusted: PermissionsManager.shared.accessibilityTrusted
        ) {
            NotificationCenter.default.post(name: .omnibarPermissionsDidChange, object: nil)
        }
    }

    private static func startObservingPermissionGrants() {
        guard grantObserver == nil else { return }
        grantObserver = NotificationCenter.default.addObserver(
            forName: .omnibarPermissionsDidGrant,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                guard isShowing else { return }
                reveal()
            }
        }
    }

    private static func stopObservingPermissionGrants() {
        if let grantObserver {
            NotificationCenter.default.removeObserver(grantObserver)
            self.grantObserver = nil
        }
    }

    private static func beginReopenSuppression() {
        suppressReopen = true
        reopenSuppressWork?.cancel()
        let work = DispatchWorkItem { suppressReopen = false }
        reopenSuppressWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    static func handleSystemSettingsDidQuit() {
        guard isShowing else { return }
        PermissionsManager.shared.refresh()
        reveal()
    }
}

private final class OnboardingWindowDelegate: NSObject, NSWindowDelegate {
    private var workspaceTokens: [NSObjectProtocol] = []
    private static let systemSettingsBundleIDs: Set<String> = [
        "com.apple.systempreferences",
        "com.apple.Preferences"
    ]

    func startObservingSystemSettings() {
        guard workspaceTokens.isEmpty else { return }
        let nc = NSWorkspace.shared.notificationCenter
        // Losing focus triggers a permission re-check (and auto-reveals if a
        // grant was captured). Quitting System Settings brings the window back.
        let handlers: [(Notification.Name, @MainActor () -> Void)] = [
            (NSWorkspace.didDeactivateApplicationNotification, { PermissionsManager.shared.refresh() }),
            (NSWorkspace.didTerminateApplicationNotification, { OnboardingWindow.handleSystemSettingsDidQuit() })
        ]
        for (name, handler) in handlers {
            let token = nc.addObserver(forName: name, object: nil, queue: .main) { notification in
                let bundleID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                    .bundleIdentifier
                Task { @MainActor in
                    guard let bundleID, Self.systemSettingsBundleIDs.contains(bundleID) else { return }
                    handler()
                }
            }
            workspaceTokens.append(token)
        }
    }

    func stopObservingSystemSettings() {
        let nc = NSWorkspace.shared.notificationCenter
        for token in workspaceTokens {
            nc.removeObserver(token)
        }
        workspaceTokens.removeAll()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.canHide = true
        return true
    }

    func windowWillClose(_ notification: Notification) {
        OnboardingWindow.finish()
    }
}

struct PermissionsView: View {
    private let permissions = PermissionsManager.shared
    @Bindable private var store = SettingsStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            if let conflict = permissions.conflictingCopyURL {
                conflictBanner(conflict)
            }

            VStack(spacing: 10) {
                accessibilityCard
                screenRecordingCard
                dockPreferenceCard
            }

            Divider()

            footer
        }
        .padding(22)
        .frame(width: OnboardingLogic.windowWidth)
        .fixedSize(horizontal: false, vertical: true)
        .animation(.easeInOut(duration: 0.2), value: presentation)
        .animation(.easeInOut(duration: 0.2), value: permissions.conflictingCopyURL)
        .onAppear {
            PermissionsManager.shared.refreshConflictingCopy()
            PermissionsManager.shared.refresh()
        }
    }

    private var presentation: OnboardingLogic.Presentation {
        OnboardingLogic.presentation(
            accessibilityTrusted: permissions.accessibilityTrusted,
            screenRecording: permissions.screenRecordingAccess,
            conflictingCopyURL: permissions.conflictingCopyURL,
            hasPromptedAccessibility: permissions.hasPromptedAccessibility,
            hasPromptedScreenRecording: permissions.hasPromptedScreenRecording
        )
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(nsImage: BrandIcon.image(pointSize: 44, palette: store.settings.startLogo))
                .resizable()
                .interpolation(.high)
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Welcome to Omnibar")
                    .font(.title2.bold())
                Text("Grant Accessibility so Omnibar can list and switch windows. Screen Recording is optional.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func conflictBanner(_ conflict: URL) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.title3)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 6) {
                Text("Another copy of Omnibar is installed")
                    .font(.subheadline.weight(.semibold))
                Text("macOS applies permission grants to \(conflict.path). Move that copy to the Trash or quit and use it instead.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([conflict])
                }
                .controlSize(.small)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.orange.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.32), lineWidth: 1)
        )
    }

    private var accessibilityCard: some View {
        permissionCard(
            title: "Accessibility",
            subtitle: "Required to read window titles and raise, minimize, tile, or close windows.",
            badge: presentation.accessibilityBadge,
            granted: presentation.accessibilityGranted,
            showsAction: presentation.accessibilityShowsEnable,
            actionTitle: presentation.accessibilityActionTitle,
            prominentAction: !permissions.hasPromptedAccessibility,
            action: {
                _ = PermissionsManager.shared.promptAccessibility()
            }
        ) {
            if presentation.showsAccessibilityHelp {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Click “Open System Settings” in the prompt, then turn on Omnibar.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Already turned on? Remove Omnibar with “−” in Accessibility settings, then click Enable or add it again.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
            }
        }
    }

    private var screenRecordingCard: some View {
        permissionCard(
            title: "Screen Recording",
            subtitle: presentation.screenRecordingSubtitle,
            badge: presentation.screenRecordingBadge,
            granted: presentation.screenRecordingGranted,
            showsAction: presentation.screenRecordingShowsEnable,
            actionTitle: presentation.screenRecordingActionTitle,
            prominentAction: false,
            action: {
                _ = PermissionsManager.shared.promptScreenRecording()
            }
        ) {
            if presentation.showsScreenRecordingRestartFallback {
                HStack(spacing: 8) {
                    Text("Turned it on and clicked “Later”?")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Restart to Apply") {
                        AppRelaunch.perform()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
                .padding(.top, 2)
            }
        }
    }

    private var dockPreferenceCard: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: store.settings.moveDockToRight ? "dock.arrow.down.rectangle" : "menubar.dock.rectangle")
                .foregroundStyle(store.settings.moveDockToRight ? Color.accentColor : Color.secondary)
                .font(.title3)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text("Hide the Dock on the right")
                    .font(.headline)
                Text("Moves the macOS Dock to the right edge and hides it while Omnibar runs. Restored when you quit.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("Hide the Dock on the right", isOn: $store.settings.moveDockToRight)
                .toggleStyle(.switch)
                .labelsHidden()
        }
        .padding(12)
        .background(cardBackground(highlighted: false))
        .overlay(cardBorder(highlighted: false))
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if !presentation.accessibilityGranted {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Waiting for Accessibility…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Check Now") {
                    PermissionsManager.shared.refreshConflictingCopy()
                    PermissionsManager.shared.refresh()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            } else if presentation.screenRecordingNeedsRestart {
                Label("Restart to finish enabling thumbnails", systemImage: "arrow.clockwise.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Label("Ready to start", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }

            Spacer(minLength: 8)

            Button(presentation.primaryTitle) {
                switch presentation.primaryAction {
                case .relaunch:
                    AppRelaunch.perform()
                case .dismiss:
                    OnboardingWindow.dismiss()
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!presentation.primaryEnabled)
        }
    }

    @ViewBuilder
    private func permissionCard<Extra: View>(
        title: String,
        subtitle: String,
        badge: OnboardingLogic.PermissionBadge,
        granted: Bool,
        showsAction: Bool,
        actionTitle: String,
        prominentAction: Bool,
        action: @escaping () -> Void,
        @ViewBuilder extra: () -> Extra
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 12) {
                statusIcon(granted: granted, badge: badge)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.headline)
                        badgePill(badge)
                    }
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if showsAction {
                    if prominentAction {
                        Button(actionTitle, action: action)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular)
                    } else {
                        Button(actionTitle, action: action)
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                    }
                }
            }
            extra()
                .padding(.leading, 36)
        }
        .padding(12)
        .background(cardBackground(highlighted: granted))
        .overlay(cardBorder(highlighted: granted))
    }

    @ViewBuilder
    private func statusIcon(granted: Bool, badge: OnboardingLogic.PermissionBadge) -> some View {
        if granted {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.title3)
        } else if badge == .waiting {
            ProgressView()
                .controlSize(.small)
        } else {
            Image(systemName: "circle")
                .foregroundStyle(.secondary)
                .font(.title3)
        }
    }

    @ViewBuilder
    private func badgePill(_ badge: OnboardingLogic.PermissionBadge) -> some View {
        let spec: (text: String, color: Color) = switch badge {
        case .required: ("Required", .orange)
        case .optional: ("Optional", .secondary)
        case .waiting: ("Listening", .accentColor)
        case .granted: ("Granted", .green)
        case .restartRequired: ("Restart required", .orange)
        }
        Text(spec.text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(spec.color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(spec.color.opacity(0.14))
            )
    }

    private func cardBackground(highlighted: Bool) -> some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(highlighted ? Color.green.opacity(0.06) : Color.primary.opacity(0.04))
    }

    private func cardBorder(highlighted: Bool) -> some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(
                highlighted ? Color.green.opacity(0.28) : Color.primary.opacity(0.10),
                lineWidth: 1
            )
    }
}
