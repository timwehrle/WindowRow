import Foundation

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
    let organizationID: String
    let benefitID: String
    let checkoutURL: URL?
    let customerPortalURL: URL?
    let trialDuration: TimeInterval
    let offlineGracePeriod: TimeInterval
    let validationInterval: TimeInterval
    let maxActivations: Int

    init(
        environment: PolarEnvironment,
        organizationID: String,
        benefitID: String,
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
        !organizationID.isEmpty && !benefitID.isEmpty
    }

    var missingDistributionKeys: [String] {
        var missing: [String] = []

        if organizationID.isEmpty {
            missing.append("PolarOrganizationID")
        }

        if benefitID.isEmpty {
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
        let organizationID = trimmedInfoValue(forKey: "PolarOrganizationID", in: bundle)
        let benefitID = trimmedInfoValue(forKey: "PolarLicenseBenefitID", in: bundle)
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
