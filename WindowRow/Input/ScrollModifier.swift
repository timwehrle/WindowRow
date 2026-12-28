import CoreGraphics

enum ScrollModifier: String, CaseIterable, Identifiable, Sendable {
    case option
    case control
    case command
    case controlOption = "ctrl+alt"
    case none

    var id: String { rawValue }

    var title: String {
        switch self {
        case .command: "Command (⌘)"
        case .control: "Control (⌃)"
        case .controlOption: "Control + Option (⌃⌥)"
        case .none: "Disabled"
        case .option: "Option (⌥)"
        }
    }

    var shortName: String {
        switch self {
        case .command: "Command"
        case .control: "Control"
        case .controlOption: "Control + Option"
        case .none: ""
        case .option: "Option"
        }
    }

    var flags: CGEventFlags? {
        switch self {
        case .command: .maskCommand
        case .control: .maskControl
        case .controlOption: [.maskControl, .maskAlternate]
        case .none: nil
        case .option: .maskAlternate
        }
    }
}
