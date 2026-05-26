// AuthManager.swift
// Handles OAuth authentication, credential loading, token refresh, and token persistence

import Foundation
import Combine

// MARK: - Credential source

enum CredentialSource: String {
    case file = "credentials.json"
    case keychain = "Keychain"
    case environment = "CLAUDE_CODE_OAUTH_TOKEN"
    case none = "Not found"
}

// MARK: - Credential location

/// Records *where* the active credential was read from, so that a refreshed
/// token is written back to the exact same place Claude Code reads from.
/// Writing anywhere else creates a divergent "orphan" entry and can strand the
/// CLI with an invalidated (rotated) refresh token.
enum CredentialLocation: Equatable {
    case file(URL)
    /// `account` is the keychain `acct` attribute. Empty string matches the
    /// legacy NULL-account item (`security ... -a ""`).
    case keychain(service: String, account: String)
}

// MARK: - Auth manager

class AuthManager: ObservableObject {

    @Published var isAuthenticated = false
    @Published var credentialSource: CredentialSource = .none
    @Published var subscriptionType: String = ""

    private(set) var accessToken: String?
    private(set) var refreshToken: String?
    private(set) var tokenExpiresAt: Double?

    /// Where the active credential lives. Set on every successful load so that
    /// `persistRefreshedCredentials` targets the same item Claude Code uses.
    private(set) var credentialLocation: CredentialLocation?

    private var credentialsWatcher: DispatchSourceFileSystemObject?

