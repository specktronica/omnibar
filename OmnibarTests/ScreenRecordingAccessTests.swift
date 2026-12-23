import CoreGraphics
import XCTest
@testable import Omnibar

@MainActor
final class ScreenRecordingAccessTests: XCTestCase {
    func testDeniedWhenNeitherPreflightNorTCCList() {
        XCTAssertEqual(
            ScreenRecordingAccess.resolve(trustedAtLaunch: false, preflight: false, tccListed: false),
            .denied
        )
    }

    func testRevokedWhenPreflightDropsAfterLaunchGrant() {
        XCTAssertEqual(
            ScreenRecordingAccess.resolve(trustedAtLaunch: true, preflight: false, tccListed: true),
            .denied
        )
    }

    func testPendingRestartWhenTitlesAppearWithoutPreflight() {
        XCTAssertEqual(
            ScreenRecordingAccess.resolve(trustedAtLaunch: false, preflight: false, tccListed: true),
            .pendingRestart
        )
    }

    func testPendingRestartWhenPreflightFlipsAfterLaunch() {
        XCTAssertEqual(
            ScreenRecordingAccess.resolve(trustedAtLaunch: false, preflight: true, tccListed: false),
            .pendingRestart
        )
    }

    func testTrustedWhenGrantedAtLaunch() {
        XCTAssertEqual(
            ScreenRecordingAccess.resolve(trustedAtLaunch: true, preflight: true, tccListed: true),
            .trusted
        )
    }

    func testAccessAtLaunchIsTrustedOnlyWhenPreflightIsTrue() {
        XCTAssertEqual(ScreenRecordingAccess.accessAtLaunch(preflight: true), .trusted)
        XCTAssertEqual(ScreenRecordingAccess.accessAtLaunch(preflight: false), .denied)
    }

    func testObservedGrantSetsTrueFromPreflightOrTitles() {
        XCTAssertTrue(
            ScreenRecordingAccess.observedGrant(
                trustedAtLaunch: false,
                preflight: true,
                tccListed: false,
                previouslyObserved: false
            )
        )
        XCTAssertTrue(
            ScreenRecordingAccess.observedGrant(
                trustedAtLaunch: false,
                preflight: false,
                tccListed: true,
                previouslyObserved: false
            )
        )
    }

    func testObservedGrantStaysTrueWhenTitlesDisappear() {
        XCTAssertTrue(
            ScreenRecordingAccess.observedGrant(
                trustedAtLaunch: false,
                preflight: false,
                tccListed: false,
                previouslyObserved: true
            )
        )
    }

    func testObservedGrantClearsWhenPreflightDropsAfterLaunchGrant() {
        XCTAssertFalse(
            ScreenRecordingAccess.observedGrant(
                trustedAtLaunch: true,
                preflight: false,
                tccListed: true,
                previouslyObserved: true
            )
        )
    }

    func testTitlesIndicateTCCGrantIgnoresOwnProcessAndEmptyNames() {
        let selfPID: pid_t = 42
        let windows: [[String: Any]] = [
            [
                kCGWindowOwnerPID as String: NSNumber(value: selfPID),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowName as String: "Omnibar",
            ],
            [
                kCGWindowOwnerPID as String: NSNumber(value: 99),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowName as String: "",
            ],
        ]
        XCTAssertFalse(ScreenRecordingAccess.titlesIndicateTCCGrant(windows: windows, selfPID: selfPID))
    }

    func testTitlesIndicateTCCGrantIgnoresSystemWindowsThatLeakTitlesWithoutPermission() {
        let selfPID: pid_t = 42
        let windows: [[String: Any]] = [
            [
                kCGWindowOwnerPID as String: NSNumber(value: 1),
                kCGWindowLayer as String: NSNumber(value: 24),
                kCGWindowName as String: "Menubar",
            ],
            [
                kCGWindowOwnerPID as String: NSNumber(value: 2),
                kCGWindowLayer as String: NSNumber(value: -2147483624),
                kCGWindowName as String: "Wallpaper-EC12A353-7677-45AC-841C-92E9F356958E",
            ],
            [
                kCGWindowOwnerPID as String: NSNumber(value: 2),
                kCGWindowLayer as String: NSNumber(value: 20),
                kCGWindowName as String: "Dock",
            ],
            [
                kCGWindowOwnerPID as String: NSNumber(value: 3),
                kCGWindowLayer as String: NSNumber(value: 25),
                kCGWindowName as String: "Item-0",
            ],
            [
                kCGWindowOwnerPID as String: NSNumber(value: 1),
                kCGWindowLayer as String: NSNumber(value: -2147483626),
                kCGWindowName as String: "Display 1 Backstop",
            ],
        ]
        XCTAssertFalse(ScreenRecordingAccess.titlesIndicateTCCGrant(windows: windows, selfPID: selfPID))
    }

