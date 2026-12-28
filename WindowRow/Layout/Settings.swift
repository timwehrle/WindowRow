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
        var previousWindow = Shortcut(keyCode: kVK_LeftArrow, modifiers: [.maskControl, .maskAlternate])
        var nextWindow = Shortcut(keyCode: kVK_RightArrow, modifiers: [.maskControl, .maskAlternate])

        var increaseWidth = Shortcut(keyCode: kVK_ANSI_Period, modifiers: .maskAlternate)
        var decreaseWidth = Shortcut(keyCode: kVK_ANSI_Comma, modifiers: .maskAlternate)

        var hasDuplicates: Bool {
            let keys = [previousWindow, nextWindow, increaseWidth, decreaseWidth].compactMap(\.self)
            return keys.indices.contains { keys.prefix($0).contains(keys[$0]) }
        }

        mutating func preserveNavigationKeys(seen: Set<String>) {
            let navigation = [previousWindow, nextWindow]

            if !seen.contains("shortcuts.increase_width"), navigation.contains(increaseWidth) {
                increaseWidth = nil
            }

            if !seen.contains("shortcuts.decrease_width"), navigation.contains(decreaseWidth) {
                decreaseWidth = nil
            }
        }
    }

    var focus = Focus()
    var shortcuts = Shortcuts()
    var interval = 500
    var padding = 12
    var gap = 12
    var columnWidth: Int?
    var preferredWidths = [33, 50, 66, 100]
    var freeScrolling = false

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
        return """
        poll_interval_ms = \(interval)

        [layout]
        column_width = \(widthValue)
        preferred_widths = \(preferredWidths)
        gap = \(gap)
        padding = \(padding)
        free_scrolling = \(freeScrolling)

        [focus]
        style = "\(focus.style.rawValue)"
        color = "\(focus.color?.hex ?? "accent")"
        width = \(Self.formatNumber(focus.width))
        radius = \(focus.radius.map(Self.formatNumber) ?? "\"auto\"")
        opacity = \(Self.formatNumber(focus.opacity))
        duration = \(focus.duration)

        [shortcuts]
        previous_window = "\(shortcuts.previousWindow?.configString ?? "")"
        next_window = "\(shortcuts.nextWindow?.configString ?? "")"
        increase_width = "\(shortcuts.increaseWidth?.configString ?? "")"
        decrease_width = "\(shortcuts.decreaseWidth?.configString ?? "")"
        """ + "\n"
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

            if ["[layout]", "[focus]", "[shortcuts]"].contains(line), seen.insert(line).inserted {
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

            try result.set(key, value: value, error: error)
        }
        result.shortcuts.preserveNavigationKeys(seen: seen)
        guard !result.shortcuts.hasDuplicates else {
            throw InvalidSetting(errorDescription: "Each shortcut must be unique.")
        }

        return result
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

        if key == "layout.free_scrolling" {
            guard let enabled = Bool(value) else { throw error }

            freeScrolling = enabled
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

        switch key {
        case "previous_window": previousWindow = parsed
        case "next_window": nextWindow = parsed
        case "increase_width": increaseWidth = parsed
        case "decrease_width": decreaseWidth = parsed
        default: return false
        }
        return true
    }
}
