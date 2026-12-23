import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import Observation

/// Screen Recording TCC vs what ScreenCaptureKit can actually do in this process.
///
/// `CGPreflightScreenCaptureAccess()` stays false until relaunch after a new
/// grant. Other processes' normal-level `kCGWindowName` values appear as soon
/// as the toggle is on, so that is the in-session signal that TCC listed us
/// (`tccListed`). Menu bar, wallpaper, Dock, and Control Center windows expose
/// titles without Screen Recording and must not count.
enum ScreenRecordingAccess: Equatable {
    case denied
    case pendingRestart
    case trusted

    static func resolve(trustedAtLaunch: Bool, preflight: Bool, tccListed: Bool) -> ScreenRecordingAccess {
        if trustedAtLaunch {
            return preflight ? .trusted : .denied
        }
        if preflight || tccListed {
            return .pendingRestart
        }
        return .denied
    }

    /// First read in a new process. `tccListed` is always false until `refresh()`.
    static func accessAtLaunch(preflight: Bool) -> ScreenRecordingAccess {
        resolve(trustedAtLaunch: preflight, preflight: preflight, tccListed: false)
    }

    /// Sticky in-session TCC listing. Titles can disappear; a revoke is preflight
    /// dropping after a launch-time grant.
    static func observedGrant(
        trustedAtLaunch: Bool,
        preflight: Bool,
        tccListed: Bool,
        previouslyObserved: Bool
    ) -> Bool {
        if trustedAtLaunch && !preflight {
            return false
        }
        if preflight || tccListed {
            return true
        }
        return previouslyObserved
    }

    static func titlesIndicateTCCGrant(windows: [[String: Any]], selfPID: pid_t) -> Bool {
        let normalLevel = Int(CGWindowLevelForKey(.normalWindow))
        for window in windows {
            let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.intValue ?? 0
            if pid == 0 || pid == Int(selfPID) { continue }
            let layer = (window[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            guard layer == normalLevel else { continue }
            let name = window[kCGWindowName as String] as? String
            if let name, !name.isEmpty { return true }
        }
        return false
    }
}

/// Multi-app fallback probe for Accessibility trust.
///
/// `AXIsProcessTrusted()` can lag behind a newly flipped toggle in System Settings
/// for the current process. Probing several reliable system/regular apps off the
/// main thread with a short messaging timeout avoids false negatives and UI hangs.
nonisolated enum AccessibilityProbe {
    struct AppSnapshot: Sendable, Equatable {
        let pid: pid_t
        let bundleID: String?
        let isRegular: Bool
        let isTerminated: Bool
    }

    static let messagingTimeout: Float = 0.25
    static let maxCandidates = 6

    private static let preferredBundleIDs = [
        "com.apple.finder",
        "com.apple.systempreferences",
        "com.apple.Preferences",
        "com.apple.dock"
    ]

    static func candidatePIDs(runningApps: [AppSnapshot], selfPID: pid_t) -> [pid_t] {
        var result: [pid_t] = []
        var seen: Set<pid_t> = [0, selfPID]

        for preferred in preferredBundleIDs {
            for app in runningApps where !app.isTerminated && app.bundleID == preferred {
                if seen.insert(app.pid).inserted {
                    result.append(app.pid)
                }
            }
        }
        for app in runningApps where !app.isTerminated && app.isRegular {
            if seen.insert(app.pid).inserted {
                result.append(app.pid)
            }
        }
        return result
    }

    static func canInspectAny(
        pids: [pid_t],
        requireGlobal: Bool = false,
        probe: (pid_t) -> AXError
    ) -> Bool {
        let candidates = Array(pids.prefix(maxCandidates))
        if !requireGlobal {
            for pid in candidates {
                let err = probe(pid)
                if err == .success {
                    return true
                }
                if err == .apiDisabled {
                    return false
                }
            }
            return false
        }

        // On macOS 27.3+, per-app Accessibility grants allow one app (e.g.
        // Finder) to succeed while other apps return `.apiDisabled`. Require
        // no `.apiDisabled` across candidates and at least two responsive apps
        // (when available) before treating global access as granted.
        let requiredSuccesses = min(2, candidates.count)
        guard requiredSuccesses > 0 else { return false }
        var successes = 0
        for pid in candidates {
            let err = probe(pid)
            if err == .apiDisabled {
                return false
            }
            if err == .success {
                successes += 1
            }
        }
        return successes >= requiredSuccesses
    }

    static func probeApplication(pid: pid_t) -> AXError {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, messagingTimeout)
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value)
    }
}

