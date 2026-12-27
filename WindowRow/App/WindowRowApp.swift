import SwiftUI

@main
struct WindowRowApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            ManagerMenu(delegate: delegate)
        } label: {
            if delegate.manager.state == .running, let stack = delegate.manager.indicator.stack {
                Image(nsImage: stack)
                    .renderingMode(.original)
                    .accessibilityLabel("Window Row")
            } else {
                Image("MenuBarIcon")
                    .renderingMode(.template)
                    .accessibilityLabel("Window Row")
            }
        }
    }
}
