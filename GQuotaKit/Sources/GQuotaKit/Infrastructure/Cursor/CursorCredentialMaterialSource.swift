import Foundation

/// SQLite adapter wrapper: `CursorCredentialSource` → material with optional OAuth refresh.
public struct CursorCredentialMaterialSource: CredentialMaterialSource {
    private let source: CursorCredentialSource
    private let client: HTTPClient

    public init(
        source: CursorCredentialSource = SQLiteCursorCredentialSource(),
        client: HTTPClient = URLSessionHTTPClient()
    ) {
        self.source = source
        self.client = client
    }

    public func resolve(now: Date) async throws -> CredentialMaterial? {
        try load(now: now)?.material
    }

    /// Typed side channel (A1): membership type for period usage labels.
    public func load(now: Date) throws -> (material: CredentialMaterial, membershipType: String?)? {
        guard let credentials = try source.read() else {
            return nil
        }

        let expired = CursorProbe.isExpired(credentials.accessToken, now: now)
        let client = self.client
        let refreshToken = credentials.refreshToken
        let refresh: (@Sendable () async -> String?)? = {
            guard let refreshToken, refreshToken.isEmpty == false else { return nil }
            return { await CursorTokenRefresher(client: client).refresh(refreshToken: refreshToken) }
        }()

        return (
            CredentialMaterial(
                accessToken: credentials.accessToken,
                isExpired: expired,
                refresh: refresh
            ),
            credentials.membershipType
        )
    }
}
