import Foundation

enum CredentialSource: String {
    case file = "credentials.json"
    case keychain = "Keychain"
    case environment = "CLAUDE_CODE_OAUTH_TOKEN"
    case none = "Not found"
}

struct OAuthCredentialCandidate {
    let oauth: [String: Any]
    let source: CredentialSource
    let label: String
}

enum CredentialSelection {
    private static func oauthExpiry(_ oauth: [String: Any]) -> Double {
        oauth["expiresAt"] as? Double ?? 0
    }

    private static func hasFreshAccessToken(_ oauth: [String: Any]) -> Bool {
        guard let token = oauth["accessToken"] as? String,
              !token.isEmpty,
              let expiresAt = oauth["expiresAt"] as? Double else { return false }
        return Date(timeIntervalSince1970: expiresAt / 1_000) > Date()
    }

    static func shouldUseFileFastPath(_ oauth: [String: Any], requiresCanonicalCheck: Bool) -> Bool {
        !requiresCanonicalCheck && hasFreshAccessToken(oauth)
    }

    static func freshestCredential(_ candidates: [OAuthCredentialCandidate]) -> OAuthCredentialCandidate? {
        candidates.max {
            oauthExpiry($0.oauth) < oauthExpiry($1.oauth)
        }
    }
}
