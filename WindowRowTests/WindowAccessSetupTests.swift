import AppKit
import Testing
@testable import WindowRow

@Test func `setup follows both permission pane changes and retains the new flow on later systems`() {
    func setup(_ major: Int, _ minor: Int) -> WindowAccessSetup {
        WindowAccessSetup(version: .init(majorVersion: major, minorVersion: minor, patchVersion: 1))
    }

    #expect(setup(15, 0) == .accessibility)
    #expect(setup(26, 5) == .accessibility)
    #expect(setup(27, 0) == .deviceControl)
    #expect(setup(27, 2) == .deviceControl)
    #expect(setup(27, 3) == .protectionOverride)
    #expect(setup(28, 0) == .protectionOverride)
}

@MainActor
@Test func `copy path uses the running bundle and replaces stale pasteboard content`() {
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    pasteboard.setString("/Applications/Old Copy.app", forType: .string)
    #expect(WindowAccessSetup.copyAppPath(to: pasteboard))
    #expect(pasteboard.string(forType: .string) == Bundle.main.bundleURL.path)
}
