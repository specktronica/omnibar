import XCTest
@testable import Omnibar

@MainActor
final class OnboardingLogicTests: XCTestCase {
    private let cask = URL(fileURLWithPath: "/Applications/Omnibar.app")

    func testLaunchPathIgnoresScreenRecording() {
        let rows: [(ax: Bool, sr: ScreenRecordingAccess, path: OnboardingLogic.LaunchPath)] = [
            (false, .denied, .showOnboarding),
            (false, .pendingRestart, .showOnboarding),
            (false, .trusted, .showOnboarding),
            (true, .denied, .startTaskbar),
            (true, .pendingRestart, .startTaskbar),
            (true, .trusted, .startTaskbar),
        ]
        for row in rows {
            XCTAssertEqual(
                OnboardingLogic.launchPath(accessibilityTrusted: row.ax),
                row.path,
                "AX \(row.ax) SR \(row.sr)"
            )
        }
    }

    func testWelcomeContinueDisabledWhenAccessibilityDenied() {
        let ui = OnboardingLogic.presentation(
            accessibilityTrusted: false,
            screenRecording: .denied,
            conflictingCopyURL: nil
        )
        XCTAssertFalse(ui.accessibilityGranted)
        XCTAssertTrue(ui.accessibilityShowsEnable)
        XCTAssertEqual(ui.accessibilityBadge, .required)
        XCTAssertEqual(ui.accessibilityActionTitle, "Enable")
        XCTAssertFalse(ui.showsAccessibilityHelp)
        XCTAssertFalse(ui.screenRecordingGranted)
        XCTAssertTrue(ui.screenRecordingShowsEnable)
        XCTAssertEqual(ui.screenRecordingBadge, .optional)
        XCTAssertEqual(ui.screenRecordingActionTitle, "Enable")
        XCTAssertEqual(ui.screenRecordingSubtitle, OnboardingLogic.screenRecordingOptionalSubtitle)
        XCTAssertFalse(ui.showsScreenRecordingRestartFallback)
        XCTAssertEqual(ui.primaryTitle, "Continue")
        XCTAssertFalse(ui.primaryEnabled)
        XCTAssertEqual(ui.primaryAction, .dismiss)
        XCTAssertFalse(ui.showsConflictWarning)
    }

    func testPromptedAccessibilityShowsWaitingHelpAndOpenSettings() {
        let legacy = OnboardingLogic.presentation(
            accessibilityTrusted: false,
            screenRecording: .denied,
            conflictingCopyURL: nil,
            hasPromptedAccessibility: true,
            usesSystemProtectionOverridePane: false
        )
        XCTAssertEqual(legacy.accessibilityBadge, .waiting)
        XCTAssertEqual(legacy.accessibilityActionTitle, "Open Settings")
        XCTAssertTrue(legacy.showsAccessibilityHelp)
        XCTAssertEqual(legacy.accessibilityHelpPrimary, OnboardingLogic.accessibilityHelpPrimaryLegacy)
        XCTAssertEqual(legacy.accessibilityHelpSecondary, OnboardingLogic.accessibilityHelpSecondaryLegacy)

        let overridePane = OnboardingLogic.presentation(
            accessibilityTrusted: false,
            screenRecording: .denied,
            conflictingCopyURL: nil,
            hasPromptedAccessibility: true,
            usesSystemProtectionOverridePane: true
        )
        XCTAssertEqual(overridePane.accessibilityHelpPrimary, OnboardingLogic.accessibilityHelpPrimaryOverridePane)
        XCTAssertEqual(overridePane.accessibilityHelpSecondary, OnboardingLogic.accessibilityHelpSecondaryOverridePane)
    }

    func testPromptedScreenRecordingShowsWaitingAndRestartFallback() {
        let ui = OnboardingLogic.presentation(
            accessibilityTrusted: true,
            screenRecording: .denied,
            conflictingCopyURL: nil,
            hasPromptedScreenRecording: true
        )
        XCTAssertEqual(ui.screenRecordingBadge, .waiting)
        XCTAssertEqual(ui.screenRecordingActionTitle, "Open Settings")
        XCTAssertTrue(ui.showsScreenRecordingRestartFallback)
    }

