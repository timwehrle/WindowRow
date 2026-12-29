import SwiftUI

struct LicenseSettingsView: View {
    let license: LicenseController

    @State private var keyInput = ""
    @State private var errorMessage: String?
    @State private var confirmingDeactivate = false
    #if DEBUG && !WINDOWROW_DISTRIBUTION
        @State private var debugEnforced = false
    #endif
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            if let record = license.activeRecord, license.isEnforced {
                activatedSection(record: record)
            } else {
                unlicensedSection
            }

            #if DEBUG && !WINDOWROW_DISTRIBUTION
                debugSection
            #endif
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "Deactivate this Mac?",
            isPresented: $confirmingDeactivate,
            titleVisibility: .visible
        ) {
            Button("Deactivate This Mac", role: .destructive, action: deactivate)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This releases the activation slot so you can use your license on another Mac.")
        }
        #if DEBUG && !WINDOWROW_DISTRIBUTION
        .onAppear {
            debugEnforced = license.isEnforced
        }
        .onChange(of: debugEnforced) {
            if debugEnforced != license.isEnforced {
                license.setDebugEnforcement(debugEnforced)
            }
        }
        #endif
    }

    private func activatedSection(record: LicenseRecord) -> some View {
        Section("License") {
            Label("Window Row is activated", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)

            if case let .offlineGrace(until) = license.state {
                HStack {
                    Text("Offline grace active until \(until.formatted(date: .abbreviated, time: .omitted)).")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Validate Now", action: validateNow)
                        .disabled(license.isWorking)
                }
            }

            LabeledContent("License Key") {
                Text(record.maskedKey)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
            }

            LabeledContent("Licensed for") {
                Text("\(license.configuration.maxActivations) Macs")
                    .foregroundStyle(.secondary)
            }

            HStack {
                if let portalURL = license.configuration.customerPortalURL {
                    Button("Manage Devices…") { openURL(portalURL) }
                }
                Spacer()
                Button("Deactivate This Mac…", role: .destructive) {
                    confirmingDeactivate = true
                }
                .disabled(license.isWorking)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }
    }

    private var unlicensedSection: some View {
        Section("License") {
            statusRow

            if license.isEnforced {
                HStack(spacing: 8) {
                    TextField("License key", text: $keyInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.body.monospaced())
                        .disabled(license.isWorking)
                        .onSubmit(activate)

                    Button("Activate", action: activate)
                        .buttonStyle(.borderedProminent)
                        .disabled(
                            license.isWorking
                                || keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                }

                if license.isWorking {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Activating license…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

                if let checkoutURL = license.configuration.checkoutURL {
                    HStack {
                        Text("Don't have a license yet?")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Buy License…") { openURL(checkoutURL) }
                    }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        switch license.state {
        case .bypassed:
            Label("Licensing is disabled in local builds", systemImage: "hammer")
                .foregroundStyle(.secondary)

        case .checking:
            Label("Your 14-day trial begins once Accessibility is enabled", systemImage: "clock")
                .foregroundStyle(.secondary)

        case .expired:
            Label("Your trial has ended", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)

        case .licensed, .offlineGrace:
            Label("Window Row is activated", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)

        case .revoked:
            Label("This license is no longer valid", systemImage: "xmark.circle.fill")
                .foregroundStyle(.red)

        case .trial:
            if let days = license.daysRemaining {
                Label(
                    "\(days) \(days == 1 ? "day" : "days") remaining in trial",
                    systemImage: "clock"
                )
            }
        }
    }

    #if DEBUG && !WINDOWROW_DISTRIBUTION
        private var debugSection: some View {
            Section("Debug (Sandbox)") {
                Toggle("Enforce licensing", isOn: $debugEnforced)

                LabeledContent("Polar Sandbox") {
                    Text(license.configuration.isConfiguredForPolar ? "Configured" : "Not configured in Info.plist")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                if license.isEnforced {
                    HStack {
                        Button("12 Days Left") { license.debugSimulateTrial(daysRemaining: 12) }
                        Button("Expired") { license.debugSimulateExpired() }
                        Spacer()
                        Button("Reset", role: .destructive) {
                            errorMessage = nil
                            license.debugResetState()
                        }
                    }
                }
            }
        }
    #endif

    private func activate() {
        let trimmed = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !license.isWorking else { return }

        errorMessage = nil
        Task {
            do {
                try await license.activate(key: trimmed)
                keyInput = ""
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func deactivate() {
        errorMessage = nil
        Task {
            do {
                try await license.deactivate()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func validateNow() {
        errorMessage = nil
        Task {
            _ = await license.validateNow()
        }
    }
}
