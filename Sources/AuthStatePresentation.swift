enum AuthStatePresentation {
    static func showsConnected(isAuthenticated: Bool,
                               isTokenExpired: Bool,
                               errorMessage: String?) -> Bool {
        isAuthenticated && !isTokenExpired && errorMessage == nil
    }
}
