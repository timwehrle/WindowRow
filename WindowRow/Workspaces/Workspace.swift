import Foundation

struct Workspace: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var apps: [String]

    init(id: UUID = UUID(), name: String = "", apps: [String] = []) {
        self.id = id
        self.name = name
        self.apps = apps
    }

    func validated(among groups: [Workspace]) -> Workspace? {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apps.isEmpty, !title.isEmpty, title.count <= 30,
              title.localizedCaseInsensitiveCompare("All Apps") != .orderedSame,
              !groups.contains(where: {
                  $0.id != id && $0.name.localizedCaseInsensitiveCompare(title) == .orderedSame
              })
        else { return nil }

        return Workspace(id: id, name: title, apps: apps)
    }

    func orderedApps(frontmost: String?) -> [String] {
        guard let frontmost, apps.contains(frontmost) else { return apps }

        return [frontmost] + apps.filter { $0 != frontmost }
    }
}
