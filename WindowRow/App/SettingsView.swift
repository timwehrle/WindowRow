import SwiftUI

struct SettingsView: View {
    private enum SettingsTab: String, Hashable {
        case applications
        case general
        case layout
        case focus
        case shortcuts
    }

    let manager: WindowManager

    @State private var selectedTab: SettingsTab = .general
    @State private var draft: Settings
    @State private var errorMessage: String?
    @State private var saveTask: Task<Void, Never>?

    init(manager: WindowManager) {
        self.manager = manager
        _draft = State(initialValue: manager.settings)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            GeneralSettingsView(
                draft: $draft,
                errorMessage: $errorMessage,
                onResetDefaults: resetDefaults
            )
            .tabItem { Label("General", systemImage: "gearshape") }
            .tag(SettingsTab.general)

            LayoutSettingsView(draft: $draft)
                .tabItem { Label("Layout", systemImage: "rectangle.split.3x1") }
                .tag(SettingsTab.layout)

            FocusSettingsView(focus: $draft.focus)
                .tabItem { Label("Focus Ring", systemImage: "viewfinder") }
                .tag(SettingsTab.focus)

            ApplicationsSettingsView(rules: $draft.applications)
                .tabItem { Label("Applications", systemImage: "square.grid.2x2") }
                .tag(SettingsTab.applications)

            ShortcutsSettingsView(shortcuts: $draft.shortcuts, input: manager.input)
                .tabItem { Label("Shortcuts", systemImage: "keyboard") }
                .tag(SettingsTab.shortcuts)
        }
        .frame(width: 500)
        .frame(height: tabHeight)
        .onAppear {
            draft = manager.settings
        }
        .onChange(of: draft) {
            applyLiveAndScheduleSave()
        }
        .onDisappear {
            flushSave()
        }
    }

    private var tabHeight: CGFloat {
        switch selectedTab {
        case .applications: 440
        case .focus: 470
        case .general: 390
        case .layout: 530
        case .shortcuts: 540
        }
    }

    private func applyLiveAndScheduleSave() {
        do {
            try manager.applySettings(draft, persist: false)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }

        let snapshot = draft
        saveTask?.cancel()
        saveTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(250))
            } catch { return }

            await persist(snapshot)
        }
    }

    private func flushSave() {
        guard saveTask != nil else { return }

        saveTask?.cancel()
        saveTask = nil
        do {
            try draft.save()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func persist(_ snapshot: Settings) async {
        do {
            try await Task.detached(priority: .utility) {
                try snapshot.save()
            }.value
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        saveTask = nil
    }

    private func resetDefaults() {
        draft = Settings()
    }
}
