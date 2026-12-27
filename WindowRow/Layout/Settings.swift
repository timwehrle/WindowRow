import Foundation

struct Settings: Equatable, Sendable {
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

            if line == "[layout]", section.isEmpty {
                section = "layout."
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