    func testWelcomeContinueEnabledWhenAccessibilityGrantedAndScreenRecordingDenied() {
        let ui = OnboardingLogic.presentation(
            accessibilityTrusted: true,
            screenRecording: .denied,
            conflictingCopyURL: nil,
            hasPromptedAccessibility: true
        )
        XCTAssertTrue(ui.accessibilityGranted)
        XCTAssertFalse(ui.accessibilityShowsEnable)
        XCTAssertEqual(ui.accessibilityBadge, .granted)
        XCTAssertFalse(ui.showsAccessibilityHelp)
        XCTAssertTrue(ui.screenRecordingShowsEnable)
        XCTAssertEqual(ui.primaryTitle, "Continue")
        XCTAssertTrue(ui.primaryEnabled)
        XCTAssertEqual(ui.primaryAction, .dismiss)
    }

    func testWelcomeRestartWhenScreenRecordingPendingWithoutAccessibility() {
        let ui = OnboardingLogic.presentation(
            accessibilityTrusted: false,
            screenRecording: .pendingRestart,
            conflictingCopyURL: nil,
            hasPromptedScreenRecording: true
        )
        XCTAssertTrue(ui.screenRecordingGranted)
        XCTAssertTrue(ui.screenRecordingShowsEnable)
        XCTAssertEqual(ui.screenRecordingBadge, .restartRequired)
        XCTAssertEqual(ui.screenRecordingActionTitle, "Open Settings")
        XCTAssertEqual(ui.screenRecordingSubtitle, OnboardingLogic.screenRecordingRestartSubtitle)
        XCTAssertFalse(ui.showsScreenRecordingRestartFallback)
        XCTAssertEqual(ui.primaryTitle, "Restart")
        XCTAssertTrue(ui.primaryEnabled)
        XCTAssertEqual(ui.primaryAction, .relaunch)
    }

    func testWelcomeRestartAndStartWhenScreenRecordingPendingWithAccessibility() {
        let ui = OnboardingLogic.presentation(
            accessibilityTrusted: true,
            screenRecording: .pendingRestart,
            conflictingCopyURL: nil
        )
        XCTAssertEqual(ui.primaryTitle, "Restart & Start")
        XCTAssertTrue(ui.primaryEnabled)
        XCTAssertEqual(ui.primaryAction, .relaunch)
    }

    func testWelcomeHidesScreenRecordingEnableWhenTrustedAtLaunch() {
        let ui = OnboardingLogic.presentation(
            accessibilityTrusted: false,
            screenRecording: .trusted,
            conflictingCopyURL: nil,
            hasPromptedScreenRecording: true
        )
        XCTAssertTrue(ui.screenRecordingGranted)
        XCTAssertFalse(ui.screenRecordingShowsEnable)
        XCTAssertEqual(ui.screenRecordingBadge, .granted)
        XCTAssertEqual(ui.screenRecordingSubtitle, OnboardingLogic.screenRecordingTrustedSubtitle)
        XCTAssertFalse(ui.showsScreenRecordingRestartFallback)
        XCTAssertEqual(ui.primaryTitle, "Continue")
        XCTAssertFalse(ui.primaryEnabled)
        XCTAssertEqual(ui.primaryAction, .dismiss)
    }

    func testConflictWarningDoesNotChangeContinueRules() {
        let ui = OnboardingLogic.presentation(
            accessibilityTrusted: false,
            screenRecording: .denied,
            conflictingCopyURL: cask
        )
        XCTAssertTrue(ui.showsConflictWarning)
        XCTAssertFalse(ui.primaryEnabled)
        XCTAssertEqual(ui.primaryTitle, "Continue")
    }

    func testAutoRevealTriggersOnlyOnNewGrants() {
        XCTAssertTrue(
            OnboardingLogic.shouldAutoRevealOnboarding(
                previousAccessibility: false,
                newAccessibility: true,
                previousScreenRecording: .denied,
                newScreenRecording: .denied
            )
        )
        XCTAssertTrue(
            OnboardingLogic.shouldAutoRevealOnboarding(
                previousAccessibility: true,
                newAccessibility: true,
                previousScreenRecording: .denied,
                newScreenRecording: .pendingRestart
            )
        )
        XCTAssertTrue(
            OnboardingLogic.shouldAutoRevealOnboarding(
                previousAccessibility: false,
                newAccessibility: false,
                previousScreenRecording: .denied,
                newScreenRecording: .trusted
            )
        )
        XCTAssertFalse(
            OnboardingLogic.shouldAutoRevealOnboarding(
                previousAccessibility: true,
                newAccessibility: true,
                previousScreenRecording: .pendingRestart,
                newScreenRecording: .pendingRestart
            )
        )
        XCTAssertFalse(
            OnboardingLogic.shouldAutoRevealOnboarding(
                previousAccessibility: true,
                newAccessibility: false,
                previousScreenRecording: .trusted,
                newScreenRecording: .denied
            )
        )
    }

