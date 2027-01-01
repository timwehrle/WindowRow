import Foundation

struct PolarOrganizationID: RawRepresentable, Hashable, Codable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init?(nonEmpty rawValue: String) {
        guard !rawValue.isEmpty else { return nil }

        self.rawValue = rawValue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        rawValue = try container.decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

struct PolarBenefitID: RawRepresentable, Hashable, Codable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init?(nonEmpty rawValue: String) {
        guard !rawValue.isEmpty else { return nil }

        self.rawValue = rawValue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        rawValue = try container.decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

struct PolarActivationID: RawRepresentable, Hashable, Codable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        rawValue = try container.decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

enum PolarEnvironment: String, CaseIterable, Codable, Sendable {
    case production
    case sandbox

    var baseURL: URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = switch self {
        case .production: "api.polar.sh"
        case .sandbox: "sandbox-api.polar.sh"
        }
        return components.url ?? URL(filePath: "/")
    }
}

struct LicenseConfiguration: Equatable, Sendable {
    static let defaultTrialDays = 14
    static let defaultOfflineGraceDays = 14
    static let defaultValidationInterval: TimeInterval = 60 * 60 * 24
    static let defaultMaxActivations = 2

    let environment: PolarEnvironment
    let organizationID: PolarOrganizationID?
    let benefitID: PolarBenefitID?
    let checkoutURL: URL?
    let customerPortalURL: URL?
    let trialDuration: TimeInterval
    let offlineGracePeriod: TimeInterval
    let validationInterval: TimeInterval
    let maxActivations: Int

    init(
        environment: PolarEnvironment,
        organizationID: PolarOrganizationID?,
        benefitID: PolarBenefitID?,
        checkoutURL: URL? = nil,
        customerPortalURL: URL? = nil,
        trialDuration: TimeInterval = TimeInterval(Self.defaultTrialDays) * 60 * 60 * 24,
        offlineGracePeriod: TimeInterval = TimeInterval(Self.defaultOfflineGraceDays) * 60 * 60 * 24,
        validationInterval: TimeInterval = Self.defaultValidationInterval,
        maxActivations: Int = Self.defaultMaxActivations
    ) {
        self.environment = environment
        self.organizationID = organizationID
        self.benefitID = benefitID
        self.checkoutURL = checkoutURL
        self.customerPortalURL = customerPortalURL
        self.trialDuration = trialDuration
        self.offlineGracePeriod = offlineGracePeriod
        self.validationInterval = validationInterval
        self.maxActivations = maxActivations
    }

    var isConfiguredForPolar: Bool {
        organizationID != nil && benefitID != nil
    }

    var missingDistributionKeys: [String] {
        var missing: [String] = []

        if organizationID == nil {
            missing.append("PolarOrganizationID")
        }

        if benefitID == nil {
            missing.append("PolarLicenseBenefitID")
        }

        if checkoutURL == nil {
            missing.append("PolarCheckoutURL")
        }
        return missing
    }

    static func load(
        from bundle: Bundle = .main,
        environment: PolarEnvironment = defaultEnvironment
    ) -> Self {
        let organizationID = PolarOrganizationID(nonEmpty: trimmedInfoValue(forKey: "PolarOrganizationID", in: bundle))
        let benefitID = PolarBenefitID(nonEmpty: trimmedInfoValue(forKey: "PolarLicenseBenefitID", in: bundle))
        let checkoutURL = urlInfoValue(forKey: "PolarCheckoutURL", in: bundle)
        let customerPortalURL = urlInfoValue(forKey: "PolarCustomerPortalURL", in: bundle)

        return Self(
            environment: environment,
            organizationID: organizationID,
            benefitID: benefitID,
            checkoutURL: checkoutURL,
            customerPortalURL: customerPortalURL
        )
    }

    static var defaultEnvironment: PolarEnvironment {
        #if WINDOWROW_DISTRIBUTION
            .production
        #else
            .sandbox
        #endif
    }

    private static func trimmedInfoValue(forKey key: String, in bundle: Bundle) -> String {
        guard let raw = bundle.object(forInfoDictionaryKey: key) as? String else { return "" }

        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.hasPrefix("$("), trimmed.hasSuffix(")") {
            return ""
        }
        return trimmed
    }

    private static func urlInfoValue(forKey key: String, in bundle: Bundle) -> URL? {
        let value = trimmedInfoValue(forKey: key, in: bundle)
        guard !value.isEmpty, let url = URL(string: value), url.scheme != nil else { return nil }

        return url
    }
}
