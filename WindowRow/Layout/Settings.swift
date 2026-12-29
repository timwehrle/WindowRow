import Carbon.HIToolbox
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

        var previousWindow: Shortcut? {
            get { bindings[.previousWindow] }
            set { bindings[.previousWindow] = newValue }
        }

        var nextWindow: Shortcut? {
            get { bindings[.nextWindow] }
            set { bindings[.nextWindow] = newValue }
        }

        var increaseWidth: Shortcut? {
            get { bindings[.increaseWidth] }
            set { bindings[.increaseWidth] = newValue }
        }

        var decreaseWidth: Shortcut? {
            get { bindings[.decreaseWidth] }
            set { bindings[.decreaseWidth] = newValue }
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

            let navigation = [previousWindow, nextWindow]

            if !seen.contains("shortcuts.increase_width"), navigation.contains(increaseWidth) {
                increaseWidth = nil
            }

            if !seen.contains("shortcuts.decrease_width"), navigation.contains(decreaseWidth) {
                decreaseWidth = nil
            }
        }
    }

    enum ApplicationRule: String, Sendable {
        case float
        case tile
    }

    var applications: [String: ApplicationRule] = [:]
    var focus = Focus()
    var shortcuts = Shortcuts()
    var interval = 500
    var padding = 12
    var gap = 12
    var columnWidth: Int?
    var preferredWidths = [33, 50, 66, 100]
    var fillSingleWindow = false
    var freeScrolling = false
    var scrollModifier = ScrollModifier.option

    func changesLayout(from previous: Settings) -> Bool {
        padding != previous.padding
            || applications != previous.applications
            || gap != previous.gap
            || columnWidth != previous.columnWidth
            || preferredWidths != previous.preferredWidths
            || fillSingleWindow != previous.fillSingleWindow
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

    static var fileURL: URL {
        let path = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
        let base =
            path.flatMap { $0.hasPrefix("/") ? URL(filePath: $0) : nil }
                ?? URL.homeDirectory.appending(path: ".config")
        return base.appending(path: "windowrow/config.toml")
    }

    @concurrent
    static func load() async throws -> Settings {
        let file = fileURL

        do {
            return try parse(String(contentsOf: file, encoding: .utf8))
        } catch CocoaError.fileReadNoSuchFile {
            return Settings()
        } catch {
            throw InvalidSetting(errorDescription: "\(file.path): \(error.localizedDescription)")
        }
    }

    func serialized() -> String {
        let widthValue = columnWidth.map(String.init) ?? "\"50%\""
        let shortcutLines = ShortcutAction.allCases
            .map { action in
                "\(action.rawValue) = \"\(shortcuts[action]?.configString ?? "")\""
            }
            .joined(separator: "\n")
        let rules = applications.sorted { $0.key < $1.key }
            .map { "\"\($0.key)\" = \"\($0.value.rawValue)\"" }
            .joined(separator: "\n")
        return """
        poll_interval_ms = \(interval)

        [layout]
        column_width = \(widthValue)
        fill_single_window = \(fillSingleWindow)
        preferred_widths = \(preferredWidths)
        gap = \(gap)
        padding = \(padding)
        free_scrolling = \(freeScrolling)
        scroll_modifier = "\(scrollModifier.rawValue)"

        [focus]
        style = "\(focus.style.rawValue)"
        color = "\(focus.color?.hex ?? "accent")"
        width = \(Self.formatNumber(focus.width))
        radius = \(focus.radius.map(Self.formatNumber) ?? "\"auto\"")
        opacity = \(Self.formatNumber(focus.opacity))
        duration = \(focus.duration)

        [shortcuts]
        \(shortcutLines)
        """ + (rules.isEmpty ? "\n" : "\n\n[applications]\n\(rules)\n")
    }

    func save(to url: URL = Settings.fileURL) throws {
        // Resolve symlinks so dotfile managers (e.g. stow) keep their link intact.
        let destination = url.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try serialized().write(to: destination, atomically: true, encoding: .utf8)
    }

    private static func formatNumber(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100

        if rounded.rounded() == rounded {
            return String(Int(rounded))
        }
        var text = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), rounded)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    private struct InvalidSetting: LocalizedError {
        let errorDescription: String?
    }

    /// Only the simple assignments in config.example.toml are supported.
    static func parse(_ text: String) throws -> Settings {
        var result = Settings()
        var section = ""
        var seen = Set<String>()
        for (index, raw) in text.components(separatedBy: "\n").enumerated() {
            var quote: Character?
            let line = raw.prefix { character in
                if character == quote {
                    quote = nil
                } else if quote == nil, character == "'" || character == "\"" {
                    quote = character
                }
                return character != "#" || quote != nil
            }.trimmingCharacters(in: .whitespacesAndNewlines)

            if line.isEmpty {
                continue
            }

            if ["[layout]", "[focus]", "[shortcuts]", "[applications]"].contains(line), seen.insert(line).inserted {
                section = String(line.dropFirst().dropLast()) + "."
                continue
            }
            let error = InvalidSetting(
                errorDescription: "Invalid or duplicate setting on line \(index + 1): \(line)"
            )
            guard let equals = line.firstIndex(of: "=") else { throw error }

            let key = section + line[..<equals].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            guard seen.insert(key).inserted else { throw error }

            if key.hasPrefix("applications.") {
                guard let id = unquote(key.dropFirst("applications.".count)), validBundleID(id),
                      result.applications[id] == nil, let raw = unquote(value[...]),
                      let rule = ApplicationRule(rawValue: raw) else { throw error }

                result.applications[id] = rule
            } else {
                try result.set(key, value: value, error: error)
            }
        }
        result.shortcuts.preserveExistingKeys(seen: seen)
        guard !result.shortcuts.hasDuplicates else {
            throw InvalidSetting(errorDescription: "Each shortcut must be unique.")
        }

        return result
    }

    private static func unquote(_ text: Substring) -> String? {
        guard text.count >= 2, let quote = text.first,
              quote == "'" || quote == "\"", text.last == quote else { return nil }

        return String(text.dropFirst().dropLast())
    }

    private static func parseBool(_ value: String, error: InvalidSetting) throws -> Bool {
        guard let enabled = Bool(value) else { throw error }

        return enabled
    }

    private mutating func set(_ key: String, value: String, error: InvalidSetting) throws {
        if key == "layout.column_width", value == "\"50%\"" || value == "'50%'" {
            return
        }

        if key == "layout.preferred_widths" {
            guard value.first == "[", value.last == "]",
                  let widths = Self.parseWidths(String(value.dropFirst().dropLast())) else { throw error }

            preferredWidths = widths
            return
        }

        if key == "layout.fill_single_window" {
            fillSingleWindow = try Self.parseBool(value, error: error)
            return
        }

        if key == "layout.free_scrolling" {
            freeScrolling = try Self.parseBool(value, error: error)
            return
        }

        if key == "layout.scroll_modifier" {
            guard let quote = value.first, quote == "'" || quote == "\"", value.last == quote,
                  value.count >= 2,
                  let parsed = ScrollModifier(rawValue: String(value.dropFirst().dropLast()))
            else { throw error }

            scrollModifier = parsed
            return
        }

        if key.hasPrefix("focus.") {
            guard focus.set(String(key.dropFirst("focus.".count)), value: value) else { throw error }

            return
        }

        if key.hasPrefix("shortcuts.") {
            guard shortcuts.set(String(key.dropFirst("shortcuts.".count)), value: value) else {
                throw error
            }

            return
        }
        guard let number = Int(value) else { throw error }

        switch key {
        case "poll_interval_ms" where (50 ... 60000).contains(number): interval = number
        case "layout.padding" where (0 ... 128).contains(number): padding = number
        case "layout.gap" where (0 ... 1024).contains(number): gap = number
        case "layout.column_width" where (64 ... 65536).contains(number): columnWidth = number
        default: throw error
        }
    }
}