    func testTitlesIndicateTCCGrantWhenAnotherProcessHasANormalWindowTitle() {
        let selfPID: pid_t = 42
        let windows: [[String: Any]] = [
            [
                kCGWindowOwnerPID as String: NSNumber(value: 1),
                kCGWindowLayer as String: NSNumber(value: 24),
                kCGWindowName as String: "Menubar",
            ],
            [
                kCGWindowOwnerPID as String: NSNumber(value: 99),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowName as String: "Safari",
            ],
        ]
        XCTAssertTrue(ScreenRecordingAccess.titlesIndicateTCCGrant(windows: windows, selfPID: selfPID))
    }

    func testPrivacySettingsURLsPreferModernThenLegacyAnchors() {
        let urls = PermissionsManager.privacySettingsURLStrings(anchor: "Privacy_Accessibility")
        XCTAssertEqual(
            urls,
            [
                "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
                "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
            ]
        )
        let screen = PermissionsManager.privacySettingsURLStrings(anchor: "Privacy_ScreenCapture")
        XCTAssertTrue(screen[0].hasSuffix("Privacy_ScreenCapture"))
        XCTAssertTrue(screen[1].hasSuffix("Privacy_ScreenCapture"))
    }
}

@MainActor
final class AppRelaunchTests: XCTestCase {
    func testShellQuotedWrapsInSingleQuotes() {
        XCTAssertEqual(AppRelaunch.shellQuoted("/Applications/Omnibar.app"), "'/Applications/Omnibar.app'")
    }

    func testShellQuotedEscapesEmbeddedSingleQuotes() {
        XCTAssertEqual(AppRelaunch.shellQuoted("it's"), "'it'\\''s'")
    }

    func testWaitThenOpenScriptWaitsForPidThenOpensBundle() {
        let script = AppRelaunch.waitThenOpenScript(pid: 4321, bundlePath: "/Apps/Omnibar.app")
        XCTAssertTrue(script.contains("/bin/kill -0 4321"))
        XCTAssertTrue(script.contains("/usr/bin/open '/Apps/Omnibar.app'"))
        XCTAssertFalse(script.contains("open -n"))
    }
}

@MainActor
final class AccessibilityProbeTests: XCTestCase {
    func testCandidatePIDsPrioritizesSystemAppsAndFiltersInvalid() {
        let apps: [AccessibilityProbe.AppSnapshot] = [
            .init(pid: 10, bundleID: "com.thirdparty.app", isRegular: true, isTerminated: false),
            .init(pid: 42, bundleID: "io.specktronica.omnibar", isRegular: true, isTerminated: false),
            .init(pid: 0, bundleID: "com.apple.finder", isRegular: true, isTerminated: false),
            .init(pid: 20, bundleID: "com.apple.dock", isRegular: false, isTerminated: false),
            .init(pid: 30, bundleID: "com.apple.finder", isRegular: true, isTerminated: false),
            .init(pid: 35, bundleID: "com.apple.systempreferences", isRegular: true, isTerminated: false),
            .init(pid: 50, bundleID: "com.terminated.app", isRegular: true, isTerminated: true),
            .init(pid: 60, bundleID: "com.helper.agent", isRegular: false, isTerminated: false),
            .init(pid: 30, bundleID: "com.apple.finder", isRegular: true, isTerminated: false),
        ]
        let pids = AccessibilityProbe.candidatePIDs(runningApps: apps, selfPID: 42)
        XCTAssertEqual(pids, [30, 35, 20, 10])
    }

    func testCanInspectAnyShortCircuitsOnAPIDisabled() {
        var probed: [pid_t] = []
        let trusted = AccessibilityProbe.canInspectAny(pids: [1, 2, 3]) { pid in
            probed.append(pid)
            return .apiDisabled
        }
        XCTAssertFalse(trusted)
        XCTAssertEqual(probed, [1])
    }

