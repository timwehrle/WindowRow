import Carbon.HIToolbox
import CoreGraphics

enum ShortcutAction: String, CaseIterable, Identifiable, Hashable, Sendable {
    case previousWindow = "previous_window"
    case nextWindow = "next_window"
    case firstWindow = "first_window"
    case lastWindow = "last_window"
    case moveWindowLeft = "move_window_left"
    case moveWindowRight = "move_window_right"
    case increaseWidth = "increase_width"
    case decreaseWidth = "decrease_width"
    case toggleFloating = "toggle_floating"
    case toggleFullWidth = "toggle_full_width"
    case centerWindow = "center_window"
    case togglePause = "toggle_pause"

    enum Category: String, CaseIterable, Identifiable, Sendable {
        case navigation = "Navigation"
        case reorder = "Reorder"
        case width = "Width & Alignment"
        case app = "App"

        var id: String { rawValue }

        var actions: [ShortcutAction] {
            ShortcutAction.allCases.filter { $0.category == self }
        }
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .centerWindow: "Center window"
        case .decreaseWidth: "Decrease width"
        case .firstWindow: "First window"
        case .increaseWidth: "Increase width"
        case .lastWindow: "Last window"
        case .moveWindowLeft: "Move window left"
        case .moveWindowRight: "Move window right"
        case .nextWindow: "Next window"
        case .previousWindow: "Previous window"
        case .toggleFloating: "Toggle floating"
        case .toggleFullWidth: "Toggle full width"
        case .togglePause: "Pause or resume"
        }
    }

    var category: Category {
        switch self {
        case .firstWindow, .lastWindow, .nextWindow, .previousWindow:
            .navigation
        case .moveWindowLeft, .moveWindowRight:
            .reorder
        case .centerWindow, .decreaseWidth, .increaseWidth, .toggleFloating, .toggleFullWidth:
            .width
        case .togglePause:
            .app
        }
    }

    var defaultShortcut: Shortcut? {
        switch self {
        case .previousWindow:
            Shortcut(keyCode: kVK_LeftArrow, modifiers: [.maskControl, .maskAlternate])
        case .nextWindow:
            Shortcut(keyCode: kVK_RightArrow, modifiers: [.maskControl, .maskAlternate])
        case .increaseWidth:
            Shortcut(keyCode: kVK_ANSI_Period, modifiers: .maskAlternate)
        case .decreaseWidth:
            Shortcut(keyCode: kVK_ANSI_Comma, modifiers: .maskAlternate)
        case .toggleFloating:
            Shortcut(keyCode: kVK_ANSI_F, modifiers: .maskAlternate)
        default:
            nil
        }
    }

    var windowAction: WindowAction {
        switch self {
        case .centerWindow: .center
        case .decreaseWidth: .decreaseWidth
        case .firstWindow: .focusEdge(.first)
        case .increaseWidth: .increaseWidth
        case .lastWindow: .focusEdge(.last)
        case .moveWindowLeft: .move(-1)
        case .moveWindowRight: .move(1)
        case .nextWindow: .focus(1)
        case .previousWindow: .focus(-1)
        case .toggleFloating: .toggleFloating
        case .toggleFullWidth: .toggleFullWidth
        case .togglePause: .togglePause
        }
    }
}
