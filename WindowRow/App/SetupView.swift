import SwiftUI

struct SetupView: View {
    let manager: WindowManager
    let start: () -> Void
    @State private var requested = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "rectangle.split.3x1")
                .font(.largeTitle)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            if case let .failed(error) = manager.state {
                Text("Window Row couldn't start").font(.title2.bold())
                ScrollView {
                    Text(verbatim: error).textSelection(.enabled)
                }
                .frame(height: 110)
                Button("Try Again", action: start)
            } else if manager.state == .starting {
                ProgressView("Arranging windows…")
            } else {
                Text("Arrange your windows").font(.title2.bold())
                Text(
                    """
                    Enable Window Row in Accessibility to start arranging windows automatically. \
                    Hold Option and scroll to slide windows. Drag a title bar to reorder them.
                    """
                )
                Button("Open Accessibility Settings", action: openSettings)
                    .keyboardShortcut(.defaultAction)
                if requested {
                    Label("Waiting for Accessibility access…", systemImage: "clock")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text(
                        """
                        Already enabled? Remove the old Window Row entry with the minus button, \
                        then drag this copy from Finder into Accessibility and enable it.
                        """
                    )
                    .font(.callout)
                    Button("Show Window Row in Finder", action: revealApp)
                        .buttonStyle(.link)
                }
            }
        }
        .multilineTextAlignment(.center)
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .padding(28)
        .frame(width: 390)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func revealApp() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    private func openSettings() {
        if !requested {
            requested = true
            let prompt = accessibilityPromptKey() as String
            _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        }

        if let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) {
            openURL(url)
        }
    }
}
