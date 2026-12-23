import CoreGraphics
import Foundation

enum OnboardingLogic {
    enum LaunchPath: Equatable {
        case startTaskbar
        case showOnboarding
    }

    enum PrimaryAction: Equatable {
        case dismiss
        case relaunch
    }

    enum ReopenAction: Equatable {
        case ignore
        case revealOnboarding
        case showOnboarding
        case showSettings
    }

    enum PermissionBadge: Equatable {
        case required
        case optional
        case waiting
        case granted
        case restartRequired
    }

    struct Presentation: Equatable {
        var accessibilityGranted: Bool
        var accessibilityShowsEnable: Bool
        var accessibilityBadge: PermissionBadge
        var accessibilityActionTitle: String
        var showsAccessibilityHelp: Bool
        var accessibilityHelpPrimary: String
        var accessibilityHelpSecondary: String
        var screenRecordingGranted: Bool
        var screenRecordingShowsEnable: Bool
        var screenRecordingNeedsRestart: Bool
        var screenRecordingBadge: PermissionBadge
        var screenRecordingActionTitle: String
        var screenRecordingSubtitle: String
        var showsScreenRecordingRestartFallback: Bool
        var primaryTitle: String
        var primaryEnabled: Bool
        var primaryAction: PrimaryAction
        var showsConflictWarning: Bool
    }

    static let windowWidth: CGFloat = 480

    static let accessibilityHelpPrimaryLegacy =
        "Click “Open System Settings” in the prompt, then turn on Omnibar."
    static let accessibilityHelpSecondaryLegacy =
        "Already turned on? Remove Omnibar with “−” in Accessibility settings, then click Enable or add it again."
    static let accessibilityHelpPrimaryOverridePane =
        "In Privacy & Security → System & App Protection Override, allow Omnibar and turn on “Control Your Entire Mac and All Apps” (or click Open Settings)."
    static let accessibilityHelpSecondaryOverridePane =
        "Already listed or only allowed for specific apps? Open Omnibar there to enable “Control Your Entire Mac and All Apps”, or click Remove Access and add Omnibar from Applications again."

    static func conflictWarningMessage(
        for path: String,
        usesSystemProtectionOverridePane: Bool = usesSystemProtectionOverridePane
    ) -> String {
        if usesSystemProtectionOverridePane {
            return "macOS may bind permission grants to \(path) instead of this copy. Move that copy to the Trash, click Remove Access for Omnibar in System & App Protection Override, and add it again."
        }
        return "macOS may bind permission grants to \(path) instead of this copy. Move that copy to the Trash, remove Omnibar with “−” in Settings, and add it again."
    }

