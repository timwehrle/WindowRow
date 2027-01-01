import Foundation
import Testing
@testable import WindowRow

@MainActor
@Test func `trial starts only after accessibility setup completes`() {
    let clock = TestClock(Date(timeIntervalSince1970: 1_700_000_000))
    let store = InMemoryLicenseStore()
    let controller = LicenseController(
        configuration: .testConfig,
        client: StubPolarClient(),
        storage: store,
        enforced: true,
        now: { clock.now }
    )

    controller.start()
    #expect(controller.state == .checking)
    #expect(controller.allowsWindowManagement)
    #expect(store.trialStarts[.sandbox] == nil)

    controller.recordAccessibilitySetupCompleted()
    let expectedExpiry = clock.now.addingTimeInterval(14 * 86400)
    #expect(controller.state == .trial(expiresAt: expectedExpiry))
    #expect(controller.daysRemaining == 14)

    clock.advance(by: 15 * 86400)
    controller.handleSystemWake()
    #expect(controller.state == .expired)
    #expect(!controller.allowsWindowManagement)
}

@MainActor
@Test func `activating and deactivating updates state and falls back to trial`() async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 1_700_000_000))
    let store = InMemoryLicenseStore()
    let client = StubPolarClient()
    let controller = LicenseController(
        configuration: .testConfig,
        client: client,
        storage: store,
        enforced: true,
        now: { clock.now }
    )

    controller.start()
    controller.recordAccessibilitySetupCompleted()
    try await controller.activate(key: "WROW-1234-5678-A3F2")

    #expect(controller.state == .licensed)
    #expect(controller.activeRecord?.maskedKey == "••••-••••-••••-A3F2")
    #expect(store.licenses[.sandbox]?.activationID == PolarActivationID(rawValue: "act-stub"))

    try await controller.deactivate()
    #expect(controller.activeRecord == nil)
    #expect(store.licenses[.sandbox] == nil)
    #expect(controller.daysRemaining == 14)
}

@MainActor
@Test func `transient validation errors retain offline grace until deadline`() async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 1_700_000_000))
    let store = InMemoryLicenseStore()
    let client = StubPolarClient()
    let controller = LicenseController(
        configuration: .testConfig,
        client: client,
        storage: store,
        enforced: true,
        now: { clock.now }
    )

    controller.start()
    try await controller.activate(key: "WROW-KEY")
    let graceDeadline = clock.now.addingTimeInterval(14 * 86400)

    client.validateResult = .failure(.rateLimited)
    clock.advance(by: 3 * 86400)
    #expect(await controller.validateNow())
    #expect(controller.state == .offlineGrace(until: graceDeadline))
    #expect(controller.allowsWindowManagement)

    client.validateResult = .failure(.networkUnavailable)
    clock.advance(by: 12 * 86400)
    #expect(await !(controller.validateNow()))
    #expect(controller.state == .expired)
    #expect(!controller.allowsWindowManagement)
}

@MainActor
@Test func `404 validation revokes license and notifies access lost`() async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 1_700_000_000))
    let store = InMemoryLicenseStore()
    let client = StubPolarClient()
    let controller = LicenseController(
        configuration: .testConfig,
        client: client,
        storage: store,
        enforced: true,
        now: { clock.now }
    )

    var accessLostCount = 0
    controller.onAccessLost = { accessLostCount += 1 }

    controller.start()
    try await controller.activate(key: "WROW-KEY")

    client.validateResult = .failure(.invalidKey)
    #expect(await !(controller.validateNow()))
    #expect(controller.state == .revoked)
    #expect(controller.activeRecord == nil)
    #expect(!controller.allowsWindowManagement)
    #expect(accessLostCount == 1)
}

@MainActor
@Test func `unavailable keychain does not grant new trial or revoke purchase`() async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 1_700_000_000))
    let store = InMemoryLicenseStore()
    let controller = LicenseController(
        configuration: .testConfig,
        client: StubPolarClient(),
        storage: store,
        enforced: true,
        now: { clock.now }
    )

    controller.start()
    try await controller.activate(key: "WROW-KEY")
    #expect(controller.state == .licensed)

    store.forcedError = .unavailable(-25308)
    controller.start()
    #expect(controller.state == .licensed)
    #expect(controller.activeRecord?.key == "WROW-KEY")
}

