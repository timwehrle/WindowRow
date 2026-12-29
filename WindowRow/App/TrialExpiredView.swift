import SwiftUI

struct TrialExpiredView: View {
    let license: LicenseController
    let onEnterLicense: () -> Void
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "rectangle.split.3x1")
                .font(.largeTitle)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            Text(license.state == .revoked ? "License required" : "Your trial has ended")
                .font(.title2.bold())

            Text(
                "Keep your windows in a row with a one-time purchase. "
                    + "Use Window Row on up to \(license.configuration.maxActivations) Macs."
            )
            .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button("Enter License…") {
                    onEnterLicense()
                    openSettings()
                }
                .buttonStyle(.bordered)

                if let checkoutURL = license.configuration.checkoutURL {
                    Button("Buy Window Row") { openURL(checkoutURL) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.large)
            .padding(.top, 4)
        }
        .multilineTextAlignment(.center)
        .padding(28)
        .frame(width: 390)
        .fixedSize(horizontal: false, vertical: true)
    }
}
