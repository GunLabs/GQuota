import Foundation

/// File adapter: `~/.gemini/oauth_creds.json` → material with optional refresh hook.
public struct GeminiCredentialSource: CredentialMaterialSource {
    private let reader: CredentialReader
    private let refresher: @Sendable (String) async -> String?

    public init(
        reader: CredentialReader = FileCredentialReader(),
        refresher: (@Sendable (String) async -> String?)? = nil
    ) {
        self.reader = reader
        self.refresher = refresher ?? { refreshToken in
            await GeminiTokenRefresher().refresh(refreshToken: refreshToken)
        }
    }

    public func resolve(now: Date) async throws -> CredentialMaterial? {
        try load(now: now)
    }

    public func load(now: Date) throws -> CredentialMaterial? {
        let data: Data
        do {
            data = try reader.read(relativePath: ".gemini/oauth_creds.json")
        } catch CredentialError.notFound {
            return nil
        }

        guard let oauth = try? JSONDecoder().decode(GeminiOAuth.self, from: data),
              let token = oauth.access_token,
              token.isEmpty == false
        else {
            return nil
        }

        let expired = Self.isExpired(oauth, now: now)
        let refreshToken = oauth.refresh_token
        let refresher = self.refresher
        let refresh: (@Sendable () async -> String?)? = {
            guard let refreshToken, refreshToken.isEmpty == false else { return nil }
            return { await refresher(refreshToken) }
        }()

        return CredentialMaterial(accessToken: token, isExpired: expired, refresh: refresh)
    }

    private static func isExpired(_ oauth: GeminiOAuth, now: Date) -> Bool {
        guard let expiryDate = oauth.expiry_date else { return false }
        return Date(timeIntervalSince1970: expiryDate / 1_000) <= now
    }
}
