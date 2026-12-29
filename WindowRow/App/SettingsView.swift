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
    @State private var persistence = SettingsPersistence()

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
        guard draft != manager.settings else { return }

        do {
            try manager.applySettings(draft, persist: false)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }

        persistence.schedule(draft) { error in
            errorMessage = error?.localizedDescription
        }
    }

    private func flushSave() {
        persistence.flush { error in
            errorMessage = error?.localizedDescription
        }
    }

    private func resetDefaults() {
        draft = Settings()
    }
}
