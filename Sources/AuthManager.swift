// AuthManager.swift
// Handles OAuth authentication and credential loading

import Foundation
import Combine

// MARK: - Auth manager

class AuthManager: ObservableObject {

    @Published var isAuthenticated = false
    @Published var credentialSource: CredentialSource = .none
    @Published var subscriptionType: String = ""

    private(set) var accessToken: String?
    private(set) var tokenExpiresAt: Double?

    private var credentialsWatcher: DispatchSourceFileSystemObject?

    // OAuth refresh is intentionally NOT done by this app. Claude Code owns
    // the single-use refresh-token cycle; consuming it here makes the CLI's
    // in-memory copy stale and forces the user to sign in again.

    static let credentialsPath: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/.credentials.json")
    }()

    // MARK: - Credential loading

    /// Apply a parsed `claudeAiOauth` payload to published state (must run on main).
    /// Returns false if the payload has no usable access token.
    @discardableResult
    private func apply(oauth: [String: Any], source: CredentialSource) -> Bool {
        guard let token = oauth["accessToken"] as? String, !token.isEmpty else { return false }
        accessToken = token
        tokenExpiresAt = oauth["expiresAt"] as? Double
        subscriptionType = oauth["subscriptionType"] as? String ?? ""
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
        resolveCredentials(requiresCanonicalCheck: false) { _ in }
    }

    /// Resolve the freshest credential instead of pinning the app to a stale
    /// credentials file after Claude Code has refreshed only its Keychain item.
    private func resolveCredentials(requiresCanonicalCheck: Bool,
                                    completion: @escaping (Bool) -> Void) {
        let previousToken = accessToken
        let fileOAuth = Self.readFileOAuth()

        if let fileOAuth,
           CredentialSelection.shouldUseFileFastPath(
               fileOAuth,
               requiresCanonicalCheck: requiresCanonicalCheck
           ),
           apply(oauth: fileOAuth, source: .file) {
            if accessToken != previousToken {
                Log.info("Credentials loaded from file (type: \(subscriptionType))")
            }
            completion(true)
            return
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let canonical = Self.loadCanonicalKeychainCredential()
            DispatchQueue.main.async {
                guard let self else { return }

                let candidates: [OAuthCredentialCandidate] = [
                    canonical.map {
                        OAuthCredentialCandidate(
                            oauth: $0.oauth,
                            source: .keychain,
                            label: "Keychain acct=\($0.accountLabel)"
                        )
                    },
                    fileOAuth.map {
                        OAuthCredentialCandidate(oauth: $0, source: .file, label: "file")
                    }
                ].compactMap { $0 }

                if let best = CredentialSelection.freshestCredential(candidates),
                   self.apply(oauth: best.oauth, source: best.source) {
                    if self.accessToken != previousToken {
                        Log.info("Credentials loaded from \(best.label) (type: \(self.subscriptionType))")
                    }
                    completion(true)
                    return
                }

                if let envToken = ProcessInfo.processInfo.environment["CLAUDE_CODE_OAUTH_TOKEN"],
                   !envToken.isEmpty {
                    self.accessToken = envToken
                    self.credentialSource = .environment
                    self.isAuthenticated = true
                    Log.info("Credentials loaded from environment")
                    completion(true)
                    return
                }

                Log.warn("No credentials found")
                if previousToken == nil {
                    self.credentialSource = .none
                    self.isAuthenticated = false
                }
                completion(self.isAuthenticated)
            }
        }
    }

    // MARK: - Token management

    var tokenExpired: Bool {
        guard let expiresAt = tokenExpiresAt else { return false }
        let expiresDate = Date(timeIntervalSince1970: expiresAt / 1000)
        return Date() >= expiresDate
    }

    /// Reload credentials, preferring whichever source has the longest-lived token.
    func reloadCredentials(completion: @escaping (Bool) -> Void) {
        resolveCredentials(requiresCanonicalCheck: true, completion: completion)
    }

    // There is no silent OAuth `refresh_token` grant here on purpose. When the
    // access token expires, reload from disk/Keychain in case Claude Code has
    // refreshed it; otherwise ask the user to run `claude auth login`.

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

    /// A resolved Claude Code session credential and its Keychain account label.
    struct KeychainCredential {
        let oauth: [String: Any]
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
                return KeychainCredential(oauth: oauth, account: account, expiresAt: expiresAt)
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

}
