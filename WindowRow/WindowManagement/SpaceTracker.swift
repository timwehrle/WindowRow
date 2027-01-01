import ColorSync
import CoreGraphics
import Foundation
import os

struct SpaceID: RawRepresentable, Hashable, Codable, Sendable {
    let rawValue: UInt64

    init(rawValue: UInt64) {
        self.rawValue = rawValue
    }

    init?(nonZero rawValue: UInt64) {
        guard rawValue != 0 else { return nil }

        self.rawValue = rawValue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        rawValue = try container.decode(UInt64.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

struct SpaceKey: Codable, Hashable, Sendable {
    let display: CGDirectDisplayID
    let space: SpaceID?

    init(display: CGDirectDisplayID, space: SpaceID?) {
        self.display = display
        self.space = space
    }

    enum CodingKeys: String, CodingKey {
        case display
        case space
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        display = try container.decode(CGDirectDisplayID.self, forKey: .display)
        space = try SpaceID(nonZero: container.decode(UInt64.self, forKey: .space))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(display, forKey: .display)
        try container.encode(space?.rawValue ?? 0, forKey: .space)
    }
}

struct SpaceInfo: Equatable, Sendable {
    let id: SpaceID
    let index: Int
    let count: Int
    var isFullscreen = false

    var label: String? {
        if isFullscreen { return "Full Screen" }

        return count > 1 ? "Desktop \(index) of \(count)" : nil
    }
}

struct DisplaySpaces: Equatable, Sendable {
    let active: [CGDirectDisplayID: SpaceInfo]
    let live: Set<SpaceID>

    private let memberships = OSAllocatedUnfairLock(initialState: [CGWindowID: Set<SpaceID>]())

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.active == rhs.active && lhs.live == rhs.live
    }

    static let empty = DisplaySpaces(active: [:], live: [])

    var fullscreenDisplays: Set<CGDirectDisplayID> {
        Set(active.compactMap { $0.value.isFullscreen ? $0.key : nil })
    }

    func key(for display: CGDirectDisplayID) -> SpaceKey {
        SpaceKey(display: display, space: active[display]?.id)
    }

    func isComplete(comparedTo previous: DisplaySpaces, displays: [CGDirectDisplayID]) -> Bool {
        displays.allSatisfy { display in
            guard let current = active[display] else { return previous.active[display] == nil }

            return live.contains(current.id)
        }
    }

    func belongsToActiveSpace(_ windowID: CGWindowID, on display: CGDirectDisplayID) -> Bool {
        membership(of: windowID, on: display) ?? true
    }

    func isDefinitelyOnActiveSpace(_ windowID: CGWindowID, on display: CGDirectDisplayID) -> Bool {
        membership(of: windowID, on: display) == true
    }

    private func membership(of windowID: CGWindowID, on display: CGDirectDisplayID) -> Bool? {
        guard let activeSpace = active[display]?.id else { return nil }

        if let cached = memberships.withLock({ $0[windowID] }) {
            return cached.contains(activeSpace)
        }
        let raw: CFArray? = copySpacesForWindow(windowID)
        guard let spaces = raw as? [NSNumber], !spaces.isEmpty else { return nil }

        let ids = Set(spaces.compactMap { SpaceID(nonZero: $0.uint64Value) })
        memberships.withLock { $0[windowID] = ids }
        return ids.contains(activeSpace)
    }

    /// nil means the scan must retry. An empty snapshot preserves the per-display
    /// fallback on systems without Space APIs.
    static func current(for displays: [CGDirectDisplayID]) -> DisplaySpaces? {
        let snapshot: CFArray? = copyManagedDisplaySpaces()
        guard let raw = snapshot as? [[String: Any]] else { return .empty }

        var entries: [String: [String: Any]] = [:]
        var live: Set<SpaceID> = []

        for entry in raw {
            if let identifier = entry["Display Identifier"] as? String {
                entries[identifier] = entry
            }

            if let spaces = entry["Spaces"] as? [[String: Any]] {
                for space in spaces {
                    if let id = spaceID(from: space) {
                        live.insert(id)
                    }
                }
            }
        }

        var active: [CGDirectDisplayID: SpaceInfo] = [:]
        for display in displays {
            let entry = displayEntry(uuid: displayUUID(for: display), entries: entries)
            guard let entry, let identifier = entry["Display Identifier"] as? String, let info = settledSpace(
                entry: entry,
                directID: SpaceID(nonZero: currentManagedSpace(identifier as CFString)),
                animating: managedDisplayIsAnimating(identifier as CFString)
            ) else { return nil }

            active[display] = info
        }

        return DisplaySpaces(active: active, live: live)
    }

    static func displayEntry(uuid: String?, entries: [String: [String: Any]]) -> [String: Any]? {
        if let uuid, let entry = entries[uuid] { return entry }
        return entries.count == 1 ? entries["Main"] : nil
    }

    static func settledSpace(entry: [String: Any], directID: SpaceID?, animating: Bool) -> SpaceInfo? {
        guard !animating, let spaces = entry["Spaces"] as? [[String: Any]] else { return nil }

        // The direct query and the inventory can straddle a switch. Even if both
        // IDs are live, committing now could put windows in the wrong strip.
        let snapshotID = (entry["Current Space"] as? [String: Any]).flatMap(spaceID(from:))
        guard let currentID = directID ?? snapshotID,
              snapshotID == nil || currentID == snapshotID,
              let current = spaces.first(where: { spaceID(from: $0) == currentID }) else { return nil }

        let desktopIDs = spaces.filter { ($0["type"] as? Int ?? 0) == 0 }.compactMap(spaceID(from:))
        let index = desktopIDs.firstIndex(of: currentID).map { $0 + 1 } ?? 1
        return SpaceInfo(
            id: currentID,
            index: index,
            count: max(desktopIDs.count, index),
            isFullscreen: current["type"] as? Int == 4
        )
    }

    private static func spaceID(from dict: [String: Any]) -> SpaceID? {
        if let value = dict["ManagedSpaceID"] as? NSNumber {
            return SpaceID(nonZero: value.uint64Value)
        }

        if let value = dict["id64"] as? NSNumber {
            return SpaceID(nonZero: value.uint64Value)
        }
        return nil
    }

    private static let identifiers = OSAllocatedUnfairLock(initialState: [CGDirectDisplayID: String]())

    static func invalidateIdentifiers() {
        identifiers.withLock { $0.removeAll() }
    }

    private static func displayUUID(for display: CGDirectDisplayID) -> String? {
        if let cached = identifiers.withLock({ $0[display] }) { return cached }
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else {
            return nil
        }

        let identifier = CFUUIDCreateString(nil, uuid) as String
        identifiers.withLock { $0[display] = identifier }
        return identifier
    }
}

/// A swipe can move the same windows through several frames before membership changes.
/// Compare geometry only for managed windows, ignoring panels and front-to-back order.
struct SpaceScan: Sendable {
    private let spaces: DisplaySpaces
    private let members: [SpaceKey: Set<CGWindowID>]
    private let frames: [CGWindowID: CGRect]
    private let screens: [CGDirectDisplayID: DisplayArea]
    private let frontmost: pid_t?
    private let focus: CGWindowID?
    private let awaitingFocus: Bool
    private let matches: Int

    init(
        displays: [CGDirectDisplayID],
        spaces: DisplaySpaces,
        groups: [CGDirectDisplayID: [CGWindowID]],
        frames: [CGWindowID: CGRect] = [:],
        screens: [CGDirectDisplayID: DisplayArea] = [:],
        frontmost: pid_t? = nil,
        focus: CGWindowID? = nil,
        previous: SpaceScan? = nil
    ) {
        self.spaces = spaces
        members = Dictionary(uniqueKeysWithValues: displays.map {
            (spaces.key(for: $0), Set(groups[$0] ?? []))
        })
        let managed = Set(groups.values.joined())
        self.frames = frames.filter { managed.contains($0.key) }
        self.screens = screens
        awaitingFocus = frontmost != nil && !managed.isEmpty && focus.map(managed.contains) != true
        self.frontmost = frontmost
        self.focus = focus

        if let previous, previous.spaces == spaces, previous.members == members,
           previous.frames == self.frames,
           previous.screens == screens, previous.frontmost == frontmost, previous.focus == focus
        {
            matches = previous.matches + 1
        } else {
            matches = 1
        }
    }

    func needsConfirmation(
        committed: DisplaySpaces,
        strips: [SpaceKey: Strip],
        switching: Bool,
        stillAssigned: (CGWindowID, CGDirectDisplayID) -> Bool
    ) -> Bool {
        // Mission Control can add or remove a desktop without changing the active ID.
        if switching || spaces != committed {
            if matches < 2 { return true }

            // AX may still point at an outgoing window. Give it two more samples,
            // but allow a desktop or floating window to legitimately hold focus.
            if matches < 4, awaitingFocus { return true }
        }

        return members.contains { key, ids in
            // During a swipe even windows missing from the on-screen list can
            // still belong to this Space. Allow extra samples for those windows,
            // but don't indefinitely block a hidden or newly ineligible window.
            strips[key]?.order.contains { id in
                guard !ids.contains(id) else { return false }

                return matches < 2 || (matches < 5 && stillAssigned(id, key.display))
            } == true
        }
    }
}

struct StripPresentation: Equatable, Sendable {
    let key: SpaceKey
    let space: SpaceInfo?
    private let pids: [pid_t?]
    private let index: Int?

    init(display: CGDirectDisplayID, spaces: DisplaySpaces, strip: Strip?, owners: [CGWindowID: pid_t]) {
        key = spaces.key(for: display)
        space = spaces.active[display]
        let order = strip?.order ?? []
        pids = order.map { owners[$0] }
        index = strip?.focus.flatMap { order.firstIndex(of: $0) }
    }

    func row(bundle: (pid_t) -> String?) -> IconRow {
        let apps = pids.map { $0.flatMap(bundle) }
        guard let index, apps.indices.contains(index), apps[index] != nil else {
            return IconRow(apps: [], focused: 0)
        }

        return IconRow(apps: apps.compactMap(\.self), focused: apps[..<index].compactMap(\.self).count)
    }
}
