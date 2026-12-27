import Foundation
import Testing

@Test func `workspace names are trimmed and unique`() throws {
    let group = Workspace(name: "  Review  ", apps: ["a"])
    let saved = try #require(group.validated(among: []))
    #expect(saved.name == "Review")
    #expect(saved.validated(among: [saved]) == saved)
    for invalid in ["review", "ALL APPS", "", "  ", String(repeating: "a", count: 31)] {
        #expect(Workspace(name: invalid, apps: ["b"]).validated(among: [saved]) == nil)
    }
    #expect(Workspace(name: "Writing").validated(among: []) == nil)
}

@Test func `focused icon comes first without changing membership`() {
    let review = Workspace(name: "Review", apps: ["a", "b", "c", "d"])
    #expect(review.orderedApps(frontmost: "d") == ["d", "a", "b", "c"])
    #expect(review.orderedApps(frontmost: "other") == ["a", "b", "c", "d"])
}

@MainActor
@Test func `workspace edits survive relaunch and deletion`() throws {
    let suite = "WorkspaceTests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = WorkspaceStore(defaults: defaults)
    var group = Workspace(name: "Review", apps: ["a", "b"])
    store.save(group)
    store.save(Workspace(name: "Review", apps: ["c"]))
    #expect(store.groups == [group])
    group.name = "Research"
    group.apps = ["a", "c"]
    store.save(group)
    let reopened = WorkspaceStore(defaults: defaults)
    #expect(reopened.groups == [group])
    reopened.delete(group)
    #expect(WorkspaceStore(defaults: defaults).groups.isEmpty)
}

@MainActor
@Test func `unavailable workspace does not switch`() {
    let store = WorkspaceStore()
    store.select(Workspace(name: "Review", apps: ["test.unavailable.\(UUID())"]))
    #expect(store.active == nil)
    #expect(store.message?.contains("Review") == true)
}

@Test func `moving focus right slides the front icon left and brings its neighbor to center`() {
    let apps = ["a", "b", "c"]
    let first = IconRow(apps: apps, focused: 0)
    let second = IconRow(apps: apps, focused: 1)
    let middle = first.sliding(to: second, progress: 0.5)
    #expect(middle.positions == ["a": -0.5, "b": 0.5, "c": 1.5])
    #expect(second.positions == ["a": -1, "b": 0, "c": 1])
    #expect(middle.sliding(to: first, progress: 0) == middle)
    #expect(middle.sliding(to: first, progress: 0.5).positions["a"] == -0.25)
    #expect(middle.sliding(to: first, progress: 1) == first)
}

@Test func `several windows from the same app share one icon`() {
    let row = IconRow(apps: ["a", "b", "b", "a", "c"], focused: 2)
    #expect(row.positions == ["a": -1, "b": 0, "c": 1])
}
