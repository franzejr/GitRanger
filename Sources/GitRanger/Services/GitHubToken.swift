import Foundation
import Security

enum GitHubToken {
    // Only the account label travels through repo preferences and cache keys.
    static let loginKey = "githubPATLogin"
    static let prefix = "PAT @"

    enum Failure: LocalizedError {
        case missing, invalid, storage, differentAccount

        var errorDescription: String? {
            switch self {
            case .missing: "Token unavailable. Check Settings → Accounts or choose a GitHub CLI account."
            case .invalid: "Could not verify the token. Check the token, GitHub CLI and network."
            case .storage: "Could not update the GitHub token in Keychain."
            case .differentAccount: "Remove the previous token before saving a different account."
            }
        }
    }

    static func login(for account: String?) -> String? {
        guard let account, account.hasPrefix(prefix) else { return account }
        return String(account.dropFirst(prefix.count))
    }

    static func environment(_ base: [String: String], token: String) throws -> [String: String] {
        guard !token.isEmpty, !token.contains(where: { $0.isWhitespace || $0.isNewline }),
              !token.utf8.contains(0) else { throw Failure.invalid }
        var env = base
        env["GH_TOKEN"] = token
        env["GITHUB_TOKEN"] = nil
        env["GH_HOST"] = "github.com"
        env["GH_DEBUG"] = nil
        env["DEBUG"] = nil
        env["GH_PROMPT_DISABLED"] = "1"
        return env
    }

    private static func query(_ login: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.gitranger.github.pat",
            kSecAttrAccount as String: login
        ]
    }

    static func read(login: String) throws -> String {
        var search = query(login)
        search[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let token = String(data: data, encoding: .utf8),
              !token.isEmpty else { throw Failure.missing }
        return token
    }

    static func store(_ token: String, login: String) throws {
        let key = query(login)
        let values = [kSecValueData as String: Data(token.utf8)]
        let status = SecItemUpdate(key as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            let entry = key.merging(values) { _, value in value }
            guard SecItemAdd(entry as CFDictionary, nil) == errSecSuccess else { throw Failure.storage }
        } else if status != errSecSuccess {
            throw Failure.storage
        }
    }

    static func remove(login: String) throws {
        let status = SecItemDelete(query(login) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.storage }
    }
}
