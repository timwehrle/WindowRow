import Foundation
import Security

struct LicenseRecord: Codable, Equatable, Sendable {
    let key: String
    let activationID: PolarActivationID
    let activatedAt: Date
    var lastValidatedAt: Date
    var expiresAt: Date?

    var maskedKey: String {
        let visible = key.filter { $0.isLetter || $0.isNumber }
        let suffix = String(visible.suffix(4)).uppercased()

        if suffix.isEmpty {
            return "••••-••••-••••-••••"
        }
        return "••••-••••-••••-\(suffix)"
    }
}

enum LicenseStorageError: Error, Equatable, Sendable {
    case decodingFailed
    case encodingFailed
    case unavailable(OSStatus)
}

protocol LicenseStoring: Sendable {
    func loadLicense(for environment: PolarEnvironment) throws(LicenseStorageError) -> LicenseRecord?
    func saveLicense(_ record: LicenseRecord, for environment: PolarEnvironment) throws(LicenseStorageError)
    func deleteLicense(for environment: PolarEnvironment) throws(LicenseStorageError)

    func loadTrialStart(for environment: PolarEnvironment) throws(LicenseStorageError) -> Date?
    func saveTrialStart(_ date: Date, for environment: PolarEnvironment) throws(LicenseStorageError)
    func deleteTrialStart(for environment: PolarEnvironment) throws(LicenseStorageError)
}

struct KeychainLicenseStore: LicenseStoring {
    let service: String

    init(service: String = "timwehrle.WindowRow.licensing") {
        self.service = service
    }

    func loadLicense(for environment: PolarEnvironment) throws(LicenseStorageError) -> LicenseRecord? {
        guard let data = try readData(account: licenseAccount(for: environment)) else { return nil }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(LicenseRecord.self, from: data)
        } catch {
            throw .decodingFailed
        }
    }

    func saveLicense(_ record: LicenseRecord, for environment: PolarEnvironment) throws(LicenseStorageError) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data: Data
        do {
            data = try encoder.encode(record)
        } catch {
            throw .encodingFailed
        }
        try writeData(data, account: licenseAccount(for: environment))
    }

    func deleteLicense(for environment: PolarEnvironment) throws(LicenseStorageError) {
        try deleteData(account: licenseAccount(for: environment))
    }

    func loadTrialStart(for environment: PolarEnvironment) throws(LicenseStorageError) -> Date? {
        guard let data = try readData(account: trialAccount(for: environment)) else { return nil }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(Date.self, from: data)
        } catch {
            throw .decodingFailed
        }
    }

    func saveTrialStart(_ date: Date, for environment: PolarEnvironment) throws(LicenseStorageError) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data: Data
        do {
            data = try encoder.encode(date)
        } catch {
            throw .encodingFailed
        }
        try writeData(data, account: trialAccount(for: environment))
    }

    func deleteTrialStart(for environment: PolarEnvironment) throws(LicenseStorageError) {
        try deleteData(account: trialAccount(for: environment))
    }

    private func licenseAccount(for environment: PolarEnvironment) -> String {
        "license.\(environment.rawValue)"
    }

    private func trialAccount(for environment: PolarEnvironment) -> String {
        "trialStart.\(environment.rawValue)"
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    private func readData(account: String) throws(LicenseStorageError) -> Data? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        if status == errSecItemNotFound {
            return nil
        }

        guard status == errSecSuccess else {
            throw .unavailable(status)
        }
        guard let data = result as? Data else {
            throw .decodingFailed
        }

        return data
    }

    private func writeData(_ data: Data, account: String) throws(LicenseStorageError) {
        let query = baseQuery(account: account)
        let attributes: [String: Any] = [
            kSecValueData as String: data
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)

        if updateStatus == errSecSuccess {
            return
        }

        if updateStatus != errSecItemNotFound {
            throw .unavailable(updateStatus)
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)

        guard addStatus == errSecSuccess else {
            throw .unavailable(addStatus)
        }
    }

    private func deleteData(account: String) throws(LicenseStorageError) {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)

        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw .unavailable(status)
        }
    }
}
