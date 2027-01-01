import Foundation

extension Settings {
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
        let widthValue = switch columnWidth {
        case let .fixed(points): String(points)
        case let .preset(percent): "\"\(percent)%\""
        }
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
        remember_layout = \(rememberLayout)
        restore_on_quit = \(restoreOnQuit)

        [layout]
        column_width = \(widthValue)
        fill_single_window = \(fillSingleWindow)
        center_focused_window = "\(focusCentering.rawValue)"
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

    fileprivate static func unquote(_ text: Substring) -> String? {
        guard text.count >= 2, let quote = text.first,
              quote == "'" || quote == "\"", text.last == quote else { return nil }

        return String(text.dropFirst().dropLast())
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

    private static func parseBool(_ value: String, error: InvalidSetting) throws -> Bool {
        guard let enabled = Bool(value) else { throw error }

        return enabled
    }

    private static func parseColumnWidth(_ value: String, error: InvalidSetting) throws -> ColumnWidth {
        if let width = unquote(value[...]), width.last == "%",
           let percent = Int(width.dropLast()), (1 ... 100).contains(percent)
        {
            return .preset(percent)
        }
        guard let points = Int(value), (64 ... 65536).contains(points) else { throw error }

        return .fixed(points)
    }

    private mutating func set(_ key: String, value: String, error: InvalidSetting) throws {
        switch key {
        case "remember_layout":
            rememberLayout = try Self.parseBool(value, error: error)
            return
        case "restore_on_quit":
            restoreOnQuit = try Self.parseBool(value, error: error)
            return
        case "layout.column_width":
            columnWidth = try Self.parseColumnWidth(value, error: error)
            return
        case "layout.preferred_widths":
            guard value.first == "[", value.last == "]",
                  let widths = Self.parseWidths(String(value.dropFirst().dropLast())) else { throw error }

            preferredWidths = widths
            return
        case "layout.fill_single_window":
            fillSingleWindow = try Self.parseBool(value, error: error)
            return
        case "layout.center_focused_window":
            guard let name = Self.unquote(value[...]), let mode = FocusCentering(rawValue: name) else { throw error }

            focusCentering = mode
            return
        case "layout.free_scrolling":
            freeScrolling = try Self.parseBool(value, error: error)
            return
        case "layout.scroll_modifier":
            guard let name = Self.unquote(value[...]), let parsed = ScrollModifier(rawValue: name) else { throw error }

            scrollModifier = parsed
            return
        default: break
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
        default: throw error
        }
    }
}

private extension Settings.Focus {
    mutating func set(_ key: String, value: String) -> Bool {
        switch key {
        case "style":
            guard let name = Settings.unquote(value[...]) else { return false }

            // Existing dimming configurations should still launch after upgrading.
            if name == "depth" || name == "spotlight" {
                style = .border
                return true
            }
            guard let parsed = Style(rawValue: name) else { return false }

            style = parsed
        case "color":
            guard let name = Settings.unquote(value[...]) else { return false }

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
            if Settings.unquote(value[...]) == "auto" {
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
        guard let inner = Settings.unquote(value[...]) else { return false }

        // Older configurations include Space shortcuts. Drop them on the next save.
        if key == "move_to_previous_space" || key == "move_to_next_space" { return true }

        let trimmed = inner.trimmingCharacters(in: .whitespaces)
        let parsed: Shortcut?

        if trimmed.isEmpty {
            parsed = nil
        } else if let shortcut = Shortcut(configString: trimmed) {
            parsed = shortcut
        } else {
            return false
        }

        guard let action = ShortcutAction(rawValue: key) else { return false }

        self[action] = parsed
        return true
    }
}

actor SettingsWriter {
    private let write: @Sendable (Settings) throws -> Void

    init(write: @escaping @Sendable (Settings) throws -> Void = { try $0.save() }) {
        self.write = write
    }

    func save(_ settings: Settings) throws {
        try write(settings)
    }
}

@MainActor
final class SettingsPersistence {
    private let writer: SettingsWriter
    private let delay: Duration
    private var debounceTask: Task<Void, Never>?
    private var writeTask: Task<Void, Never>?
    private var pending: Settings?

    init(
        delay: Duration = .milliseconds(250),
        write: @escaping @Sendable (Settings) throws -> Void = { try $0.save() }
    ) {
        self.delay = delay
        writer = SettingsWriter(write: write)
    }

    func schedule(_ settings: Settings, onResult: @escaping @MainActor (Error?) -> Void) {
        pending = settings
        debounceTask?.cancel()
        debounceTask = Task { [weak self, delay] in
            do {
                try await Task.sleep(for: delay)
            } catch { return }
            self?.drain(onResult: onResult)
        }
    }

    func flush(onResult: @escaping @MainActor (Error?) -> Void = { _ in }) {
        debounceTask?.cancel()
        debounceTask = nil
        guard pending != nil else { return }

        drain(onResult: onResult)
    }

    func waitForIdle() async {
        await debounceTask?.value
        await writeTask?.value
    }

    private func drain(onResult: @escaping @MainActor (Error?) -> Void) {
        guard writeTask == nil, pending != nil else { return }

        writeTask = Task { [weak self, writer] in
            while let self, let next = pending {
                pending = nil
                do {
                    try await writer.save(next)
                    onResult(nil)
                } catch {
                    onResult(error)
                }
            }
            self?.writeTask = nil
        }
    }
}
