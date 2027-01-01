import SwiftUI

struct ManagerMenu: View {
    let delegate: AppDelegate
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openURL) private var openURL

    var body: some View {
        if delegate.license.allowsWindowManagement {
            switch delegate.manager.state {
            case .setup:
                Button("Set Up Window Row…", action: delegate.showSetup)
            case .failed:
                Button("Review Startup Error…", action: delegate.showSetup)
            case .starting:
                Text("Starting Window Row…")
            case .running:
                if let spaceLabel = delegate.manager.indicator.space?.label {
                    Text(spaceLabel)
                    Divider()
                }

                if !delegate.manager.scrollEnabled {
                    Text("Shortcuts unavailable. Review access, then pause and resume.")
                }

                if let url = WindowAccessSetup.settingsURL {
                    Button("Review Window Access…") { openURL(url) }
                }
                Button("Pause Window Row", action: delegate.manager.pause)
                Button("Restore Window Positions", action: delegate.manager.restorePositions)
            case .paused:
                Text("Window Management Paused")
                Button("Resume Window Row", action: delegate.start)
                Button("Restore Window Positions", action: delegate.manager.restorePositions)
            }
            Divider()
        }

        if delegate.license.isEnforced {
            licenseMenuSection
        }

        Button("Settings…", action: showSettings)
            .keyboardShortcut(",")
        #if WINDOWROW_DISTRIBUTION
            UpdateButton(updates: delegate.updates)
        #endif
        Button("About Window Row", action: showAboutPanel)
        Button("Quit Window Row", action: quit)
            .keyboardShortcut("q")
    }

    @ViewBuilder
    private var licenseMenuSection: some View {
        switch delegate.license.state {
        case .trial:
            if let days = delegate.license.daysRemaining {
                Text("\(days) \(days == 1 ? "day" : "days") remaining in trial")
            }

            if let checkoutURL = delegate.license.configuration.checkoutURL {
                Button("Buy License…") { openURL(checkoutURL) }
            }
            Button("Enter License…", action: showLicenseSettings)
            Divider()

        case .expired, .revoked:
            Text(delegate.license.state == .revoked ? "License Required" : "Trial Ended")

            if let checkoutURL = delegate.license.configuration.checkoutURL {
                Button("Buy License…") { openURL(checkoutURL) }
            }
            Button("Enter License…", action: showLicenseSettings)
            Divider()

        case .bypassed, .checking, .licensed, .offlineGrace:
            EmptyView()
        }
    }

    private func showSettings() {
        NSApp.activate()
        openSettings()
    }

    private func showLicenseSettings() {
        delegate.requestedSettingsTab = .license
        NSApp.activate()
        openSettings()
    }

    private func showAboutPanel() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    private func quit() {
        NSApp.terminate(nil)
    }
}
