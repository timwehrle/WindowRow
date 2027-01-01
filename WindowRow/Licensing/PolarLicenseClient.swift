import Foundation
import os

struct PolarActivationResult: Equatable, Sendable {
    let activationID: PolarActivationID
    let benefitID: PolarBenefitID
    let status: String
    let expiresAt: Date?
    let limitActivations: Int?
}

struct PolarValidationResult: Equatable, Sendable {
    let benefitID: PolarBenefitID
    let status: String
    let expiresAt: Date?
    let limitActivations: Int?
}

enum PolarLicenseError: Error, Equatable, LocalizedError, Sendable {
    case activationLimitReached
    case expired
    case forbidden(String)
    case invalidKey
    case invalidResponse
    case networkUnavailable
    case notConfigured
    case rateLimited
    case revoked
    case serverError(Int)
    case wrongProduct

    var isTransient: Bool {
        switch self {
        case .networkUnavailable, .rateLimited, .serverError:
            true
        case .activationLimitReached, .expired, .forbidden, .invalidKey, .invalidResponse, .notConfigured, .revoked,
             .wrongProduct:
            false
        }
    }

    var errorDescription: String? {
        switch self {
        case .activationLimitReached:
            "This license key has reached its maximum number of activated Macs. Deactivate another Mac first."
        case .expired:
            "This license key has expired."
        case let .forbidden(detail):
            detail.isEmpty ? "This license key cannot be activated." : detail
        case .invalidKey:
            "The license key could not be found or is no longer valid."
        case .invalidResponse:
            "Received an unexpected response from the licensing server."
        case .networkUnavailable:
            "Unable to reach the licensing server. Check your internet connection and try again."
        case .notConfigured:
            "Licensing is not configured for this build."
        case .rateLimited:
            "Too many licensing requests. Please try again in a moment."
        case .revoked:
            "This license key has been revoked."
        case let .serverError(code):
            "The licensing server returned an error (HTTP \(code)). Please try again later."
        case .wrongProduct:
            "This license key is for a different product and cannot unlock Window Row."
        }
    }
}

protocol PolarLicenseClientProtocol: Sendable {
    func activate(
        key: String,
        label: String,
        configuration: LicenseConfiguration
    ) async throws(PolarLicenseError) -> PolarActivationResult

    func validate(
        key: String,
        activationID: PolarActivationID,
        configuration: LicenseConfiguration
    ) async throws(PolarLicenseError) -> PolarValidationResult

    func deactivate(
        key: String,
        activationID: PolarActivationID,
        configuration: LicenseConfiguration
    ) async throws(PolarLicenseError)
}

struct PolarLicenseClient: PolarLicenseClientProtocol {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private static let logger = Logger(subsystem: "timwehrle.WindowRow", category: "Licensing")

    private let transport: Transport

    init(session: URLSession = .shared) {
        transport = { request in
            try await session.data(for: request)
        }
    }

    init(transport: @escaping Transport) {
        self.transport = transport
    }

    func activate(
        key: String,
        label: String,
        configuration: LicenseConfiguration
    ) async throws(PolarLicenseError) -> PolarActivationResult {
        guard let organizationID = configuration.organizationID,
              let benefitID = configuration.benefitID
        else {
            throw .notConfigured
        }

        let payload = ActivateRequest(
            key: key,
            organizationID: organizationID,
            label: label
        )
        let (data, statusCode) = try await performPost(
            path: "/v1/customer-portal/license-keys/activate",
            body: payload,
            environment: configuration.environment
        )

        guard (200 ... 299).contains(statusCode) else {
            throw mapError(statusCode: statusCode, data: data, isActivation: true)
        }

        let decoded: ActivateResponse
        do {
            decoded = try Self.makeDecoder().decode(ActivateResponse.self, from: data)
        } catch {
            Self.logger.error("Failed to decode Polar activation response: \(error.localizedDescription)")
            throw .invalidResponse
        }

        guard decoded.licenseKey.benefitID == benefitID else {
            // Release the accidental activation slot for the unrelated product on a best-effort basis.
            try? await deactivate(
                key: key,
                activationID: decoded.id,
                configuration: configuration
            )
            throw .wrongProduct
        }

        return PolarActivationResult(
            activationID: decoded.id,
            benefitID: decoded.licenseKey.benefitID,
            status: decoded.licenseKey.status,
            expiresAt: decoded.licenseKey.expiresAt,
            limitActivations: decoded.licenseKey.limitActivations
        )
    }

