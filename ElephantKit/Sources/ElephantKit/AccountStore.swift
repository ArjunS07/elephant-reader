import Foundation
import Security

/// The server URL and API token. The URL lives in user defaults (the App
/// Group's on iOS, so the share extension sees it). The token lives in the
/// Keychain, in a shared access group when the app declares one.
///
/// Both group identifiers come from Info.plist (ElephantAppGroup and
/// ElephantKeychainGroup); an app that sets neither uses its own.
public enum AccountStore {
    public static let defaultServer = URL(string: "https://elephant-reader-arjun.fly.dev")!

    private static let serverKey = "server"
    private static let tokenAccount = "api-token"
    private static let service = "elephant"

    public static var appGroup: String? { Bundle.main.object(forInfoDictionaryKey: "ElephantAppGroup") as? String }
    public static var keychainGroup: String? { Bundle.main.object(forInfoDictionaryKey: "ElephantKeychainGroup") as? String }

    public static var defaults: UserDefaults {
        appGroup.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }

    public static var server: URL {
        get {
            if let raw = defaults.string(forKey: serverKey), let url = URL(string: raw) { return url }
            return defaultServer
        }
        set { defaults.set(newValue.absoluteString, forKey: serverKey) }
    }

    public static var token: String? {
        get { readToken() }
        set {
            if let newValue, !newValue.isEmpty { writeToken(newValue) } else { deleteToken() }
        }
    }

    public static var isConfigured: Bool { !(token ?? "").isEmpty }

    /// Accepts "host", "host/path", or a full URL and keeps only the origin,
    /// like the Chrome extension's normalizeServer.
    public static func normalize(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard var parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = parts.host, !host.isEmpty else { return nil }
        parts.path = ""
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }

    // MARK: Keychain

    private static func baseQuery() -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: tokenAccount,
        ]
        if let group = keychainGroup, !group.isEmpty { query[kSecAttrAccessGroup as String] = group }
        return query
    }

    private static func readToken() -> String? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func writeToken(_ token: String) {
        let data = Data(token.utf8)
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(baseQuery() as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery()
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    private static func deleteToken() {
        SecItemDelete(baseQuery() as CFDictionary)
    }

    // MARK: Hand-off from the share extension

    private static let pendingKey = "pendingOpenItem"

    /// An item the share extension or an App Intent saved with "Read now",
    /// for the app to open the next time it is active.
    public static var pendingOpenItem: String? {
        get { defaults.string(forKey: pendingKey) }
        set { defaults.set(newValue, forKey: pendingKey) }
    }
}
