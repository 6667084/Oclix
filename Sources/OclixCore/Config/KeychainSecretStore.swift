import Foundation
import Security

public enum SecretLookupStatus: Equatable, Sendable {
    case found(String)
    case notFound
    case error(OSStatus)
}

public enum SecretAddIfAbsentResult: Equatable, Sendable {
    case added
    case alreadyExists
    case failed(OSStatus)
}

public protocol SecretStoring: Sendable {
    func loadStatus(account: String) -> SecretLookupStatus
    func addSecretIfAbsent(_ secret: String, account: String) -> SecretAddIfAbsentResult
    func saveSecret(_ secret: String, account: String) -> Bool
    func deleteSecret(account: String) -> Bool
}

/// Production macOS Keychain storage bound to `KeychainSecretStore.serviceName`.
public final class SystemKeychainSecretStore: SecretStoring, Sendable {
    public static let shared = SystemKeychainSecretStore()
    public let serviceName: String

    public init(serviceName: String = KeychainSecretStore.serviceName) {
        self.serviceName = serviceName
    }

    public func loadStatus(account: String) -> SecretLookupStatus {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return .notFound
        }
        guard status == errSecSuccess else {
            return .error(status)
        }
        guard let data = item as? Data,
              let secret = String(data: data, encoding: .utf8) else {
            return .error(errSecDecode)
        }
        return .found(secret)
    }

    /// Atomic add-only operation using `SecItemAdd`: never overwrites an existing Keychain entry even under concurrency.
    public func addSecretIfAbsent(_ secret: String, account: String) -> SecretAddIfAbsentResult {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            return .failed(errSecParam)
        }
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status == errSecDuplicateItem {
            return .alreadyExists
        }
        guard status == errSecSuccess else {
            return .failed(status)
        }
        return loadStatus(account: account) == .found(trimmed) ? .added : .failed(errSecIO)
    }

    @discardableResult
    public func saveSecret(_ secret: String, account: String) -> Bool {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return deleteSecret(account: account)
        }
        guard let data = trimmed.data(using: .utf8) else { return false }

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]

        let updateAttrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, updateAttrs as CFDictionary)
        if updateStatus == errSecSuccess {
            return loadStatus(account: account) == .found(trimmed)
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            return addStatus == errSecSuccess && loadStatus(account: account) == .found(trimmed)
        }
        return false
    }

    @discardableResult
    public func deleteSecret(account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

/// Isolated in-memory secret store for unit testing (guarantees tests NEVER touch the user's real macOS Keychain).
public final class InMemorySecretStore: SecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: String] = [:]
    public var simulateSaveFailure = false
    public var simulateReadError: OSStatus? = nil

    public init(initial: [String: String] = [:]) {
        self.entries = initial
    }

    public func loadStatus(account: String) -> SecretLookupStatus {
        lock.lock()
        defer { lock.unlock() }
        if let err = simulateReadError {
            return .error(err)
        }
        if let val = entries[account] {
            return .found(val)
        }
        return .notFound
    }

    public func addSecretIfAbsent(_ secret: String, account: String) -> SecretAddIfAbsentResult {
        lock.lock()
        defer { lock.unlock() }
        if simulateSaveFailure { return .failed(errSecAuthFailed) }
        if let err = simulateReadError { return .failed(err) }
        if entries[account] != nil { return .alreadyExists }
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failed(errSecParam) }
        entries[account] = trimmed
        return .added
    }

    public func saveSecret(_ secret: String, account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if simulateSaveFailure { return false }
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            entries.removeValue(forKey: account)
        } else {
            entries[account] = trimmed
        }
        return true
    }

    public func deleteSecret(account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if simulateSaveFailure { return false }
        entries.removeValue(forKey: account)
        return true
    }
}

/// Origin-bound macOS Keychain storage for optional online translation credentials.
/// Rejects embedded URL credentials (`user:pass@`), query strings, and fragments so secrets never enter `settings.json` or backups.
public enum KeychainSecretStore {
    public static let serviceName = "io.github.6667084.oclix.credentials"

    /// Validates an OpenAI-compatible endpoint URL and returns its normalized origin (`scheme://host[:port]`).
    /// Remote endpoints MUST use HTTPS; plain HTTP is permitted only for explicit loopback hosts.
    /// URLs containing userinfo (`user:pass@`), query parameters (`?api_key=...`), or fragments are strictly rejected.
    public static func validatedOrigin(forEndpoint rawURL: String) -> String? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }

        if components.user != nil || components.password != nil {
            return nil
        }
        if let q = components.query, !q.isEmpty {
            return nil
        }
        if let f = components.fragment, !f.isEmpty {
            return nil
        }

        let isLoopback = isLoopbackHost(host)
        guard scheme == "https" || (scheme == "http" && isLoopback) else {
            return nil
        }

        let formattedHost = (host.contains(":") && !host.hasPrefix("[")) ? "[\(host)]" : host
        if let port = components.port {
            let defaultPort = (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
            return defaultPort ? "\(scheme)://\(formattedHost)" : "\(scheme)://\(formattedHost):\(port)"
        }
        return "\(scheme)://\(formattedHost)"
    }

    public static func isLoopbackHost(_ host: String) -> Bool {
        let lower = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if lower == "localhost" || lower == "localhost." || lower == "::1" || lower == "0:0:0:0:0:0:0:1" {
            return true
        }
        let octets = lower.split(separator: ".", omittingEmptySubsequences: false)
        if octets.count == 4, octets[0] == "127",
           octets.allSatisfy({ UInt8($0) != nil }) {
            return true
        }
        return false
    }

    public static func openAIAccount(forEndpoint rawURL: String) -> String? {
        guard let origin = validatedOrigin(forEndpoint: rawURL) else { return nil }
        return "openai|\(origin)"
    }

    public static func deepLAccount(useFreeAPI: Bool) -> String {
        useFreeAPI ? "deepl|free" : "deepl|pro"
    }

    public static func loadSecretStatus(account: String) -> SecretLookupStatus {
        SystemKeychainSecretStore.shared.loadStatus(account: account)
    }

    public static func loadSecret(account: String) -> String {
        if case .found(let s) = SystemKeychainSecretStore.shared.loadStatus(account: account) {
            return s
        }
        return ""
    }

    @discardableResult
    public static func saveSecret(_ secret: String, account: String) -> Bool {
        SystemKeychainSecretStore.shared.saveSecret(secret, account: account)
    }

    @discardableResult
    public static func deleteSecret(account: String) -> Bool {
        SystemKeychainSecretStore.shared.deleteSecret(account: account)
    }
}
