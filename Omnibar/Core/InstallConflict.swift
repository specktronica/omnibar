import AppKit
import Foundation
import Security

/// Detects another Omnibar.app whose code-signing requirement differs from this
/// process. System Settings binds Accessibility and Screen Recording grants to
/// the copy Launch Services resolves for the bundle ID, not necessarily the
/// running binary.
enum InstallConflict {
    nonisolated static func designatedRequirement(at url: URL) -> String? {
        var staticCode: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode)
        guard createStatus == errSecSuccess, let staticCode else { return nil }
        var requirement: SecRequirement?
        let requirementStatus = SecCodeCopyDesignatedRequirement(staticCode, [], &requirement)
        guard requirementStatus == errSecSuccess, let requirement else { return nil }
        var requirementString: CFString?
        let stringStatus = SecRequirementCopyString(requirement, [], &requirementString)
        guard stringStatus == errSecSuccess, let requirementString else { return nil }
        return requirementString as String
    }

    /// Returns `preferredURL` when it is a different copy with a different
    /// designated requirement. Same-path URLs and same-requirement copies
    /// (two Developer ID builds, App Translocation) are not a conflict.
    nonisolated static func resolve(
        ourURL: URL,
        preferredURL: URL?,
        ourRequirement: String?,
        theirRequirement: String?
    ) -> URL? {
        guard let preferredURL else { return nil }
        return resolve(
            ourURL: ourURL,
            candidates: [preferredURL],
            ourRequirement: ourRequirement,
            requirementFor: { _ in theirRequirement }
        )
    }

    /// Returns the first registered copy at a different canonical path whose
    /// designated requirement differs from `ourRequirement`. Checking all
    /// Launch Services copies (preferred first) catches differently-signed
    /// builds such as a Debug/Development test host that can hold a stale TCC
    /// grant even when Launch Services prefers our copy.
    nonisolated static func resolve(
        ourURL: URL,
        candidates: [URL],
        ourRequirement: String?,
        requirementFor: (URL) -> String?
    ) -> URL? {
        guard let ourRequirement else { return nil }
        let ours = canonicalPath(ourURL)
        var seen: Set<String> = [ours]
        for candidate in candidates {
            let theirs = canonicalPath(candidate)
            guard seen.insert(theirs).inserted else { continue }
            guard let theirRequirement = requirementFor(candidate) else { continue }
            if theirRequirement != ourRequirement {
                return candidate
            }
        }
        return nil
    }

    nonisolated private static func canonicalPath(_ url: URL) -> String {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        if path.count > 1, path.hasSuffix("/") {
            return String(path.dropLast())
        }
        return path
    }

    static func detect() -> URL? {
        let ourURL = Bundle.main.bundleURL
        let bundleID = Bundle.main.bundleIdentifier ?? "io.specktronica.omnibar"
        let preferredURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        let registeredURLs = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID)
        return detect(ourURL: ourURL, preferredURL: preferredURL, registeredURLs: registeredURLs)
    }

    nonisolated static func detect(
        ourURL: URL,
        preferredURL: URL?,
        registeredURLs: [URL] = []
    ) -> URL? {
        var candidates: [URL] = []
        if let preferredURL {
            candidates.append(preferredURL)
        }
        candidates.append(contentsOf: registeredURLs)
        return resolve(
            ourURL: ourURL,
            candidates: candidates,
            ourRequirement: designatedRequirement(at: ourURL),
            requirementFor: designatedRequirement(at:)
        )
    }
}