    func validate(
        key: String,
        activationID: PolarActivationID,
        configuration: LicenseConfiguration
    ) async throws(PolarLicenseError) -> PolarValidationResult {
        guard let organizationID = configuration.organizationID,
              let benefitID = configuration.benefitID
        else {
            throw .notConfigured
        }

        let payload = ValidateRequest(
            key: key,
            organizationID: organizationID,
            activationID: activationID
        )
        let (data, statusCode) = try await performPost(
            path: "/v1/customer-portal/license-keys/validate",
            body: payload,
            environment: configuration.environment
        )

        guard (200 ... 299).contains(statusCode) else {
            throw mapError(statusCode: statusCode, data: data, isActivation: false)
        }

        let decoded: ValidateResponse
        do {
            decoded = try Self.makeDecoder().decode(ValidateResponse.self, from: data)
        } catch {
            Self.logger.error("Failed to decode Polar validation response: \(error.localizedDescription)")
            throw .invalidResponse
        }

        guard decoded.benefitID == benefitID else {
            throw .wrongProduct
        }

        if decoded.status != "granted" {
            throw .revoked
        }

        return PolarValidationResult(
            benefitID: decoded.benefitID,
            status: decoded.status,
            expiresAt: decoded.expiresAt,
            limitActivations: decoded.limitActivations
        )
    }

    func deactivate(
        key: String,
        activationID: PolarActivationID,
        configuration: LicenseConfiguration
    ) async throws(PolarLicenseError) {
        guard let organizationID = configuration.organizationID,
              configuration.benefitID != nil
        else {
            throw .notConfigured
        }

        let payload = DeactivateRequest(
            key: key,
            organizationID: organizationID,
            activationID: activationID
        )
        let (data, statusCode) = try await performPost(
            path: "/v1/customer-portal/license-keys/deactivate",
            body: payload,
            environment: configuration.environment
        )

        // Treat 404 as already deactivated on Polar.
        if (200 ... 299).contains(statusCode) || statusCode == 404 {
            return
        }

        throw mapError(statusCode: statusCode, data: data, isActivation: false)
    }

    private func performPost(
        path: String,
        body: some Encodable,
        environment: PolarEnvironment
    ) async throws(PolarLicenseError) -> (Data, Int) {
        let url = environment.baseURL.appendingPathComponent(path)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15

        do {
            request.httpBody = try JSONEncoder().encode(body)
        } catch {
            throw .invalidResponse
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            throw .networkUnavailable
        }

        guard let http = response as? HTTPURLResponse else {
            throw .invalidResponse
        }

        return (data, http.statusCode)
    }

    private func mapError(statusCode: Int, data: Data, isActivation: Bool) -> PolarLicenseError {
        let detail = extractErrorDetail(from: data)

        switch statusCode {
        case 403:
            if isActivation {
                return classifyForbidden(detail: detail)
            }
            return .revoked

        case 404:
            return .invalidKey

        case 429:
            return .rateLimited

        case 500 ... 599:
            return .serverError(statusCode)

        default:
            return .forbidden(detail)
        }
    }

    private func classifyForbidden(detail: String) -> PolarLicenseError {
        let normalized = detail.lowercased()

        if normalized.contains("limit") || normalized.contains("activation") || normalized.contains("maximum") {
            return .activationLimitReached
        }

        if normalized.contains("expired") {
            return .expired
        }

        if normalized.contains("revoked") || normalized.contains("disabled") {
            return .revoked
        }
        return .forbidden(detail)
    }

    private func extractErrorDetail(from data: Data) -> String {
        guard !data.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return "" }

        if let detail = json["detail"] as? String {
            return detail
        }

        if let message = json["message"] as? String {
            return message
        }

        if let error = json["error"] as? String {
            return error
        }
        return ""
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

            if let date = fractional.date(from: string) {
                return date
            }

            let standard = ISO8601DateFormatter()
            standard.formatOptions = [.withInternetDateTime]

            if let date = standard.date(from: string) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO-8601 date: \(string)"
            )
        }
        return decoder
    }
}

private struct ActivateRequest: Encodable {
    let key: String
    let organizationID: PolarOrganizationID
    let label: String

    enum CodingKeys: String, CodingKey {
        case key
        case label
        case organizationID = "organization_id"
    }
}

private struct ValidateRequest: Encodable {
    let key: String
    let organizationID: PolarOrganizationID
    let activationID: PolarActivationID

    enum CodingKeys: String, CodingKey {
        case activationID = "activation_id"
        case key
        case organizationID = "organization_id"
    }
}

private struct DeactivateRequest: Encodable {
    let key: String
    let organizationID: PolarOrganizationID
    let activationID: PolarActivationID

    enum CodingKeys: String, CodingKey {
        case activationID = "activation_id"
        case key
        case organizationID = "organization_id"
    }
}

private struct ActivateResponse: Decodable {
    let id: PolarActivationID
    let licenseKey: LicenseKeyPayload

    enum CodingKeys: String, CodingKey {
        case id
        case licenseKey = "license_key"
    }
}

private struct LicenseKeyPayload: Decodable {
    let benefitID: PolarBenefitID
    let status: String
    let expiresAt: Date?
    let limitActivations: Int?

    enum CodingKeys: String, CodingKey {
        case benefitID = "benefit_id"
        case expiresAt = "expires_at"
        case limitActivations = "limit_activations"
        case status
    }
}

private struct ValidateResponse: Decodable {
    let benefitID: PolarBenefitID
    let status: String
    let expiresAt: Date?
    let limitActivations: Int?

    enum CodingKeys: String, CodingKey {
        case benefitID = "benefit_id"
        case expiresAt = "expires_at"
        case limitActivations = "limit_activations"
        case status
    }
}