    func testCanInspectAnyFallsThroughTransientErrorsToSucceedingApp() {
        var probed: [pid_t] = []
        let trusted = AccessibilityProbe.canInspectAny(pids: [1, 2, 3]) { pid in
            probed.append(pid)
            return pid == 2 ? .success : .cannotComplete
        }
        XCTAssertTrue(trusted)
        XCTAssertEqual(probed, [1, 2])
    }

    func testCanInspectAnyRespectsCandidateCap() {
        var probed: [pid_t] = []
        let pids = Array(1...12).map { pid_t($0) }
        let trusted = AccessibilityProbe.canInspectAny(pids: pids) { pid in
            probed.append(pid)
            return .cannotComplete
        }
        XCTAssertFalse(trusted)
        XCTAssertEqual(probed.count, AccessibilityProbe.maxCandidates)
    }

    func testCanInspectAnyRequireGlobalRejectsPerAppGrant() {
        // Simulates macOS 27.3 per-app grant where Finder succeeds but another app is apiDisabled.
        let trusted = AccessibilityProbe.canInspectAny(pids: [1, 2, 3], requireGlobal: true) { pid in
            pid == 1 ? .success : .apiDisabled
        }
        XCTAssertFalse(trusted)
    }

    func testCanInspectAnyRequireGlobalSucceedsWhenMultipleAppsRespondAndNoneDisabled() {
        let trusted = AccessibilityProbe.canInspectAny(pids: [1, 2, 3], requireGlobal: true) { pid in
            pid == 2 ? .cannotComplete : .success
        }
        XCTAssertTrue(trusted)
    }

    func testCanInspectAnyRequireGlobalRejectsSingleSuccessOutOfMultipleCandidates() {
        let trusted = AccessibilityProbe.canInspectAny(pids: [1, 2, 3], requireGlobal: true) { pid in
            pid == 1 ? .success : .cannotComplete
        }
        XCTAssertFalse(trusted)
    }
}

@MainActor
final class PermissionPromptPolicyTests: XCTestCase {
    func testAccessibilityPromptsFirstThenOpensSettingsDirectly() {
        XCTAssertEqual(
            PermissionPromptPolicy.accessibilityAction(hasPrompted: false),
            .requestSystemPrompt
        )
        XCTAssertEqual(
            PermissionPromptPolicy.accessibilityAction(hasPrompted: true),
            .openSystemSettings
        )
    }

    func testScreenRecordingRequestsFirstThenOpensSettingsDirectly() {
        XCTAssertEqual(
            PermissionPromptPolicy.screenRecordingAction(hasPrompted: false),
            .requestAndOpenSystemSettings
        )
        XCTAssertEqual(
            PermissionPromptPolicy.screenRecordingAction(hasPrompted: true),
            .openSystemSettings
        )
    }
}

@MainActor
final class AccessibilityTrustOptionsTests: XCTestCase {
    func testPromptOptionsIncludeTargetAllApplicationsWhenSymbolsAvailable() {
        let key = "AXTrustedCheckOptionTargetBundleIdentifier"
        let all = "*"
        let opts = AccessibilityTrustOptions.options(prompt: true, targetKey: key, targetAll: all)
        XCTAssertEqual(opts["AXTrustedCheckOptionPrompt"] as? Bool, true)
        XCTAssertEqual(opts[key] as? String, "*")
    }

    func testNonPromptOptionsIncludeTargetAllApplicationsWhenSymbolsAvailable() {
        let key = "AXTrustedCheckOptionTargetBundleIdentifier"
        let all = "*"
        let opts = AccessibilityTrustOptions.options(prompt: false, targetKey: key, targetAll: all)
        XCTAssertEqual(opts["AXTrustedCheckOptionPrompt"] as? Bool, false)
        XCTAssertEqual(opts[key] as? String, "*")
    }

    func testPromptOptionsGracefullyOmitTargetOnOlderMacOS() {
        let opts = AccessibilityTrustOptions.options(prompt: true, targetKey: nil, targetAll: nil)
        XCTAssertEqual(opts["AXTrustedCheckOptionPrompt"] as? Bool, true)
        XCTAssertEqual(opts.count, 1)
    }

    func testAccessibilityNotificationsIncludeLegacyAndPerTargetChanges() {
        let rawNames = PermissionsManager.accessibilityNotificationNames.map(\.rawValue)
        XCTAssertTrue(rawNames.contains("com.apple.accessibility.api"))
        XCTAssertTrue(rawNames.contains("com.apple.TCC.kTCCServiceAccessibilityPerTarget.authorization.changed"))
    }
}
