import ApplicationServices
import Foundation
import QuartzCore

/// Desktop retains the last validated AX membership, including floating windows.
/// WindowServer still supplies fresh geometry and ownership on every update.
struct WindowDiscovery {
    let signature: Desktop.IdleSignature
    let focus: FocusSample
    private var processes: [pid_t: Desktop.Scan] = [:]

    init(signature: Desktop.IdleSignature, scan: Desktop.Scan) {
        self.signature = signature
        focus = scan.focus
        for (display, ids) in scan.groups {
            for id in ids {
                guard let owner = signature.owners[id] else { continue }

                processes[owner, default: Desktop.Scan()].groups[display, default: []].append(id)
                processes[owner]?.windows[id] = scan.windows[id]
            }
        }
        for id in scan.minimized {
            guard let owner = signature.owners[id] else { continue }

            processes[owner, default: Desktop.Scan()].minimized.insert(id)
        }
        for pid in scan.enhancedApplications {
            processes[pid, default: Desktop.Scan()].enhancedApplications.insert(pid)
        }
    }

    /// Returns the subset of PIDs that need a fresh AX scan, or nil to force a full scan.
    func refreshPIDs(for current: Desktop.IdleSignature, reason: ScanReason) -> Set<pid_t>? {
        guard signature.spaces == current.spaces, signature.screens == current.screens,
              signature.settings == current.settings, signature.voiceOverEnabled == current.voiceOverEnabled
        else { return nil }

        var refresh: Set<pid_t> = []
        switch reason {
        case let .created(pid):
            refresh.insert(pid)
        case let .recheck(pid):
            // Once all visible windows are accounted for, a follow-up only
            // needs fresh geometry. Retry missing AX entries even at rest.
            if current.owners.contains(where: { $0.value == pid && processes[pid]?.windows[$0.key] == nil }) {
                refresh.insert(pid)
            }
        case .focusChanged, .inventoryChanged:
            break
        case .poll, .spaceChanged, .toggleFloating, .windowsChanged:
            return nil
        }

        if let frontmost = current.frontmost, frontmost != signature.frontmost || reason == .focusChanged {
            refresh.insert(frontmost)
        }

        for (id, owner) in signature.owners
            where current.owners[id] != owner || current.bounds[id] != signature.bounds[id]
        {
            refresh.insert(owner)
        }
        for (id, owner) in current.owners where signature.owners[id] != owner {
            refresh.insert(owner)
        }
        return refresh
    }

    func newWindows(in scan: Desktop.Scan, owners: [CGWindowID: pid_t], spaces: DisplaySpaces) -> Set<CGWindowID> {
        guard spaces == signature.spaces else { return [] }

        return Set(scan.windows.keys.filter { id in
            guard let owner = owners[id] else { return false }

            return processes[owner]?.windows[id] == nil
        })
    }

    func retained(for pid: pid_t) -> Desktop.Scan {
        processes[pid] ?? Desktop.Scan()
    }

    func retainedFocus(frontmost: pid_t?, visible: [CGWindowID: pid_t]) -> FocusSample {
        guard let frontmost, frontmost == signature.frontmost else { return .unavailable }

        switch focus {
        case .unavailable:
            return .unavailable
        case let .observed(id):
            guard let id else { return .observed(nil) }

            return visible[id] == frontmost ? .observed(id) : .unavailable
        }
    }
}

extension WindowManager {
    func windowCreated(pid: pid_t?) {
        guard state == .running else { return }

        refreshIfIdle(reason: pid.map(ScanReason.created) ?? .windowsChanged)
        // The AX notification can precede WindowServer visibility. One short
        // retry catches delayed windows; settlement handles the 350ms mark.
        let key = pid ?? 0
        creationRetries[key]?.cancel()
        creationRetries[key] = Task { [weak self] in
            defer { self?.creationRetries.removeValue(forKey: key) }
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            self?.refreshIfIdle(reason: pid.map(ScanReason.recheck) ?? .inventoryChanged)
        }
    }

    func scheduleSettlement(_ deadline: TimeInterval?) {
        settlement?.cancel()

        guard let deadline else {
            settlement = nil
            return
        }

        settlement = Task { [weak self] in
            let delay = max(0, deadline - CACurrentMediaTime())
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.checkInventory()
        }
    }

    func syncObservers(for snapshot: Desktop.Snapshot) {
        guard refresh == nil, !snapshot.observedPIDs.isEmpty || !snapshot.observedWindows.isEmpty else { return }

        let pids = snapshot.observedPIDs
        let windows = snapshot.observedWindows
        let alive = snapshot.existingWindows
        Task { [observer] in
            await observer.observeAll(pids)
            await observer.syncWindows(windows, alive: alive)
        }
    }

    func desktopChanged() {
        guard state == .running else { return }

        DisplaySpaces.invalidateIdentifiers()
        areas.removeAll()

        if transition != .missionControl {
            beginTransition(.space, immediate: false)
            scheduleDesktopChangeSettle()
        }
    }

    func scheduleDesktopChangeSettle() {
        desktopChangeSettle?.cancel()
        // Clamshell wake and monitor hotplug emit transient bounds/Spaces for ~300ms.
        desktopChangeSettle = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            guard let self, !Task.isCancelled, transition == .space else { return }

            desktopChangeSettle = nil
            update(reason: .spaceChanged)
        }
    }

    func cancelDiscoveryTasks() {
        settlement?.cancel()
        settlement = nil
        desktopChangeSettle?.cancel()
        desktopChangeSettle = nil
        for task in creationRetries.values {
            task.cancel()
        }
        creationRetries.removeAll()
    }
}
