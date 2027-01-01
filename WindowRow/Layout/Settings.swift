import Foundation

struct Settings: Equatable, Sendable {
    struct Focus: Equatable, Sendable {
        enum Style: String, CaseIterable, Sendable { case native, border }

        struct RGB: Equatable, Sendable {
            let red: UInt8
            let green: UInt8
            let blue: UInt8

            var hex: String { String(format: "#%02X%02X%02X", red, green, blue) }
        }

        var style = Style.border
        var color: RGB?
        var width = 2.0
        var radius: Double?
        var opacity = 0.75
        var duration = 120
    }

    struct Shortcuts: Equatable, Sendable {
        private var bindings: [ShortcutAction: Shortcut]

        init() {
            var defaults: [ShortcutAction: Shortcut] = [:]
            for action in ShortcutAction.allCases {
                if let shortcut = action.defaultShortcut {
                    defaults[action] = shortcut
                }
            }
            bindings = defaults
        }

        subscript(action: ShortcutAction) -> Shortcut? {
            get { bindings[action] }
            set { bindings[action] = newValue }
        }

        var whilePaused: Shortcuts? {
            guard let shortcut = self[.togglePause] else { return nil }

            var result = self
            result.bindings = [.togglePause: shortcut]
            return result
        }

        var hasDuplicates: Bool {
            Set(bindings.values).count != bindings.count
        }

        var lookupTable: [Shortcut: ShortcutAction] {
            var table: [Shortcut: ShortcutAction] = [:]
            table.reserveCapacity(bindings.count)
            for (action, shortcut) in bindings {
                table[shortcut] = action
            }
            return table
        }

        func conflictingAction(for shortcut: Shortcut, excluding action: ShortcutAction) -> ShortcutAction? {
            bindings.first { $0.key != action && $0.value == shortcut }?.key
        }

        mutating func preserveExistingKeys(seen: Set<String>) {
            if !seen.contains("shortcuts.toggle_floating"), let shortcut = self[.toggleFloating],
               conflictingAction(for: shortcut, excluding: .toggleFloating) != nil
            {
                self[.toggleFloating] = nil
            }

            let navigation = [self[.previousWindow], self[.nextWindow]]

            if !seen.contains("shortcuts.increase_width"), navigation.contains(self[.increaseWidth]) {
                self[.increaseWidth] = nil
            }

            if !seen.contains("shortcuts.decrease_width"), navigation.contains(self[.decreaseWidth]) {
                self[.decreaseWidth] = nil
            }
        }
    }

    enum ColumnWidth: Codable, Hashable, Sendable {
        case fixed(Int)
        case preset(Int)

        func points(viewport: Int, gap: Int) -> Int {
            switch self {
            case let .fixed(points): return points
            case let .preset(percent):
                // Include one trailing gap so complementary fractions tile exactly.
                let span = viewport + gap
                let points = switch percent {
                case 33: span / 3
                case 66: span - span / 3
                default: span * percent / 100
                }
                return max(64, points - gap)
            }
        }
    }

    enum FocusCentering: String, Sendable {
        case never
        case onOverflow = "on-overflow"
        case always
    }

    enum ApplicationRule: String, Codable, Sendable {
        case float
        case tile
    }

    var applications: [String: ApplicationRule] = [:]
    var focus = Focus()
    var shortcuts = Shortcuts()
    var rememberLayout = true
    var restoreOnQuit = true
    var interval = 500
    var padding = 12
    var gap = 12
    var columnWidth = ColumnWidth.preset(50)
    var preferredWidths = [33, 50, 66, 100]
    var fillSingleWindow = false
    var focusCentering = FocusCentering.never
    var freeScrolling = false
    var scrollModifier = ScrollModifier.option

    func changesLayout(from previous: Settings) -> Bool {
        padding != previous.padding
            || applications != previous.applications
            || gap != previous.gap
            || columnWidth != previous.columnWidth
            || preferredWidths != previous.preferredWidths
            || fillSingleWindow != previous.fillSingleWindow
            || focusCentering != previous.focusCentering
            || freeScrolling != previous.freeScrolling
    }

    static func validBundleID(_ id: String) -> Bool {
        !id.isEmpty && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || ".-_".contains($0)) }
    }

    static func parseWidths(_ text: String) -> [Int]? {
        var widths: [Int] = []
        for part in text.split(separator: ",", omittingEmptySubsequences: false) {
            guard let percent = Int(part.trimmingCharacters(in: .whitespaces)),
                  (1 ... 100).contains(percent), !widths.contains(percent) else { return nil }

            widths.append(percent)
        }
        return widths.sorted()
    }
}