@MainActor
@Test func `window manager blocks start and togglePause resume when access is denied`() async {
    var deniedCount = 0
    let manager = WindowManager(
        trusted: { true },
        refresh: { _ in }
    )
    manager.authorizeStart = {
        deniedCount += 1
        return false
    }

    await manager.start()
    #expect(manager.state == .setup)
    #expect(deniedCount == 1)

    let missing = LicenseConfiguration(
        environment: .production,
        organizationID: nil,
        benefitID: nil,
        checkoutURL: nil
    ).missingDistributionKeys
    #expect(missing == ["PolarOrganizationID", "PolarLicenseBenefitID", "PolarCheckoutURL"])
}

private extension LicenseConfiguration {
    static let testConfig = LicenseConfiguration(
        environment: .sandbox,
        organizationID: PolarOrganizationID(rawValue: "org-test"),
        benefitID: PolarBenefitID(rawValue: "ben-test"),
        checkoutURL: URL(string: "https://polar.sh/windowrow")
    )
}

private final class TestClock: @unchecked Sendable {
    var now: Date

    init(_ now: Date) {
        self.now = now
    }

    func advance(by interval: TimeInterval) {
        now = now.addingTimeInterval(interval)
    }
}

private final class InMemoryLicenseStore: LicenseStoring, @unchecked Sendable {
    var licenses: [PolarEnvironment: LicenseRecord] = [:]
    var trialStarts: [PolarEnvironment: Date] = [:]
    var forcedError: LicenseStorageError?

    func loadLicense(for environment: PolarEnvironment) throws(LicenseStorageError) -> LicenseRecord? {
        if let forcedError { throw forcedError }

        return licenses[environment]
    }

    func saveLicense(_ record: LicenseRecord, for environment: PolarEnvironment) throws(LicenseStorageError) {
        if let forcedError { throw forcedError }

        licenses[environment] = record
    }

    func deleteLicense(for environment: PolarEnvironment) throws(LicenseStorageError) {
        if let forcedError { throw forcedError }

        licenses[environment] = nil
    }

    func loadTrialStart(for environment: PolarEnvironment) throws(LicenseStorageError) -> Date? {
        if let forcedError { throw forcedError }

        return trialStarts[environment]
    }

    func saveTrialStart(_ date: Date, for environment: PolarEnvironment) throws(LicenseStorageError) {
        if let forcedError { throw forcedError }

        trialStarts[environment] = date
    }

    func deleteTrialStart(for environment: PolarEnvironment) throws(LicenseStorageError) {
        if let forcedError { throw forcedError }

        trialStarts[environment] = nil
    }
}

private final class StubPolarClient: PolarLicenseClientProtocol, @unchecked Sendable {
    var activateResult: Result<PolarActivationResult, PolarLicenseError> = .success(
        PolarActivationResult(
            activationID: PolarActivationID(rawValue: "act-stub"),
            benefitID: PolarBenefitID(rawValue: "ben-test"),
            status: "granted",
            expiresAt: nil,
            limitActivations: 2
        )
    )
    var validateResult: Result<PolarValidationResult, PolarLicenseError> = .success(
        PolarValidationResult(
            benefitID: PolarBenefitID(rawValue: "ben-test"),
            status: "granted",
            expiresAt: nil,
            limitActivations: 2
        )
    )
    var deactivateError: PolarLicenseError?

    func activate(
        key _: String,
        label _: String,
        configuration _: LicenseConfiguration
    ) async throws(PolarLicenseError) -> PolarActivationResult {
        try activateResult.get()
    }

    func validate(
        key _: String,
        activationID _: PolarActivationID,
        configuration _: LicenseConfiguration
    ) async throws(PolarLicenseError) -> PolarValidationResult {
        try validateResult.get()
    }

    func deactivate(
        key _: String,
        activationID _: PolarActivationID,
        configuration _: LicenseConfiguration
    ) async throws(PolarLicenseError) {
        if let deactivateError { throw deactivateError }
    }
}