/// Builds the options dictionary for `AXIsProcessTrustedWithOptions`.
///
/// macOS 27.3 introduced per-app Accessibility access and requires
/// `kAXTrustedCheckOptionTargetBundleIdentifier = kAXTrustedCheckTargetAllApplications`
/// to check or prompt for global control across all apps. Resolving those constants
/// dynamically keeps the codebase compatible with older macOS SDKs (such as CI).
nonisolated enum AccessibilityTrustOptions {
    private static func loadCFStringSymbol(_ name: String) -> String? {
        let handle = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let handle, let symbol = dlsym(handle, name) else { return nil }
        let pointer = symbol.assumingMemoryBound(to: Unmanaged<CFString>?.self)
        return pointer.pointee?.takeUnretainedValue() as String?
    }

    static let targetBundleIdentifierKey: String? =
        loadCFStringSymbol("kAXTrustedCheckOptionTargetBundleIdentifier")
    static let targetAllApplicationsValue: String? =
        loadCFStringSymbol("kAXTrustedCheckTargetAllApplications")
    static let supportsPerAppAccessibility: Bool =
        targetBundleIdentifierKey != nil && targetAllApplicationsValue != nil

    static func options(
        prompt: Bool,
        targetKey: String? = targetBundleIdentifierKey,
        targetAll: String? = targetAllApplicationsValue
    ) -> [String: Any] {
        var dict: [String: Any] = [
            "AXTrustedCheckOptionPrompt": prompt
        ]
        if let targetKey, let targetAll {
            dict[targetKey] = targetAll
        }
        return dict
    }
}

/// How clicking an Enable button should interact with TCC and System Settings.
enum PermissionPromptPolicy {
    enum AccessibilityAction: Equatable {
        /// First click registers Omnibar in TCC's Accessibility table and shows
        /// macOS's native "Open System Settings" dialog without opening a
        /// competing System Settings window underneath it.
        case requestSystemPrompt
        /// Subsequent clicks jump straight to Privacy & Security → Accessibility.
        case openSystemSettings
    }

    enum ScreenRecordingAction: Equatable {
        /// First click registers Omnibar via `CGRequestScreenCaptureAccess()`
        /// and opens Privacy & Security → Screen Recording.
        case requestAndOpenSystemSettings
        /// Subsequent clicks jump straight to Privacy & Security → Screen Recording.
        case openSystemSettings
    }

    static func accessibilityAction(hasPrompted: Bool) -> AccessibilityAction {
        hasPrompted ? .openSystemSettings : .requestSystemPrompt
    }

    static func screenRecordingAction(hasPrompted: Bool) -> ScreenRecordingAction {
        hasPrompted ? .openSystemSettings : .requestAndOpenSystemSettings
    }
}

@Observable
final class PermissionsManager {
    static let shared = PermissionsManager()

    private(set) var accessibilityTrusted: Bool
    /// True only when Screen Recording was already granted at process start.
    private(set) var screenRecordingTrusted: Bool
    private(set) var screenRecordingNeedsRestart: Bool
    /// Another copy of Omnibar.app whose designated requirement differs from this process.
    private(set) var conflictingCopyURL: URL?
    private(set) var hasPromptedAccessibility = false
    private(set) var hasPromptedScreenRecording = false

    var screenRecordingAccess: ScreenRecordingAccess {
        if screenRecordingTrusted { return .trusted }
        if screenRecordingNeedsRestart { return .pendingRestart }
        return .denied
    }

    private static let isRunningTests = NSClassFromString("XCTestCase") != nil

    private let screenRecordingTrustedAtLaunch: Bool
    private var observedScreenRecordingGrant = false
    private var pollTimer: Timer?
    private var pollingOwners: Set<String> = []
    private var axProbeTask: Task<Void, Never>?
    private var conflictTask: Task<Void, Never>?
    private var accessibilityBurstTask: Task<Void, Never>?
    private var probeObservedAccessibility = false