private extension Settings.Focus {
    mutating func set(_ key: String, value: String) -> Bool {
        switch key {
        case "style":
            guard let quote = value.first, quote == "'" || quote == "\"", value.last == quote else { return false }

            let name = String(value.dropFirst().dropLast())
            // Existing dimming configurations should still launch after upgrading.
            if name == "depth" || name == "spotlight" {
                style = .border
                return true
            }
            guard let parsed = Style(rawValue: name) else { return false }

            style = parsed
        case "color":
            guard let quote = value.first, quote == "'" || quote == "\"", value.last == quote else { return false }

            let name = value.dropFirst().dropLast()

            if name == "accent" {
                color = nil
                return true
            }
            guard name.count == 7, name.first == "#", name.dropFirst().allSatisfy(\.isHexDigit),
                  let rgb = UInt32(name.dropFirst(), radix: 16) else { return false }

            color = RGB(red: UInt8(rgb >> 16), green: UInt8((rgb >> 8) & 255), blue: UInt8(rgb & 255))
        case "width":
            guard let points = Double(value), (0.5 ... 6).contains(points) else { return false }

            width = points
        case "radius":
            if value == "\"auto\"" || value == "'auto'" {
                radius = nil
                return true
            }
            guard let points = Double(value), (0 ... 64).contains(points) else { return false }

            radius = points
        case "intensity", "opacity":
            guard let amount = Double(value), (0 ... 1).contains(amount) else { return false }

            if key == "opacity" { opacity = amount }
        case "duration":
            guard let milliseconds = Int(value), (0 ... 2000).contains(milliseconds) else { return false }

            duration = milliseconds
        default: return false
        }
        return true
    }
}

private extension Settings.Shortcuts {
    mutating func set(_ key: String, value: String) -> Bool {
        guard let quote = value.first, quote == "'" || quote == "\"", value.last == quote,
              value.count >= 2 else { return false }

        // Older configurations include Space shortcuts. Drop them on the next save.
        if key == "move_to_previous_space" || key == "move_to_next_space" { return true }

        let inner = String(value.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        let parsed: Shortcut?

        if inner.isEmpty {
            parsed = nil
        } else if let shortcut = Shortcut(configString: inner) {
            parsed = shortcut
        } else {
            return false
        }

        guard let action = ShortcutAction(rawValue: key) else { return false }

        self[action] = parsed
        return true
    }
}