    func testMidSessionTitlesFlipToPendingRestartAndStayObserved() {
        let first = OnboardingLogic.sessionAccess(
            trustedAtLaunch: false,
            preflight: false,
            tccListed: true,
            previouslyObserved: false
        )
        XCTAssertTrue(first.observed)
        XCTAssertEqual(first.access, .pendingRestart)

        let later = OnboardingLogic.sessionAccess(
            trustedAtLaunch: false,
            preflight: false,
            tccListed: false,
            previouslyObserved: first.observed
        )
        XCTAssertTrue(later.observed)
        XCTAssertEqual(later.access, .pendingRestart)

        let ui = OnboardingLogic.presentation(
            accessibilityTrusted: false,
            screenRecording: later.access,
            conflictingCopyURL: nil
        )
        XCTAssertEqual(ui.primaryAction, .relaunch)
        XCTAssertTrue(ui.primaryEnabled)
    }

    func testMidSessionRevokeWhenPreflightDropsAfterLaunchGrant() {
        let revoked = OnboardingLogic.sessionAccess(
            trustedAtLaunch: true,
            preflight: false,
            tccListed: true,
            previouslyObserved: true
        )
        XCTAssertFalse(revoked.observed)
        XCTAssertEqual(revoked.access, .denied)
    }

    func testMidSessionAccessibilityProbeEnablesContinueWithoutRestart() {
        let session = OnboardingLogic.sessionAccess(
            trustedAtLaunch: false,
            preflight: false,
            tccListed: false,
            previouslyObserved: false
        )
        XCTAssertEqual(session.access, .denied)
        let ui = OnboardingLogic.presentation(
            accessibilityTrusted: true,
            screenRecording: session.access,
            conflictingCopyURL: nil
        )
        XCTAssertEqual(ui.primaryTitle, "Continue")
        XCTAssertTrue(ui.primaryEnabled)
        XCTAssertEqual(ui.primaryAction, .dismiss)
    }

    func testRelaunchHappyPathSkipsWelcomeWithTrustedScreenRecording() {
        let access = ScreenRecordingAccess.accessAtLaunch(preflight: true)
        XCTAssertEqual(access, .trusted)
        XCTAssertEqual(OnboardingLogic.launchPath(accessibilityTrusted: true), .startTaskbar)
    }

    func testRelaunchTCCMismatchShowsWelcomeWithContinueDisabled() {
        let access = ScreenRecordingAccess.accessAtLaunch(preflight: false)
        XCTAssertEqual(access, .denied)
        XCTAssertEqual(OnboardingLogic.launchPath(accessibilityTrusted: false), .showOnboarding)
        let afterRefresh = OnboardingLogic.sessionAccess(
            trustedAtLaunch: false,
            preflight: false,
            tccListed: false,
            previouslyObserved: false
        )
        XCTAssertEqual(afterRefresh.access, .denied)
        let ui = OnboardingLogic.presentation(
            accessibilityTrusted: false,
            screenRecording: afterRefresh.access,
            conflictingCopyURL: nil
        )
        XCTAssertEqual(ui.primaryTitle, "Continue")
        XCTAssertFalse(ui.primaryEnabled)
    }

    func testRelaunchTitlesStillVisibleShowsRestart() {
        let access = ScreenRecordingAccess.accessAtLaunch(preflight: false)
        XCTAssertEqual(access, .denied)
        XCTAssertEqual(OnboardingLogic.launchPath(accessibilityTrusted: false), .showOnboarding)
        let afterRefresh = OnboardingLogic.sessionAccess(
            trustedAtLaunch: false,
            preflight: false,
            tccListed: true,
            previouslyObserved: false
        )
        XCTAssertEqual(afterRefresh.access, .pendingRestart)
        let ui = OnboardingLogic.presentation(
            accessibilityTrusted: false,
            screenRecording: afterRefresh.access,
            conflictingCopyURL: nil
        )
        XCTAssertEqual(ui.primaryAction, .relaunch)
        XCTAssertTrue(ui.primaryEnabled)
    }

    func testRelaunchAccessibilityProbeSkipsWelcomeWithoutThumbnails() {
        let access = ScreenRecordingAccess.accessAtLaunch(preflight: false)
        XCTAssertEqual(access, .denied)
        XCTAssertEqual(OnboardingLogic.launchPath(accessibilityTrusted: true), .startTaskbar)
    }

