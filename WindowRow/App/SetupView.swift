import SwiftUI

struct SetupView: View {
    let manager: WindowManager
    let start: () -> Void
    @State private var requested = false
    @State private var copied = false
    @Environment(\.openURL) private var openURL

    private let setup = WindowAccessSetup.current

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
                Text("Let Window Row arrange your windows").font(.title2.bold())
                Text("Window Row needs permission to move, resize, and focus windows in other apps.")
                instructions
                Button("Open System Settings", action: openSettings)
                    .keyboardShortcut(.defaultAction)
                if requested {
                    Label("Waiting for permission…", systemImage: "clock")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
                missingAppHelp
            }
        }
        .multilineTextAlignment(.center)
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .padding(28)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Privacy & Security → **\(setup.pane)**")
            if setup == .protectionOverride {
                Text("1. Click **+** and select **Window Row** under **Recently Requested**.")
                Text("2. Select **Choose Apps** to limit access to specific apps.")
                Text(
                    """
                    For all apps, **Override System Protections** grants full control of your Mac. \
                    Review the warnings before you allow it.
                    """
                )
                .font(.callout)
                .foregroundStyle(.secondary)
            } else {
                Text("Turn on **Window Row** and confirm when prompted.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
    }

    private var missingAppHelp: some View {
        DisclosureGroup("Can’t find Window Row?") {
            VStack(alignment: .leading, spacing: 8) {
                Text(
                    setup == .protectionOverride
                        ? "Copy the app path, then click + and select Choose App…"
                        : "Copy the app path, then click + below the list."
                )
                Text("In the file picker, press ⇧⌘G, paste the path, press Return, then click Open.")
                HStack {
                    Button(copied ? "Path Copied" : "Copy App Path") {
                        copied = WindowAccessSetup.copyAppPath(to: .general)
                    }
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }
            .padding(.top, 6)
        }
        .multilineTextAlignment(.leading)
        .font(.callout)
    }

    private func openSettings() {
        if !requested {
            requested = true
            // On macOS 27.3 this can add us to Recently Requested without
            // showing an alert. Open the pane even if there is no prompt.
            let prompt = accessibilityPromptKey() as String
            _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        }

        if let url = WindowAccessSetup.settingsURL { openURL(url) }
    }
}
