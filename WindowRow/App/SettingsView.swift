import SwiftUI

enum SettingsTab: String, Hashable {
    case applications
    case focus
    case general
    case layout
    case license
    case shortcuts
}

struct SettingsView: View {
    let manager: WindowManager
    let license: LicenseController
    @Binding var requestedTab: SettingsTab?

    @State private var selectedTab: SettingsTab = .general
    @State private var draft: Settings
    @State private var errorMessage: String?
    @State private var persistence = SettingsPersistence()

    init(
        manager: WindowManager,
        license: LicenseController,
        requestedTab: Binding<SettingsTab?> = .constant(nil)
    ) {
        self.manager = manager
        self.license = license
        _requestedTab = requestedTab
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
                .tabItem { Label("Appearance", systemImage: "paintpalette") }
                .tag(SettingsTab.focus)

            ShortcutsSettingsView(shortcuts: $draft.shortcuts, input: manager.input)
                .tabItem { Label("Shortcuts", systemImage: "keyboard") }
                .tag(SettingsTab.shortcuts)

            ApplicationsSettingsView(rules: $draft.applications)
                .tabItem { Label("Applications", systemImage: "square.grid.2x2") }
                .tag(SettingsTab.applications)

            if license.showsLicenseUI {
                LicenseSettingsView(license: license)
                    .tabItem { Label("License", systemImage: "key") }
                    .tag(SettingsTab.license)
            }
        }
        .frame(width: 500)
        .frame(height: tabHeight)
        .onAppear {
            draft = manager.settings
            applyRequestedTab()
        }
        .onChange(of: requestedTab) {
            applyRequestedTab()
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
        case .applications: 490
        case .focus: 390
        case .general: 430
        case .layout: 640
        case .license: 390
        case .shortcuts: 540
        }
    }

    private func applyRequestedTab() {
        guard let tab = requestedTab else { return }

        if tab == .license, !license.showsLicenseUI {
            requestedTab = nil
            return
        }
        selectedTab = tab
        requestedTab = nil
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