    static let credentialsPath: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/.credentials.json")
    }()

    // MARK: - Credential loading

    /// Apply a parsed `claudeAiOauth` payload to published state (must run on main).
    /// Returns false if the payload has no usable access token.
    @discardableResult
    private func apply(oauth: [String: Any], location: CredentialLocation, source: CredentialSource) -> Bool {
        guard let token = oauth["accessToken"] as? String, !token.isEmpty else { return false }
        accessToken = token
        refreshToken = oauth["refreshToken"] as? String
        tokenExpiresAt = oauth["expiresAt"] as? Double
        subscriptionType = oauth["subscriptionType"] as? String ?? ""
        credentialLocation = location
        credentialSource = source
        isAuthenticated = true
        return true
    }

    /// Read `claudeAiOauth` from the credentials file, or nil if absent/unusable.
    private static func readFileOAuth() -> [String: Any]? {
        guard let root = readFileRoot(credentialsPath),
              let oauth = root["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty
        else { return nil }
        return oauth
    }

    /// Parse a JSON file into its top-level dictionary, or nil if absent/non-JSON.
    private static func readFileRoot(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return json
    }

    func loadCredentials() {
        // 1. File ~/.claude/.credentials.json (preferred when present)
        if let oauth = Self.readFileOAuth() {
            apply(oauth: oauth, location: .file(Self.credentialsPath), source: .file)
            Log.info("Credentials loaded from file (type: \(subscriptionType))")
            return
        }

        // 2. Keychain — resolve the canonical item off the main thread to avoid blocking UI
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let canonical = Self.loadCanonicalKeychainCredential()
            DispatchQueue.main.async {
                guard let self else { return }
                if let canonical {
                    self.apply(oauth: canonical.oauth,
                               location: .keychain(service: canonical.service, account: canonical.account),
                               source: .keychain)
                    Log.info("Credentials loaded from Keychain acct=\(canonical.accountLabel) (type: \(self.subscriptionType))")
                    return
                }

                // 3. Environment variable
                if let envToken = ProcessInfo.processInfo.environment["CLAUDE_CODE_OAUTH_TOKEN"],
                   !envToken.isEmpty {
                    self.accessToken = envToken
                    self.credentialSource = .environment
                    self.credentialLocation = nil
                    self.isAuthenticated = true
                    Log.info("Credentials loaded from environment")
                    return
                }

                self.credentialSource = .none
                self.isAuthenticated = false
                Log.warn("No credentials found")
            }
        }
    }

    // MARK: - Token management

    var tokenNeedsRefresh: Bool {
        guard let expiresAt = tokenExpiresAt else { return true }
        let expiresDate = Date(timeIntervalSince1970: expiresAt / 1000)
        return Date().addingTimeInterval(5 * 60) >= expiresDate
    }

    var tokenExpired: Bool {
        guard let expiresAt = tokenExpiresAt else { return false }
        let expiresDate = Date(timeIntervalSince1970: expiresAt / 1000)
        return Date() >= expiresDate
    }

    /// True when the token has comfortably more than 15 minutes of life left.
    /// Used after re-reading the canonical store to decide whether the CLI has
    /// already refreshed (skip our POST) or not (proceed). The margin is wider
    /// than `tokenNeedsRefresh` so the proactive timer (fires ~10 min out) is not
    /// short-circuited.
    var tokenIsComfortablyFresh: Bool {
        guard let expiresAt = tokenExpiresAt else { return false }
        let expiresDate = Date(timeIntervalSince1970: expiresAt / 1000)
        return Date().addingTimeInterval(15 * 60) < expiresDate
    }

    /// Reload credentials from disk first, then keychain as fallback.
    /// On macOS, Claude Code may store credentials exclusively in keychain
    /// (deleting .credentials.json), so we must check both sources.
    func reloadCredentials(completion: @escaping (Bool) -> Void) {
        let previousToken = accessToken

        // 1. Try file first
        if let oauth = Self.readFileOAuth() {
            apply(oauth: oauth, location: .file(Self.credentialsPath), source: .file)
            if accessToken != previousToken { Log.info("Credentials reloaded from file") }
            completion(true)
            return
        }

        // 2. Fallback to keychain (off main thread)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let canonical = Self.loadCanonicalKeychainCredential()
            DispatchQueue.main.async {
                guard let self else { return }
                if let canonical {
                    self.apply(oauth: canonical.oauth,
                               location: .keychain(service: canonical.service, account: canonical.account),
                               source: .keychain)
                    if self.accessToken != previousToken {
                        Log.info("Credentials reloaded from Keychain acct=\(canonical.accountLabel)")
                    }
                    completion(true)
                } else {
                    Log.warn("No credentials found in file or Keychain")
                    completion(self.isAuthenticated)
                }
            }
        }
    }

    // MARK: - Silent token self-refresh

    private static let oauthTokenURL = URL(string: "https://platform.claude.com/v1/oauth/token")!
    private static let oauthClientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"

    /// Attempt a silent OAuth refresh_token grant, race-safe against the CLI.
    ///
    /// SubMaxxing and the `claude` CLI share one *rotating* refresh token. To
    /// avoid invalidating the CLI's copy:
    ///  1. Re-read the canonical credential first — the CLI may have just rotated
    ///     it; use the freshest stored refresh token, and skip the POST entirely
    ///     if the token is no longer near expiry.
    ///  2. On a successful grant, write the new tokens back to the *same* item we
    ///     read from (verified round-trip) so the CLI picks them up next run.
    ///  3. On failure (e.g. the CLI rotated the token out from under us), re-read
    ///     the canonical store once more and succeed if it now holds a valid token.
    func selfRefreshToken(completion: @escaping (Bool) -> Void) {
        // Step 1: re-read canonical credential (file/keychain) to pick up any CLI rotation.
        reloadCredentials { [weak self] _ in
            guard let self else { completion(false); return }
            guard let rt = self.refreshToken, !rt.isEmpty else {
                Log.warn("selfRefreshToken: no refresh token available")
                completion(false)
                return
            }
            if self.tokenIsComfortablyFresh {
                Log.info("selfRefreshToken: canonical token already fresh (CLI refreshed) — skipping POST")
                completion(true)
                return
            }
            self.performRefreshPOST(refreshToken: rt, completion: completion)
        }
    }

    private func performRefreshPOST(refreshToken rt: String, completion: @escaping (Bool) -> Void) {
        Log.info("selfRefreshToken: attempting refresh_token grant")
        var request = URLRequest(url: Self.oauthTokenURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("claude-code/2.1", forHTTPHeaderField: "User-Agent")
        let body: [String: String] = [
            "grant_type": "refresh_token",
            "refresh_token": rt,
            "client_id": Self.oauthClientID
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else {
            completion(false)
            return
        }
        request.httpBody = bodyData

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }

            if let error {
                Log.error("selfRefreshToken: network error: \(error)")
                DispatchQueue.main.async { self.recoverFromFailedRefresh(completion: completion) }
                return
            }
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let newAccessToken = json["access_token"] as? String, !newAccessToken.isEmpty else {
                let body = data.flatMap { String(data: $0, encoding: .utf8) } ?? "(no body)"
                Log.error("selfRefreshToken: bad response — \(body.prefix(200))")
                DispatchQueue.main.async { self.recoverFromFailedRefresh(completion: completion) }
                return
            }

            let newRefreshToken = json["refresh_token"] as? String ?? rt
            let expiresIn = json["expires_in"] as? Double ?? 3600
            let newExpiresAt = (Date().timeIntervalSince1970 + expiresIn) * 1000

            DispatchQueue.main.async {
                self.accessToken = newAccessToken
                self.refreshToken = newRefreshToken
                self.tokenExpiresAt = newExpiresAt
                self.isAuthenticated = true
                Log.info("selfRefreshToken: success — new token expires in \(Int(expiresIn))s")
                self.persistRefreshedCredentials(
                    accessToken: newAccessToken,
                    refreshToken: newRefreshToken,
                    expiresAt: newExpiresAt
                ) { verified in
                    if !verified {
                        Log.warn("selfRefreshToken: refreshed token could not be persisted to the canonical store — the CLI may still hold the previous token")
                    }
                    completion(true)
                }
            }
        }.resume()
    }

    /// After a failed refresh POST, the CLI may have rotated the shared refresh
    /// token. Re-read the canonical store; if it now holds a valid (unexpired)
    /// token, treat that as success instead of forcing a re-auth.
    private func recoverFromFailedRefresh(completion: @escaping (Bool) -> Void) {
        reloadCredentials { [weak self] _ in
            guard let self else { completion(false); return }
            if !self.tokenExpired, self.accessToken != nil {
                Log.info("selfRefreshToken: recovered — canonical store now holds a valid token (CLI rotated)")
                completion(true)
            } else {
                Log.warn("selfRefreshToken: refresh failed and no valid token in canonical store")
                completion(false)
            }
        }
    }

    /// Write refreshed tokens back to the *same* location the active credential
    /// was read from (`credentialLocation`), preserving all non-token fields, and
    /// verify the write round-trips. Never writes anywhere we didn't read a valid
    /// credential from, so the CLI's canonical entry is never orphaned/corrupted.
    /// `completion(true)` is called only on a verified write.
    private func persistRefreshedCredentials(accessToken: String,
                                             refreshToken: String,
                                             expiresAt: Double,
                                             completion: ((Bool) -> Void)? = nil) {
        let location = credentialLocation
        DispatchQueue.global(qos: .utility).async {
            let verified = Self.writeBack(accessToken: accessToken,
                                          refreshToken: refreshToken,
                                          expiresAt: expiresAt,
                                          location: location)
            if let completion { DispatchQueue.main.async { completion(verified) } }
        }
    }

    /// Persist tokens into `location`, then re-read to confirm. Returns true only
    /// when the re-read yields exactly the access token we wrote.
    private static func writeBack(accessToken: String,
                                  refreshToken: String,
                                  expiresAt: Double,
                                  location: CredentialLocation?) -> Bool {
        guard let location else {
            Log.warn("writeBack: no known credential location — skipping persist")
            return false
        }
        switch location {
        case .keychain(let service, let account):
            let label = account.isEmpty ? "(default)" : account
            var root = readKeychainItem(service: service, account: account) ?? [:]
            var oauth = root["claudeAiOauth"] as? [String: Any] ?? [:]
            oauth["accessToken"] = accessToken
            oauth["refreshToken"] = refreshToken
            oauth["expiresAt"] = Int(expiresAt)
            root["claudeAiOauth"] = oauth
            guard let jsonString = serialize(root) else {
                Log.error("writeBack: failed to serialize keychain JSON")
                return false
            }
            guard runSecurity(["add-generic-password", "-U", "-s", service, "-a", account, "-w", jsonString]) else {
                Log.warn("writeBack: keychain update failed for acct=\(label)")
                return false
            }
            let stored = (readKeychainItem(service: service, account: account)?["claudeAiOauth"] as? [String: Any])?["accessToken"] as? String
            let verified = stored == accessToken
            if verified {
                Log.info("writeBack: keychain acct=\(label) updated and verified")
            } else {
                Log.warn("writeBack: keychain write did NOT verify (acct=\(label))")
            }
            return verified

        case .file(let url):
            var root = readFileRoot(url) ?? [:]
            var oauth = root["claudeAiOauth"] as? [String: Any] ?? [:]
            oauth["accessToken"] = accessToken
            oauth["refreshToken"] = refreshToken
            oauth["expiresAt"] = Int(expiresAt)
            root["claudeAiOauth"] = oauth
            guard let data = try? JSONSerialization.data(withJSONObject: root) else {
                Log.error("writeBack: failed to serialize file JSON")
                return false
            }
            do {
                try data.write(to: url)
            } catch {
                Log.warn("writeBack: file write failed: \(error)")
                return false
            }
            let stored = (readFileRoot(url)?["claudeAiOauth"] as? [String: Any])?["accessToken"] as? String
            let verified = stored == accessToken
            if verified {
                Log.info("writeBack: credentials file updated and verified")
            } else {
                Log.warn("writeBack: file write did NOT verify")
            }
            return verified
        }
    }

    // MARK: - Credentials file watcher

    func startWatchingCredentials() {
        stopWatchingCredentials()

        let path = Self.credentialsPath.path
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            // Small delay to let the file finish writing
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                let wasAuthenticated = self.isAuthenticated
                self.loadCredentials()
                if !wasAuthenticated && self.isAuthenticated {
                    Log.info("Credentials detected via file watcher")
                }
            }
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        credentialsWatcher = source
    }

    private func stopWatchingCredentials() {
        credentialsWatcher?.cancel()
        credentialsWatcher = nil
    }

    deinit {
        stopWatchingCredentials()
    }

    // MARK: - Keychain

    /// The macOS generic-password service Claude Code stores session OAuth under.
    static let keychainService = "Claude Code-credentials"

    /// A resolved Claude Code session credential plus the exact Keychain
    /// coordinates it was read from (so a refresh can be written straight back).
    struct KeychainCredential {
        let oauth: [String: Any]
        let service: String
        let account: String
        let expiresAt: Double
        var accountLabel: String { account.isEmpty ? "(default)" : account }
    }

    /// Resolve the canonical Claude Code session credential from the Keychain.
    ///
    /// Multiple generic-password items can share the service "Claude Code-credentials":
    /// the modern CLI uses `acct=<macOS username>`, while legacy/older installs use a
    /// NULL account. Reading without an account returns an *arbitrary* match — which on
    /// some machines is a stale orphan SubMaxxing itself wrote. We instead read each
    /// known account explicitly, keep those with a usable `claudeAiOauth`, and pick the
    /// one with the greatest `expiresAt` (the freshest). This converges on the CLI's
    /// live item and never picks a stale orphan.
    ///
    /// Note: the per-account `Claude Code-credentials-<hex>` items hold *MCP* OAuth
    /// (`mcpOAuth`), not session auth, so they are intentionally ignored here.
    private static func loadCanonicalKeychainCredential() -> KeychainCredential? {
        // Fast path: canonical account is almost always the macOS username (modern
        // CLI) or empty/NULL (legacy). Reading two items is cheap.
        if let best = bestKeychainCredential(accounts: [NSUserName(), ""]) {
            return best
        }
        // Safety net for non-standard account schemes: enumerate accounts under the
        // service and try those too.
        let extra = enumerateAccounts(forService: keychainService)
            .filter { $0 != NSUserName() && !$0.isEmpty }
        return bestKeychainCredential(accounts: extra)
    }

    /// Read each account under `keychainService`, keep those with a usable
    /// `claudeAiOauth`, and return the freshest by `expiresAt`.
    private static func bestKeychainCredential(accounts: [String]) -> KeychainCredential? {
        accounts
            .compactMap { account -> KeychainCredential? in
                guard let root = readKeychainItem(service: keychainService, account: account),
                      let oauth = root["claudeAiOauth"] as? [String: Any],
                      let token = oauth["accessToken"] as? String, !token.isEmpty
                else { return nil }
                let expiresAt = (oauth["expiresAt"] as? Double) ?? 0
                return KeychainCredential(oauth: oauth, service: keychainService, account: account, expiresAt: expiresAt)
            }
            .max { $0.expiresAt < $1.expiresAt }
    }

    /// Read a generic-password entry by service + account and return its parsed
    /// JSON root, or nil if missing/empty/non-JSON. An empty `account` matches the
    /// legacy NULL-account item.
    static func readKeychainItem(service: String, account: String) -> [String: Any]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", service, "-a", account, "-w"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let rawData = pipe.fileHandleForReading.readDataToEndOfFile()
            guard let trimmed = String(data: rawData, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  let jsonData = trimmed.data(using: .utf8),
                  let json = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
            else { return nil }
            return json
        } catch {
            return nil
        }
    }

    /// Enumerate the `acct` values of generic-password items whose service is
    /// exactly `service`, by parsing metadata-only `security dump-keychain` output
    /// (no password material is read here). NULL accounts are returned as "".
    private static func enumerateAccounts(forService service: String) -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["dump-keychain"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            guard let output = String(data: data, encoding: .utf8) else { return [] }
            // Within a dump-keychain item block the `acct` line precedes the `svce`
            // line. Track the most recent acct and emit it when the matching svce
            // appears.
            var accounts: [String] = []
            var seen: Set<String> = []
            var pendingAccount: String?
            for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
                let s = String(line)
                if s.contains("\"acct\"<blob>=") {
                    pendingAccount = parseAccountLine(s)
                } else if s.contains("\"svce\"<blob>=\"\(service)\"") {
                    let acct = pendingAccount ?? ""
                    if !seen.contains(acct) { seen.insert(acct); accounts.append(acct) }
                    pendingAccount = nil
                }
            }
            return accounts
        } catch {
            return []
        }
    }

    /// Parse an `acct` line from `security dump-keychain`. Forms:
    /// `    "acct"<blob>="jamesheath"` or `    "acct"<blob>=<NULL>`.
    private static func parseAccountLine(_ line: String) -> String {
        if line.contains("<NULL>") { return "" }
        guard let openQuote = line.range(of: "=\"") else { return "" }
        let afterOpen = openQuote.upperBound
        guard let closeQuote = line.range(of: "\"", range: afterOpen..<line.endIndex) else { return "" }
        return String(line[afterOpen..<closeQuote.lowerBound])
    }

    // MARK: - Keychain write helpers

    private static func serialize(_ dict: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Run `/usr/bin/security` with the given arguments; returns true on exit 0.
    private static func runSecurity(_ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = args
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0
        } catch {
            return false
        }
    }
}
