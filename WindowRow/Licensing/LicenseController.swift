import Foundation
import Observation
import os

enum LicenseState: Equatable, Sendable {
    case bypassed
    case checking
    case expired
    case licensed
    case offlineGrace(until: Date)
    case revoked
    case trial(expiresAt: Date)

    var allowsWindowManagement: Bool {
        switch self {
        case .bypassed, .checking, .licensed, .offlineGrace, .trial:
            true
        case .expired, .revoked:
            false
        }
    }

    func daysRemaining(from now: Date = .now) -> Int? {
        let target: Date
        switch self {
        case let .offlineGrace(until):
            target = until
        case let .trial(expiresAt):
            target = expiresAt
        case .bypassed, .checking, .expired, .licensed, .revoked:
            return nil
        }

        let remaining = target.timeIntervalSince(now)

        if remaining <= 0 {
            return 0
        }
        return Int(ceil(remaining / 86400))
    }
}

@MainActor
@Observable
final class LicenseController {
    private static let logger = Logger(subsystem: "timwehrle.WindowRow", category: "Licensing")
    private static let debugEnforcementKey = "WindowRowDebugLicensingEnabled"

    private(set) var state: LicenseState = .checking
    private(set) var activeRecord: LicenseRecord?
    private(set) var isWorking = false
    private(set) var isEnforced: Bool

    let baseConfiguration: LicenseConfiguration

    @ObservationIgnored var onAccessLost: (() -> Void)?
    @ObservationIgnored var onAccessGranted: (() -> Void)?

    @ObservationIgnored private let client: any PolarLicenseClientProtocol
    @ObservationIgnored private let storage: any LicenseStoring
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let deviceLabel: () -> String
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var validationTask: Task<Void, Never>?
    @ObservationIgnored private var expirationTask: Task<Void, Never>?

    init(
        configuration: LicenseConfiguration = .load(),
        client: any PolarLicenseClientProtocol = PolarLicenseClient(),
        storage: any LicenseStoring = KeychainLicenseStore(),
        enforced: Bool? = nil,
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init,
        deviceLabel: @escaping () -> String = { Host.current().localizedName ?? "Mac" }
    ) {
        baseConfiguration = configuration
        self.client = client
        self.storage = storage
        self.defaults = defaults
        self.now = now
        self.deviceLabel = deviceLabel
        isEnforced = enforced ?? Self.defaultEnforcement(defaults: defaults)

        if !isEnforced {
            state = .bypassed
        }
    }

    var configuration: LicenseConfiguration {
        baseConfiguration
    }

    var allowsWindowManagement: Bool {
        !isEnforced || state.allowsWindowManagement
    }

    var showsLicenseUI: Bool {
        #if WINDOWROW_DISTRIBUTION || DEBUG
            true
        #else
            false
        #endif
    }

    var daysRemaining: Int? {
        state.daysRemaining(from: now())
    }

    func start() {
        stopTimers()

        guard isEnforced else {
            activeRecord = nil
            state = .bypassed
            return
        }

        evaluateStoredState(triggerValidation: true)
    }

    func stop() {
        stopTimers()
    }

    /// Starts the 14-day trial once Accessibility setup has succeeded.
    func recordAccessibilitySetupCompleted() {
        guard isEnforced, activeRecord == nil else { return }

        do {
            if let existing = try storage.loadTrialStart(for: configuration.environment) {
                applyTrialState(startedAt: existing)
                return
            }

            let startDate = now()
            try storage.saveTrialStart(startDate, for: configuration.environment)
            applyTrialState(startedAt: startDate)
        } catch {
            Self.logger.error("Keychain unavailable while recording trial start: \(String(describing: error))")
        }
    }

    func activate(key rawKey: String) async throws(PolarLicenseError) {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmed.isEmpty else {
            throw .invalidKey
        }

        isWorking = true
        defer { isWorking = false }

        let result = try await client.activate(
            key: trimmed,
            label: deviceLabel(),
            configuration: configuration
        )
        let timestamp = now()
        let record = LicenseRecord(
            key: trimmed,
            activationID: result.activationID,
            activatedAt: timestamp,
            lastValidatedAt: timestamp,
            expiresAt: result.expiresAt
        )

        do {
            try storage.saveLicense(record, for: configuration.environment)
        } catch {
            Self.logger.error("Failed to save license to Keychain: \(String(describing: error))")
        }

        let wasDenied = !state.allowsWindowManagement
        activeRecord = record
        expirationTask?.cancel()
        expirationTask = nil
        state = .licensed
        scheduleBackgroundValidation()

        if wasDenied {
            onAccessGranted?()
        }
    }