    func testShouldStartTaskbarGuards() {
        XCTAssertTrue(
            OnboardingLogic.shouldStartTaskbar(
                accessibilityTrusted: true,
                onboardingShowing: false,
                relaunchInProgress: false,
                alreadyStarted: false
            )
        )
        XCTAssertFalse(
            OnboardingLogic.shouldStartTaskbar(
                accessibilityTrusted: false,
                onboardingShowing: false,
                relaunchInProgress: false,
                alreadyStarted: false
            )
        )
        XCTAssertFalse(
            OnboardingLogic.shouldStartTaskbar(
                accessibilityTrusted: true,
                onboardingShowing: true,
                relaunchInProgress: false,
                alreadyStarted: false
            )
        )
        XCTAssertFalse(
            OnboardingLogic.shouldStartTaskbar(
                accessibilityTrusted: true,
                onboardingShowing: false,
                relaunchInProgress: true,
                alreadyStarted: false
            )
        )
        XCTAssertFalse(
            OnboardingLogic.shouldStartTaskbar(
                accessibilityTrusted: true,
                onboardingShowing: false,
                relaunchInProgress: false,
                alreadyStarted: true
            )
        )
    }

    func testFinishPostsPermissionsChangeOnlyWhenAccessibilityTrustedAndNotRelaunching() {
        XCTAssertTrue(
            OnboardingLogic.shouldPostPermissionsDidChange(
                relaunchInProgress: false,
                accessibilityTrusted: true
            )
        )
        XCTAssertFalse(
            OnboardingLogic.shouldPostPermissionsDidChange(
                relaunchInProgress: true,
                accessibilityTrusted: true
            )
        )
        XCTAssertFalse(
            OnboardingLogic.shouldPostPermissionsDidChange(
                relaunchInProgress: false,
                accessibilityTrusted: false
            )
        )
    }

    func testReopenActions() {
        XCTAssertEqual(
            OnboardingLogic.reopenAction(
                suppressReopen: true,
                onboardingShowing: true,
                accessibilityTrusted: true
            ),
            .ignore
        )
        XCTAssertEqual(
            OnboardingLogic.reopenAction(
                suppressReopen: false,
                onboardingShowing: true,
                accessibilityTrusted: false
            ),
            .revealOnboarding
        )
        XCTAssertEqual(
            OnboardingLogic.reopenAction(
                suppressReopen: false,
                onboardingShowing: false,
                accessibilityTrusted: true
            ),
            .showSettings
        )
        XCTAssertEqual(
            OnboardingLogic.reopenAction(
                suppressReopen: false,
                onboardingShowing: false,
                accessibilityTrusted: false
            ),
            .showOnboarding
        )
    }

    func testConflictWarningMessageAdaptsToOverridePane() {
        let legacy = OnboardingLogic.conflictWarningMessage(
            for: cask.path,
            usesSystemProtectionOverridePane: false
        )
        XCTAssertTrue(legacy.contains(cask.path))
        XCTAssertTrue(legacy.contains("“−”"))

        let overridePane = OnboardingLogic.conflictWarningMessage(
            for: cask.path,
            usesSystemProtectionOverridePane: true
        )
        XCTAssertTrue(overridePane.contains(cask.path))
        XCTAssertTrue(overridePane.contains("Remove Access"))
        XCTAssertTrue(overridePane.contains("System & App Protection Override"))
    }

    func testLaunchpadCandidateURLsPreferLaunchpadThenAppsAndDeduplicate() {
        let launchpad = URL(fileURLWithPath: "/System/Applications/Launchpad.app")
        let apps = URL(fileURLWithPath: "/System/Applications/Apps.app")
        let candidates = StartMenuPanel.launchpadCandidateURLs(
            launchpadBundleURL: launchpad,
            appsBundleURL: apps
        )
        XCTAssertEqual(candidates, [launchpad, apps])

        let fallback = StartMenuPanel.launchpadCandidateURLs(
            launchpadBundleURL: nil,
            appsBundleURL: nil
        )
        XCTAssertEqual(fallback, [launchpad, apps])
    }

    func testOnboardingWindowHasNonCollapsedInitialSize() {
        let window = OnboardingWindow.makeWindow()
        window.layoutIfNeeded()
        XCTAssertGreaterThanOrEqual(window.frame.width, OnboardingLogic.windowWidth)
        XCTAssertGreaterThanOrEqual(window.contentLayoutRect.height, 300)
    }
}
