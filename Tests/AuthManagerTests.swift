import XCTest

final class AuthManagerTests: XCTestCase {
    func testNormalLoadUsesFreshFileFastPath() {
        let oauth = credential(token: "file", expiresAt: Date().addingTimeInterval(600))

        XCTAssertTrue(
            CredentialSelection.shouldUseFileFastPath(oauth, requiresCanonicalCheck: false)
        )
    }

    func testRetryRequiresCanonicalCredentialCheck() {
        let oauth = credential(token: "file", expiresAt: Date().addingTimeInterval(600))

        XCTAssertFalse(
            CredentialSelection.shouldUseFileFastPath(oauth, requiresCanonicalCheck: true)
        )
    }

    func testFreshestCredentialPrefersNewerKeychainToken() {
        let file = OAuthCredentialCandidate(
            oauth: credential(token: "file", expiresAt: Date().addingTimeInterval(600)),
            source: .file,
            label: "file"
        )
        let keychain = OAuthCredentialCandidate(
            oauth: credential(token: "keychain", expiresAt: Date().addingTimeInterval(1_200)),
            source: .keychain,
            label: "keychain"
        )

        let selected = CredentialSelection.freshestCredential([file, keychain])

        XCTAssertEqual(selected?.oauth["accessToken"] as? String, "keychain")
        XCTAssertEqual(selected?.source, .keychain)
    }

    func testRejectedUnexpiredCredentialDoesNotShowConnected() {
        XCTAssertFalse(
            AuthStatePresentation.showsConnected(
                isAuthenticated: true,
                isTokenExpired: false,
                errorMessage: "Session expired"
            )
        )
    }

    private func credential(token: String, expiresAt: Date) -> [String: Any] {
        [
            "accessToken": token,
            "expiresAt": expiresAt.timeIntervalSince1970 * 1_000
        ]
    }
}
