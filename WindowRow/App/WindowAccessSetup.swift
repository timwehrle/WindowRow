import AppKit
import ApplicationServices

enum WindowAccessSetup {
    case accessibility
    case deviceControl
    case protectionOverride

    static let current = Self(version: ProcessInfo.processInfo.operatingSystemVersion)

    init(version: OperatingSystemVersion) {
        switch (version.majorVersion, version.minorVersion) {
        case (..<27, _): self = .accessibility
        case (27, ..<3): self = .deviceControl
        default: self = .protectionOverride
        }
    }

    var pane: String {
        switch self {
        case .accessibility: "Accessibility"
        case .deviceControl: "Device Control and Data Access"
        case .protectionOverride: "System & App Protection Override"
        }
    }

    /// macOS keeps the original pane identifier across both renames.
    static let settingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")

    @MainActor
    static func copyAppPath(to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(Bundle.main.bundlePath, forType: .string)
    }
}