    init() {
        if Self.isRunningTests {
            // Avoid touching TCC or probing AX from the Apple Development-signed
            // XCTest host, which would otherwise register a conflicting csreq.
            accessibilityTrusted = false
            screenRecordingTrustedAtLaunch = false
            screenRecordingTrusted = false
            screenRecordingNeedsRestart = false
            conflictingCopyURL = nil
            return
        }

        accessibilityTrusted = Self.readFastAccessibilityTrusted()
        let preflight = CGPreflightScreenCaptureAccess()
        screenRecordingTrustedAtLaunch = preflight
        let access = ScreenRecordingAccess.accessAtLaunch(preflight: preflight)
        screenRecordingTrusted = access == .trusted
        screenRecordingNeedsRestart = access == .pendingRestart
        conflictingCopyURL = nil
        refreshConflictingCopy()

        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshConflictingCopy()
                self?.refresh()
            }
        }
        for name in Self.accessibilityNotificationNames {
            DistributedNotificationCenter.default().addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.scheduleAccessibilityRefreshBurst()
                }
            }
        }
    }

    func refresh() {
        guard !Self.isRunningTests else { return }
        let fastAX = Self.readFastAccessibilityTrusted()
        let preflight = CGPreflightScreenCaptureAccess()
        let tccListed = Self.screenRecordingListedInTCC()

        if fastAX {
            probeObservedAccessibility = false
        }
        applyState(
            accessibility: fastAX || probeObservedAccessibility,
            preflight: preflight,
            tccListed: tccListed
        )

        if !fastAX {
            scheduleBackgroundAccessibilityProbe()
        }
    }

    func refreshConflictingCopy() {
        guard !Self.isRunningTests else { return }
        guard conflictTask == nil else { return }
        let ourURL = Bundle.main.bundleURL
        let bundleID = Bundle.main.bundleIdentifier ?? "io.specktronica.omnibar"
        let preferredURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        let registeredURLs = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID)
        conflictTask = Task.detached(priority: .utility) { [weak self] in
            let detected = InstallConflict.detect(
                ourURL: ourURL,
                preferredURL: preferredURL,
                registeredURLs: registeredURLs
            )
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.conflictTask = nil
                self.conflictingCopyURL = detected
            }
        }
    }

    func startPolling(owner: String = "default") {
        pollingOwners.insert(owner)
        if pollTimer == nil {
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.refresh()
                }
            }
            timer.tolerance = 0.15
            RunLoop.main.add(timer, forMode: .common)
            pollTimer = timer
        }
        refresh()
    }

    func stopPolling(owner: String = "default") {
        pollingOwners.remove(owner)
        guard pollingOwners.isEmpty else { return }
        pollTimer?.invalidate()
        pollTimer = nil
    }

    @discardableResult
    func promptAccessibility() -> Bool {
        guard !Self.isRunningTests else { return false }
        let action = PermissionPromptPolicy.accessibilityAction(hasPrompted: hasPromptedAccessibility)
        switch action {
        case .requestSystemPrompt:
            hasPromptedAccessibility = true
            let options = AccessibilityTrustOptions.options(prompt: true) as CFDictionary
            let trusted = AXIsProcessTrustedWithOptions(options)
            if trusted {
                applyState(
                    accessibility: true,
                    preflight: CGPreflightScreenCaptureAccess(),
                    tccListed: Self.screenRecordingListedInTCC()
                )
            }
        case .openSystemSettings:
            Self.openPrivacySettings(anchor: "Privacy_Accessibility")
        }
        return accessibilityTrusted
    }

    func openAccessibilitySettings() {
        hasPromptedAccessibility = true
        Self.openPrivacySettings(anchor: "Privacy_Accessibility")
    }

    @discardableResult
    func promptScreenRecording() -> Bool {
        guard !Self.isRunningTests else { return false }
        let action = PermissionPromptPolicy.screenRecordingAction(hasPrompted: hasPromptedScreenRecording)
        switch action {
        case .requestAndOpenSystemSettings:
            hasPromptedScreenRecording = true
            // Screen Recording only lists apps that have requested capture.
            // CGRequestScreenCaptureAccess() inserts this process; the + button
            // does not. Opening the pane ensures subsequent launches or prior
            // denials still land directly on the toggle.
            _ = CGRequestScreenCaptureAccess()
            Self.openPrivacySettings(anchor: "Privacy_ScreenCapture")
        case .openSystemSettings:
            Self.openPrivacySettings(anchor: "Privacy_ScreenCapture")
        }
        refresh()
        return screenRecordingTrusted
    }

    static func privacySettingsURLStrings(anchor: String) -> [String] {
        [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(anchor)",
            "x-apple.systempreferences:com.apple.preference.security?\(anchor)",
        ]
    }

    static func openPrivacySettings(anchor: String) {
        for string in privacySettingsURLStrings(anchor: anchor) {
            guard let url = URL(string: string) else { continue }
            if NSWorkspace.shared.open(url) { return }
        }
    }

    private func applyState(accessibility: Bool, preflight: Bool, tccListed: Bool) {
        let previousAX = accessibilityTrusted
        let previousSR = screenRecordingAccess

        observedScreenRecordingGrant = ScreenRecordingAccess.observedGrant(
            trustedAtLaunch: screenRecordingTrustedAtLaunch,
            preflight: preflight,
            tccListed: tccListed,
            previouslyObserved: observedScreenRecordingGrant
        )
        let access = ScreenRecordingAccess.resolve(
            trustedAtLaunch: screenRecordingTrustedAtLaunch,
            preflight: preflight,
            tccListed: observedScreenRecordingGrant
        )
        let screenTrusted = access == .trusted
        let needsRestart = access == .pendingRestart
        let changed = accessibility != accessibilityTrusted
            || screenTrusted != screenRecordingTrusted
            || needsRestart != screenRecordingNeedsRestart

        accessibilityTrusted = accessibility
        screenRecordingTrusted = screenTrusted
        screenRecordingNeedsRestart = needsRestart

        if changed {
            NotificationCenter.default.post(name: .omnibarPermissionsDidChange, object: nil)
            if OnboardingLogic.shouldAutoRevealOnboarding(
                previousAccessibility: previousAX,
                newAccessibility: accessibility,
                previousScreenRecording: previousSR,
                newScreenRecording: access
            ) {
                NotificationCenter.default.post(name: .omnibarPermissionsDidGrant, object: nil)
            }
        }
    }

    private func scheduleAccessibilityRefreshBurst() {
        accessibilityBurstTask?.cancel()
        accessibilityBurstTask = Task { @MainActor [weak self] in
            self?.refresh()
            for delay in [250, 500, 750] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled else { return }
                self?.refresh()
            }
        }
    }

    private func scheduleBackgroundAccessibilityProbe() {
        guard axProbeTask == nil else { return }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let snapshots = NSWorkspace.shared.runningApplications.map {
            AccessibilityProbe.AppSnapshot(
                pid: $0.processIdentifier,
                bundleID: $0.bundleIdentifier,
                isRegular: $0.activationPolicy == .regular,
                isTerminated: $0.isTerminated
            )
        }
        let pids = AccessibilityProbe.candidatePIDs(runningApps: snapshots, selfPID: selfPID)
        guard !pids.isEmpty else { return }

        let requireGlobal = AccessibilityTrustOptions.supportsPerAppAccessibility
        axProbeTask = Task.detached(priority: .userInitiated) { [weak self] in
            let canInspect = AccessibilityProbe.canInspectAny(
                pids: pids,
                requireGlobal: requireGlobal,
                probe: AccessibilityProbe.probeApplication(pid:)
            )
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.axProbeTask = nil
                self.probeObservedAccessibility = canInspect
                let fastAX = Self.readFastAccessibilityTrusted()
                if fastAX {
                    self.probeObservedAccessibility = false
                }
                self.applyState(
                    accessibility: fastAX || canInspect,
                    preflight: CGPreflightScreenCaptureAccess(),
                    tccListed: Self.screenRecordingListedInTCC()
                )
            }
        }
    }

    static let accessibilityNotificationNames: [Notification.Name] = [
        Notification.Name("com.apple.accessibility.api"),
        Notification.Name("com.apple.TCC.kTCCServiceAccessibilityPerTarget.authorization.changed"),
    ]

    static func readFastAccessibilityTrusted() -> Bool {
        let options = AccessibilityTrustOptions.options(prompt: false) as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    private static func screenRecordingListedInTCC() -> Bool {
        let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
        return ScreenRecordingAccess.titlesIndicateTCCGrant(
            windows: windows,
            selfPID: ProcessInfo.processInfo.processIdentifier
        )
    }
}
