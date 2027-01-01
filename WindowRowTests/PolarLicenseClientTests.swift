import Foundation
import Testing
@testable import WindowRow

@Test func `license record derives masked display key`() {
    let record = LicenseRecord(
        key: "WROW-1C28-5B2D-a3f2",
        activationID: PolarActivationID(rawValue: "act-1"),
        activatedAt: Date(timeIntervalSince1970: 1000),
        lastValidatedAt: Date(timeIntervalSince1970: 1000),
        expiresAt: nil
    )
    #expect(record.maskedKey == "••••-••••-••••-A3F2")

    let empty = LicenseRecord(
        key: "----",
        activationID: PolarActivationID(rawValue: "act-2"),
        activatedAt: Date(timeIntervalSince1970: 1000),
        lastValidatedAt: Date(timeIntervalSince1970: 1000),
        expiresAt: nil
    )
    #expect(empty.maskedKey == "••••-••••-••••-••••")
}

@Test func `polar client activates and validates matching benefit`() async throws {
    let config = LicenseConfiguration(
        environment: .sandbox,
        organizationID: PolarOrganizationID(rawValue: "org-123"),
        benefitID: PolarBenefitID(rawValue: "ben-windowrow")
    )
    let client = PolarLicenseClient { request in
        let url = try #require(request.url)

        if url.path.hasSuffix("/activate") {
            let json = """
            {
              "id": "act-999",
              "license_key": {
                "benefit_id": "ben-windowrow",
                "status": "granted",
                "limit_activations": 2,
                "expires_at": null
              }
            }
            """
            let response = try #require(HTTPURLResponse(
                url: url,
                statusCode: 201,
                httpVersion: nil,
                headerFields: nil
            ))
            return (Data(json.utf8), response)
        }

        let json = """
        {
          "benefit_id": "ben-windowrow",
          "status": "granted",
          "limit_activations": 2,
          "expires_at": null
        }
        """
        let response = try #require(HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: nil,
            headerFields: nil
        ))
        return (Data(json.utf8), response)
    }

    let activation = try await client.activate(key: "TEST-KEY", label: "MacBook Pro", configuration: config)
    #expect(activation.activationID == PolarActivationID(rawValue: "act-999"))
    #expect(activation.benefitID == PolarBenefitID(rawValue: "ben-windowrow"))
    #expect(activation.limitActivations == 2)

    let validation = try await client.validate(
        key: "TEST-KEY",
        activationID: activation.activationID,
        configuration: config
    )
    #expect(validation.status == "granted")
    #expect(validation.benefitID == PolarBenefitID(rawValue: "ben-windowrow"))
}

@Test func `polar client rejects license key for another benefit and cleans up activation`() async {
    let config = LicenseConfiguration(
        environment: .sandbox,
        organizationID: PolarOrganizationID(rawValue: "org-123"),
        benefitID: PolarBenefitID(rawValue: "ben-windowrow")
    )
    let recorder = RequestPathRecorder()
    let client = PolarLicenseClient { request in
        let url = try #require(request.url)
        await recorder.record(url.path)

        if url.path.hasSuffix("/activate") {
            let json = """
            {
              "id": "act-wrong",
              "license_key": {
                "benefit_id": "ben-other-product",
                "status": "granted",
                "limit_activations": 2,
                "expires_at": null
              }
            }
            """
            let response = try #require(HTTPURLResponse(
                url: url,
                statusCode: 201,
                httpVersion: nil,
                headerFields: nil
            ))
            return (Data(json.utf8), response)
        }

        let response = try #require(HTTPURLResponse(
            url: url,
            statusCode: 204,
            httpVersion: nil,
            headerFields: nil
        ))
        return (Data(), response)
    }

    await #expect(throws: PolarLicenseError.wrongProduct) {
        try await client.activate(key: "OTHER-KEY", label: "MacBook", configuration: config)
    }
    let paths = await recorder.paths
    #expect(paths.contains { $0.hasSuffix("/deactivate") })
}

@Test func `polar client maps status codes and 403 details accurately`() async {
    let config = LicenseConfiguration(
        environment: .production,
        organizationID: PolarOrganizationID(rawValue: "org-123"),
        benefitID: PolarBenefitID(rawValue: "ben-windowrow")
    )

    func makeClient(status: Int, body: String = "") -> PolarLicenseClient {
        PolarLicenseClient { request in
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: nil,
                headerFields: nil
            ))
            return (Data(body.utf8), response)
        }
    }

    await #expect(throws: PolarLicenseError.activationLimitReached) {
        try await makeClient(status: 403, body: #"{"detail":"License key activation limit reached"}"#)
            .activate(key: "KEY", label: "Mac", configuration: config)
    }
    await #expect(throws: PolarLicenseError.revoked) {
        try await makeClient(status: 403, body: #"{"detail":"License key has been revoked"}"#)
            .activate(key: "KEY", label: "Mac", configuration: config)
    }
    await #expect(throws: PolarLicenseError.expired) {
        try await makeClient(status: 403, body: #"{"detail":"License key is expired"}"#)
            .activate(key: "KEY", label: "Mac", configuration: config)
    }
    await #expect(throws: PolarLicenseError.invalidKey) {
        try await makeClient(status: 404)
            .validate(key: "KEY", activationID: PolarActivationID(rawValue: "act"), configuration: config)
    }
    await #expect(throws: PolarLicenseError.rateLimited) {
        try await makeClient(status: 429)
            .validate(key: "KEY", activationID: PolarActivationID(rawValue: "act"), configuration: config)
    }
    await #expect(throws: PolarLicenseError.serverError(503)) {
        try await makeClient(status: 503)
            .validate(key: "KEY", activationID: PolarActivationID(rawValue: "act"), configuration: config)
    }
    #expect(PolarLicenseError.rateLimited.isTransient)
    #expect(PolarLicenseError.serverError(500).isTransient)
    #expect(PolarLicenseError.networkUnavailable.isTransient)
    #expect(!PolarLicenseError.invalidKey.isTransient)
    #expect(!PolarLicenseError.wrongProduct.isTransient)
}

private actor RequestPathRecorder {
    private(set) var paths: [String] = []

    func record(_ path: String) {
        paths.append(path)
    }
}
