import CoreGraphics
import Foundation

typealias CGSConnectionID = Int32
typealias CGSSpaceID = UInt64

/// What the window server records about a window, independent of Accessibility.
nonisolated struct WindowServerTraits: Equatable, Sendable {
    var parentID: CGWindowID
    var tags: UInt64
}

nonisolated protocol SpacesProviding: AnyObject, Sendable {
    func currentSpace(forDisplay displayID: CGDirectDisplayID) -> UInt64?
    func isFullscreenSpace(_ space: UInt64) -> Bool
    func spaces(forWindowIDs ids: [CGWindowID]) -> [CGWindowID: [UInt64]]
    func isWindowOrderedIn(_ id: CGWindowID) -> Bool?
    /// Ids the window server does not return are absent. Nil when SkyLight
    /// does not export the window query.
    func windowServerTraits(forWindowIDs ids: [CGWindowID]) -> [CGWindowID: WindowServerTraits]?
    func displaySpaceState(displayIDs: [CGDirectDisplayID]) -> (
        current: [CGDirectDisplayID: UInt64],
        fullscreen: Set<CGDirectDisplayID>
    )
}

nonisolated final class CGSBridge: SpacesProviding, Sendable {
    static let shared = CGSBridge()

    private typealias MainConnectionProc = @convention(c) () -> CGSConnectionID
    private typealias CopyManagedDisplaySpacesProc = @convention(c) (CGSConnectionID) -> Unmanaged<CFArray>?
    private typealias CopySpacesForWindowsProc = @convention(c) (CGSConnectionID, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias ManagedDisplayGetCurrentSpaceProc = @convention(c) (CGSConnectionID, CFString) -> CGSSpaceID
    private typealias SpaceGetTypeProc = @convention(c) (CGSConnectionID, CGSSpaceID) -> Int32
    private typealias SetCurrentSpaceProc = @convention(c) (CGSConnectionID, CFString, CGSSpaceID) -> Void
    private typealias WindowIsOrderedInProc = @convention(c) (CGSConnectionID, CGWindowID, UnsafeMutablePointer<UInt8>) -> Int32
    private typealias WindowQueryWindowsProc = @convention(c) (CGSConnectionID, CFArray, UInt32) -> Unmanaged<CFTypeRef>?
    private typealias WindowQueryResultCopyWindowsProc = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?
    private typealias WindowIteratorAdvanceProc = @convention(c) (CFTypeRef) -> Bool
    private typealias WindowIteratorIDProc = @convention(c) (CFTypeRef) -> UInt32
    private typealias WindowIteratorTagsProc = @convention(c) (CFTypeRef) -> UInt64

    private let mainConnection: MainConnectionProc?
    private let copyManagedDisplaySpaces: CopyManagedDisplaySpacesProc?
    private let copySpacesForWindows: CopySpacesForWindowsProc?
    private let managedDisplayGetCurrentSpace: ManagedDisplayGetCurrentSpaceProc?
    private let spaceGetType: SpaceGetTypeProc?
    private let setCurrentSpaceProc: SetCurrentSpaceProc?
    private let windowIsOrderedInProc: WindowIsOrderedInProc?
    private let windowQuery: (
        query: WindowQueryWindowsProc,
        copyWindows: WindowQueryResultCopyWindowsProc,
        advance: WindowIteratorAdvanceProc,
        windowID: WindowIteratorIDProc,
        parentID: WindowIteratorIDProc,
        tags: WindowIteratorTagsProc
    )?
    private let connection: CGSConnectionID

    private static let allSpacesSelector: Int32 = 7
    private static let fullscreenSpaceType: Int32 = 4

    init() {
        let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        func load<T>(_ name: String, as type: T.Type) -> T? {
            guard let handle, let symbol = dlsym(handle, name) else { return nil }
            return unsafeBitCast(symbol, to: T.self)
        }
        mainConnection = load("CGSMainConnectionID", as: MainConnectionProc.self)
            ?? load("SLSMainConnectionID", as: MainConnectionProc.self)
        copyManagedDisplaySpaces = load("CGSCopyManagedDisplaySpaces", as: CopyManagedDisplaySpacesProc.self)
            ?? load("SLSCopyManagedDisplaySpaces", as: CopyManagedDisplaySpacesProc.self)
        copySpacesForWindows = load("CGSCopySpacesForWindows", as: CopySpacesForWindowsProc.self)
            ?? load("SLSCopySpacesForWindows", as: CopySpacesForWindowsProc.self)
        managedDisplayGetCurrentSpace = load("CGSManagedDisplayGetCurrentSpace", as: ManagedDisplayGetCurrentSpaceProc.self)
            ?? load("SLSManagedDisplayGetCurrentSpace", as: ManagedDisplayGetCurrentSpaceProc.self)
        spaceGetType = load("CGSSpaceGetType", as: SpaceGetTypeProc.self)
            ?? load("SLSSpaceGetType", as: SpaceGetTypeProc.self)
        setCurrentSpaceProc = load("SLSManagedDisplaySetCurrentSpace", as: SetCurrentSpaceProc.self)
            ?? load("CGSManagedDisplaySetCurrentSpace", as: SetCurrentSpaceProc.self)
        windowIsOrderedInProc = load("SLSWindowIsOrderedIn", as: WindowIsOrderedInProc.self)
            ?? load("CGSWindowIsOrderedIn", as: WindowIsOrderedInProc.self)
        if let query = load("SLSWindowQueryWindows", as: WindowQueryWindowsProc.self),
           let copyWindows = load("SLSWindowQueryResultCopyWindows", as: WindowQueryResultCopyWindowsProc.self),
           let advance = load("SLSWindowIteratorAdvance", as: WindowIteratorAdvanceProc.self),
           let windowID = load("SLSWindowIteratorGetWindowID", as: WindowIteratorIDProc.self),
           let parentID = load("SLSWindowIteratorGetParentID", as: WindowIteratorIDProc.self),
           let tags = load("SLSWindowIteratorGetTags", as: WindowIteratorTagsProc.self) {
            windowQuery = (query, copyWindows, advance, windowID, parentID, tags)
        } else {
            windowQuery = nil
        }
        connection = mainConnection?() ?? 0
    }

    func currentSpace(forDisplay displayID: CGDirectDisplayID) -> UInt64? {
        if let parsed = managedSpaces(), let match = parsed.first(where: { $0.displayID == displayID }) {
            return match.currentSpace
        }
        if let uuid = displayUUIDString(displayID), let proc = managedDisplayGetCurrentSpace {
            let space = proc(connection, uuid as CFString)
            return space == 0 ? nil : UInt64(space)
        }
        return nil
    }

    func isFullscreenSpace(_ space: UInt64) -> Bool {
        if let parsed = managedSpaces() {
            for display in parsed {
                if display.currentSpace == space {
                    return display.currentType == Self.fullscreenSpaceType
                }
                if let type = display.spaceTypes[space] {
                    return type == Self.fullscreenSpaceType
                }
            }
        }
        if let proc = spaceGetType {
            return proc(connection, CGSSpaceID(space)) == Self.fullscreenSpaceType
        }
        return false
    }

    func displaySpaceState(displayIDs: [CGDirectDisplayID]) -> (
        current: [CGDirectDisplayID: UInt64],
        fullscreen: Set<CGDirectDisplayID>
    ) {
        var current: [CGDirectDisplayID: UInt64] = [:]
        var fullscreen: Set<CGDirectDisplayID> = []
        if let parsed = managedSpaces() {
            for displayID in displayIDs {
                guard let match = parsed.first(where: { $0.displayID == displayID }) else { continue }
                current[displayID] = match.currentSpace
                let type = match.spaceTypes[match.currentSpace] ?? match.currentType
                if type == Self.fullscreenSpaceType {
                    fullscreen.insert(displayID)
                }
            }
            return (current, fullscreen)
        }
        for displayID in displayIDs {
            if let space = currentSpace(forDisplay: displayID) {
                current[displayID] = space
                if isFullscreenSpace(space) {
                    fullscreen.insert(displayID)
                }
            }
        }
        return (current, fullscreen)
    }

    func onScreenFrontToBackIDs(ownerPIDs: Set<pid_t>) -> [(id: CGWindowID, pid: pid_t)] {
        guard !ownerPIDs.isEmpty else { return [] }
        let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        var result: [(id: CGWindowID, pid: pid_t)] = []
        for info in list {
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.int32Value ?? 0
            guard layer == 0 else { continue }
            guard let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value else { continue }
            let pid = pid_t((info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0)
            if ownerPIDs.contains(pid) {
                result.append((id, pid))
            }
        }
        return result
    }

    func spaces(forWindowIDs ids: [CGWindowID]) -> [CGWindowID: [UInt64]] {
        var result: [CGWindowID: [UInt64]] = [:]
        guard let proc = copySpacesForWindows else { return result }
        for id in ids {
            var number = Int32(id)
            guard let cfNumber = CFNumberCreate(kCFAllocatorDefault, .sInt32Type, &number) else { continue }
            let array = [cfNumber] as CFArray
            guard let spaces = proc(connection, Self.allSpacesSelector, array)?.takeRetainedValue() as? [NSNumber] else {
                continue
            }
            result[id] = spaces.map(\.uint64Value)
        }
        return result
    }

    /// Ordered-in windows can belong to an inactive Space. Closed windows retained
    /// by a running app are ordered out, even if they still have a title and Space.
    func isWindowOrderedIn(_ id: CGWindowID) -> Bool? {
        guard let proc = windowIsOrderedInProc else { return nil }
        var orderedIn: UInt8 = 0
        guard proc(connection, id, &orderedIn) == 0 else { return nil }
        return orderedIn != 0
    }

    func windowServerTraits(forWindowIDs ids: [CGWindowID]) -> [CGWindowID: WindowServerTraits]? {
        guard let windowQuery else { return nil }
        guard !ids.isEmpty else { return [:] }
        let numbers = ids.map { NSNumber(value: $0) } as CFArray
        guard let query = windowQuery.query(connection, numbers, UInt32(ids.count))?.takeRetainedValue(),
              let iterator = windowQuery.copyWindows(query)?.takeRetainedValue() else {
            return nil
        }
        var result: [CGWindowID: WindowServerTraits] = [:]
        while windowQuery.advance(iterator) {
            result[windowQuery.windowID(iterator)] = WindowServerTraits(
                parentID: windowQuery.parentID(iterator),
                tags: windowQuery.tags(iterator)
            )
        }
        return result
    }

    func spaceState(forWindow spaces: [UInt64]) -> WindowSpaceState {
        WindowSpaceState(
            windowSpaces: spaces,
            visibleSpaces: Set(managedSpaces()?.map(\.currentSpace) ?? [])
        )
    }

    /// Makes `space` the visible Space on the display that owns it.
    /// Already-visible Spaces count as success so the caller can still raise the window.
    func switchToSpace(_ space: UInt64) -> Bool {
        guard space != 0, let proc = setCurrentSpaceProc else { return false }
        guard let parsed = managedSpaces() else { return false }
        guard let display = parsed.first(where: {
            $0.currentSpace == space || $0.spaceTypes.keys.contains(space)
        }), !display.uuid.isEmpty else { return false }
        if display.currentSpace == space { return true }
        proc(connection, display.uuid as CFString, CGSSpaceID(space))
        return true
    }

    private struct DisplaySpaces {
        var displayID: CGDirectDisplayID
        var uuid: String
        var currentSpace: UInt64
        var currentType: Int32
        var spaceTypes: [UInt64: Int32]
    }

    private func managedSpaces() -> [DisplaySpaces]? {
        guard let proc = copyManagedDisplaySpaces,
              let raw = proc(connection)?.takeRetainedValue() as? [[String: Any]] else {
            return nil
        }
        let displayIDByUUID = activeDisplayIDsByUUID()
        var displays: [DisplaySpaces] = []
        displays.reserveCapacity(raw.count)
        for entry in raw {
            let uuid = (entry["Display Identifier"] as? String) ?? ""
            let displayID = displayIDByUUID[uuid.lowercased()] ?? 0
            let current = entry["Current Space"] as? [String: Any]
            let currentID = spaceID(from: current?["ManagedSpaceID"] ?? current?["id64"])
            let currentType = (current?["type"] as? NSNumber)?.int32Value ?? 0
            var types: [UInt64: Int32] = [:]
            if let spaces = entry["Spaces"] as? [[String: Any]] {
                for space in spaces {
                    let id = spaceID(from: space["ManagedSpaceID"] ?? space["id64"])
                    let type = (space["type"] as? NSNumber)?.int32Value ?? 0
                    types[id] = type
                }
            }
            displays.append(DisplaySpaces(
                displayID: displayID,
                uuid: uuid,
                currentSpace: currentID,
                currentType: currentType,
                spaceTypes: types
            ))
        }
        return displays
    }

    private func spaceID(from value: Any?) -> UInt64 {
        if let number = value as? NSNumber { return number.uint64Value }
        if let int = value as? UInt64 { return int }
        return 0
    }

    private func displayUUIDString(_ displayID: CGDirectDisplayID) -> String? {
        guard let uuid = DisplayUUID.uuid(for: displayID) else { return nil }
        return CFUUIDCreateString(kCFAllocatorDefault, uuid) as String
    }

    private func activeDisplayIDsByUUID() -> [String: CGDirectDisplayID] {
        var displayCount: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &displayCount)
        guard displayCount > 0 else { return [:] }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        CGGetActiveDisplayList(displayCount, &displays, &displayCount)
        var map: [String: CGDirectDisplayID] = [:]
        map.reserveCapacity(Int(displayCount))
        for display in displays.prefix(Int(displayCount)) {
            if let uuid = displayUUIDString(display) {
                map[uuid.lowercased()] = display
            }
        }
        return map
    }
}

private nonisolated enum DisplayUUID {
    private typealias Proc = @convention(c) (CGDirectDisplayID) -> Unmanaged<CFUUID>?
    /// SkyLight first: macOS 26 exports `CGDisplayCreateUUIDFromDisplayID` from
    /// SkyLight only. A nil lookup leaves every managed display at id 0, so
    /// `currentSpaces` stays empty and windows on other Spaces are discarded.
    private static let proc: Proc? = {
        let libraries = [
            "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
            "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",
        ]
        for path in libraries {
            guard let handle = dlopen(path, RTLD_LAZY),
                  let symbol = dlsym(handle, "CGDisplayCreateUUIDFromDisplayID") else { continue }
            return unsafeBitCast(symbol, to: Proc.self)
        }
        return nil
    }()

    static func uuid(for displayID: CGDirectDisplayID) -> CFUUID? {
        proc?(displayID)?.takeRetainedValue()
    }
}