    static var usesSystemProtectionOverridePane: Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
        )
    }

    static let screenRecordingRestartSubtitle =
        "Granted. Restart Omnibar to enable live hover thumbnails."
    static let screenRecordingTrustedSubtitle =
        "Enabled. Live window thumbnails will appear on hover."
    static let screenRecordingOptionalSubtitle =
        "Optional. Enables live window thumbnails on hover."

    static func launchPath(accessibilityTrusted: Bool) -> LaunchPath {
        accessibilityTrusted ? .startTaskbar : .showOnboarding
    }

    static func presentation(
        accessibilityTrusted: Bool,
        screenRecording: ScreenRecordingAccess,
        conflictingCopyURL: URL?,
        hasPromptedAccessibility: Bool = false,
        hasPromptedScreenRecording: Bool = false,
        usesSystemProtectionOverridePane: Bool = usesSystemProtectionOverridePane
    ) -> Presentation {
        let needsRestart = screenRecording == .pendingRestart
        let trusted = screenRecording == .trusted
        let hasConflict = conflictingCopyURL != nil

        let accessibilityBadge: PermissionBadge = if accessibilityTrusted {
            .granted
        } else if hasPromptedAccessibility {
            .waiting
        } else {
            .required
        }

        let screenRecordingBadge: PermissionBadge = if trusted {
            .granted
        } else if needsRestart {
            .restartRequired
        } else if hasPromptedScreenRecording {
            .waiting
        } else {
            .optional
        }

        let screenRecordingSubtitle: String = switch screenRecording {
        case .trusted: screenRecordingTrustedSubtitle
        case .pendingRestart: screenRecordingRestartSubtitle
        case .denied: screenRecordingOptionalSubtitle
        }

        let screenRecordingActionTitle: String = if needsRestart || hasPromptedScreenRecording {
            "Open Settings"
        } else {
            "Enable"
        }

        let primaryTitle: String = if needsRestart {
            accessibilityTrusted ? "Restart & Start" : "Restart"
        } else {
            "Continue"
        }

        return Presentation(
            accessibilityGranted: accessibilityTrusted,
            accessibilityShowsEnable: !accessibilityTrusted,
            accessibilityBadge: accessibilityBadge,
            accessibilityActionTitle: hasPromptedAccessibility ? "Open Settings" : "Enable",
            showsAccessibilityHelp: !accessibilityTrusted && hasPromptedAccessibility,
            accessibilityHelpPrimary: usesSystemProtectionOverridePane
                ? accessibilityHelpPrimaryOverridePane
                : accessibilityHelpPrimaryLegacy,
            accessibilityHelpSecondary: usesSystemProtectionOverridePane
                ? accessibilityHelpSecondaryOverridePane
                : accessibilityHelpSecondaryLegacy,
            screenRecordingGranted: trusted || needsRestart,
            screenRecordingShowsEnable: !trusted,
            screenRecordingNeedsRestart: needsRestart,
            screenRecordingBadge: screenRecordingBadge,
            screenRecordingActionTitle: screenRecordingActionTitle,
            screenRecordingSubtitle: screenRecordingSubtitle,
            showsScreenRecordingRestartFallback: screenRecording == .denied && hasPromptedScreenRecording,
            primaryTitle: primaryTitle,
            primaryEnabled: needsRestart || accessibilityTrusted,
            primaryAction: needsRestart ? .relaunch : .dismiss,
            showsConflictWarning: hasConflict
        )
    }

    static func shouldAutoRevealOnboarding(
        previousAccessibility: Bool,
        newAccessibility: Bool,
        previousScreenRecording: ScreenRecordingAccess,
        newScreenRecording: ScreenRecordingAccess
    ) -> Bool {
        if !previousAccessibility && newAccessibility {
            return true
        }
        if previousScreenRecording == .denied && newScreenRecording != .denied {
            return true
        }
        return false
    }

    static func shouldStartTaskbar(
        accessibilityTrusted: Bool,
        onboardingShowing: Bool,
        relaunchInProgress: Bool,
        alreadyStarted: Bool
    ) -> Bool {
        accessibilityTrusted && !onboardingShowing && !relaunchInProgress && !alreadyStarted
    }

    static func shouldPostPermissionsDidChange(
        relaunchInProgress: Bool,
        accessibilityTrusted: Bool
    ) -> Bool {
        !relaunchInProgress && accessibilityTrusted
    }

    static func reopenAction(
        suppressReopen: Bool,
        onboardingShowing: Bool,
        accessibilityTrusted: Bool
    ) -> ReopenAction {
        if suppressReopen { return .ignore }
        if onboardingShowing { return .revealOnboarding }
        if accessibilityTrusted { return .showSettings }
        return .showOnboarding
    }

    static func sessionAccess(
        trustedAtLaunch: Bool,
        preflight: Bool,
        tccListed: Bool,
        previouslyObserved: Bool
    ) -> (observed: Bool, access: ScreenRecordingAccess) {
        let observed = ScreenRecordingAccess.observedGrant(
            trustedAtLaunch: trustedAtLaunch,
            preflight: preflight,
            tccListed: tccListed,
            previouslyObserved: previouslyObserved
        )
        let access = ScreenRecordingAccess.resolve(
            trustedAtLaunch: trustedAtLaunch,
            preflight: preflight,
            tccListed: observed
        )
        return (observed, access)
    }
}
