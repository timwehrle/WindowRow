import Foundation

struct Settings: Equatable, Sendable {
    struct Focus: Equatable, Sendable {
        enum Style: String, Sendable { case native, border }

        var style = Style.border
        var width = 2.0
        var radius = 12.0
        var opacity = 0.75
        var duration = 120
    }

    var focus = Focus()
    var interval = 500
    var padding = 12
    var gap = 12
    var columnWidth: Int?

    @concurrent
    static func load() async throws -> Settings {
        let path = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
        let base =
            path.flatMap { $0.hasPrefix("/") ? URL(filePath: $0) : nil }
                ?? URL.homeDirectory.appending(path: ".config")
        let file = base.appending(path: "windowrow/config.toml")

        do {
            return try parse(String(contentsOf: file, encoding: .utf8))
        } catch CocoaError.fileReadNoSuchFile {
            return Settings()
        } catch {
            throw InvalidSetting(errorDescription: "\(file.path): \(error.localizedDescription)")
        }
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
            let line = raw.prefix { $0 != "#" }.trimmingCharacters(in: .whitespacesAndNewlines)

            if line.isEmpty {
                continue
            }

            if ["[layout]", "[focus]"].contains(line), seen.insert(line).inserted {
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

            if key == "layout.column_width", value == "\"50%\"" || value == "'50%'" {
                continue
            }

            if key.hasPrefix("focus.") {
                guard result.focus.set(String(key.dropFirst("focus.".count)), value: value) else { throw error }

                continue
            }
            guard let number = Int(value) else { throw error }

            switch key {
            case "poll_interval_ms" where (50 ... 60000).contains(number): result.interval = number
            case "layout.padding" where (0 ... 128).contains(number): result.padding = number
            case "layout.gap" where (0 ... 1024).contains(number): result.gap = number
            case "layout.column_width" where (64 ... 65536).contains(number): result.columnWidth = number
            default: throw error
            }
        }
        return result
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
        case "width":
            guard let points = Double(value), (0.5 ... 6).contains(points) else { return false }

            width = points
        case "radius":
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
