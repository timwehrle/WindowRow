import SwiftUI

@main
struct WindowRowApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            ManagerMenu(delegate: delegate)
        } label: {
            let store = delegate.manager.workspaces

            if delegate.manager.state == .running {
                Label {
                    Text(store.active?.name ?? "All Apps")
                } icon: {
                    if let stack = store.stack {
                        Image(nsImage: stack).renderingMode(.original)
                    } else {
                        Image(systemName: "rectangle.split.3x1")
                    }
                }
                .labelStyle(.titleAndIcon)
            } else {
                Image(systemName: "rectangle.split.3x1").accessibilityLabel("Window Row")
            }
        }
    }
}