    func deactivate() async throws(PolarLicenseError) {
        guard let record = activeRecord else { return }

        isWorking = true
        defer { isWorking = false }

        try await client.deactivate(
            key: record.key,
            activationID: record.activationID,
            configuration: configuration
        )

        do {
            try storage.deleteLicense(for: configuration.environment)
        } catch {
            Self.logger.error("Failed to delete license from Keychain: \(String(describing: error))")
        }

        activeRecord = nil
        validationTask?.cancel()
        validationTask = nil
        evaluateTrialOnlyState()
    }

    @discardableResult
    func validateNow() async -> Bool {
        guard isEnforced, var record = activeRecord else { return true }

        let current = now()
        do {
            let result = try await client.validate(
                key: record.key,
                activationID: record.activationID,
                configuration: configuration
            )
            record.lastValidatedAt = current
            record.expiresAt = result.expiresAt
            activeRecord = record
            do {
                try storage.saveLicense(record, for: configuration.environment)
            } catch {
                Self.logger.error("Failed to update validated timestamp in Keychain: \(String(describing: error))")
            }

            if let expiresAt = result.expiresAt, expiresAt <= current {
                transitionToDenied(.expired)
                return false
            }

            let wasDenied = !state.allowsWindowManagement
            state = .licensed

            if wasDenied {
                onAccessGranted?()
            }
            return true
        } catch {
            return handleValidationFailure(error, record: record, at: current)
        }
    }

    func handleSystemWake() {
        guard isEnforced else { return }

        if let record = activeRecord {
            let elapsed = now().timeIntervalSince(record.lastValidatedAt)

            if elapsed >= configuration.validationInterval {
                Task { await validateNow() }
            }
            return
        }

        if case let .trial(expiresAt) = state, now() >= expiresAt {
            transitionToDenied(.expired)
        }
    }

    private static func defaultEnforcement(defaults: UserDefaults) -> Bool {
        #if WINDOWROW_DISTRIBUTION
            true
        #elseif DEBUG
            defaults.bool(forKey: debugEnforcementKey)
        #else
            false
        #endif
    }
}

private extension LicenseController {
    func evaluateStoredState(triggerValidation: Bool) {
        let record: LicenseRecord?
        do {
            record = try storage.loadLicense(for: configuration.environment)
        } catch {
            // Temporary Keychain failure: preserve current state instead of revoking or starting a new trial.
            Self.logger.error("Keychain unavailable while loading license: \(String(describing: error))")
            return
        }

        if let record {
            activeRecord = record
            let current = now()

            if let expiresAt = record.expiresAt, expiresAt <= current {
                transitionToDenied(.expired)
                return
            }

            let graceDeadline = record.lastValidatedAt.addingTimeInterval(configuration.offlineGracePeriod)

            if current >= graceDeadline {
                state = .checking
            } else {
                state = .licensed
            }

            scheduleBackgroundValidation()

            if triggerValidation {
                let elapsed = current.timeIntervalSince(record.lastValidatedAt)

                if elapsed >= configuration.validationInterval || current >= graceDeadline {
                    Task { await validateNow() }
                }
            }
            return
        }

        activeRecord = nil
        evaluateTrialOnlyState()
    }

    func evaluateTrialOnlyState() {
        let trialStart: Date?
        do {
            trialStart = try storage.loadTrialStart(for: configuration.environment)
        } catch {
            // Temporary Keychain failure: do not start a fresh trial or lock out the user.
            Self.logger.error("Keychain unavailable while loading trial start: \(String(describing: error))")
            return
        }

        guard let trialStart else {
            // Accessibility setup hasn't completed yet; wait to start the trial.
            state = .checking
            return
        }

        applyTrialState(startedAt: trialStart)
    }

