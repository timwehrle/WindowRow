import SwiftUI

@main
struct WindowRowApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    /// Keep neighboring menu items stationary when the app icons disappear.
    static let logo: NSImage = {
        let icon = NSImage(resource: .menuBarIcon)
        let image = NSImage(size: StripIndicator.imageSize, flipped: false) { rect in
            let origin = CGPoint(x: rect.midX - icon.size.width / 2, y: 0)
            icon.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        image.isTemplate = true
        return image
    }()

    var body: some Scene {
        MenuBarExtra {
            ManagerMenu(delegate: delegate)
        } label: {
            let stack = delegate.manager.state == .running ? delegate.manager.indicator.stack : nil
            Image(nsImage: stack ?? Self.logo)
                .renderingMode(stack == nil ? .template : .original)
                .accessibilityLabel("Window Row")
        }

        SwiftUI.Settings {
            SettingsView(
                manager: delegate.manager,
                license: delegate.license,
                requestedTab: Binding(
                    get: { delegate.requestedSettingsTab },
                    set: { delegate.requestedSettingsTab = $0 }
                )
            )
        }
    }
}