    func applyTrialState(startedAt: Date) {
        let expiresAt = startedAt.addingTimeInterval(configuration.trialDuration)

        if now() < expiresAt {
            let wasDenied = !state.allowsWindowManagement
            state = .trial(expiresAt: expiresAt)
            scheduleTrialExpiration(at: expiresAt)

            if wasDenied {
                onAccessGranted?()
            }
        } else {
            transitionToDenied(.expired)
        }
    }

    func handleValidationFailure(
        _ error: PolarLicenseError,
        record: LicenseRecord,
        at current: Date
    ) -> Bool {
        if error.isTransient {
            let graceDeadline = record.lastValidatedAt.addingTimeInterval(configuration.offlineGracePeriod)

            if current < graceDeadline {
                state = .offlineGrace(until: graceDeadline)
                return true
            }
            transitionToDenied(.expired)
            return false
        }

        switch error {
        case .expired:
            transitionToDenied(.expired)

        case .invalidKey, .revoked, .wrongProduct:
            try? storage.deleteLicense(for: configuration.environment)
            activeRecord = nil
            transitionToDenied(.revoked)

        case .activationLimitReached, .forbidden, .invalidResponse, .networkUnavailable, .notConfigured, .rateLimited,
             .serverError:
            let graceDeadline = record.lastValidatedAt.addingTimeInterval(configuration.offlineGracePeriod)

            if current < graceDeadline {
                state = .offlineGrace(until: graceDeadline)
                return true
            }
            transitionToDenied(.expired)
        }
        return false
    }

    func transitionToDenied(_ next: LicenseState) {
        stopTimers()
        let wasAllowed = state.allowsWindowManagement
        state = next

        if wasAllowed {
            onAccessLost?()
        }
    }

    func scheduleBackgroundValidation() {
        validationTask?.cancel()
        let interval = max(60, configuration.validationInterval)
        validationTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(interval))
                } catch {
                    return
                }
                guard let self, !Task.isCancelled, activeRecord != nil else { return }

                await validateNow()
            }
        }
    }

    func scheduleTrialExpiration(at expiresAt: Date) {
        expirationTask?.cancel()
        let remaining = expiresAt.timeIntervalSince(now())

        guard remaining > 0 else {
            transitionToDenied(.expired)
            return
        }

        expirationTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(remaining))
            } catch {
                return
            }
            guard let self, !Task.isCancelled, activeRecord == nil else { return }

            if now() >= expiresAt {
                transitionToDenied(.expired)
            }
        }
    }

    func stopTimers() {
        validationTask?.cancel()
        validationTask = nil
        expirationTask?.cancel()
        expirationTask = nil
    }
}

#if DEBUG
    extension LicenseController {
        func setDebugEnforcement(_ enabled: Bool) {
            #if !WINDOWROW_DISTRIBUTION
                defaults.set(enabled, forKey: Self.debugEnforcementKey)
                let wasAllowed = allowsWindowManagement
                isEnforced = enabled
                start()

                if wasAllowed, !allowsWindowManagement {
                    onAccessLost?()
                } else if !wasAllowed, allowsWindowManagement {
                    onAccessGranted?()
                }
            #endif
        }

        func debugSimulateTrial(daysRemaining days: Int) {
            #if !WINDOWROW_DISTRIBUTION
                try? storage.deleteLicense(for: configuration.environment)
                activeRecord = nil
                let elapsed = configuration.trialDuration - TimeInterval(days) * 86400
                let startDate = now().addingTimeInterval(-elapsed)
                try? storage.saveTrialStart(startDate, for: configuration.environment)
                evaluateStoredState(triggerValidation: false)
            #endif
        }

        func debugSimulateExpired() {
            #if !WINDOWROW_DISTRIBUTION
                try? storage.deleteLicense(for: configuration.environment)
                activeRecord = nil
                let startDate = now().addingTimeInterval(-(configuration.trialDuration + 86400))
                try? storage.saveTrialStart(startDate, for: configuration.environment)
                evaluateStoredState(triggerValidation: false)
            #endif
        }

        func debugResetState() {
            #if !WINDOWROW_DISTRIBUTION
                try? storage.deleteLicense(for: configuration.environment)
                try? storage.deleteTrialStart(for: configuration.environment)
                activeRecord = nil
                stopTimers()
                state = isEnforced ? .checking : .bypassed
                onAccessGranted?()
            #endif
        }
    }
#endif
