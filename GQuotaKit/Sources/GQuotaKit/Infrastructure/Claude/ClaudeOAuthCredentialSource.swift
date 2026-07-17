import Foundation

/// Keychain/file adapter wrapper: raw `ClaudeCredentialSource` → material + subscription side channel.
public struct ClaudeOAuthCredentialSource: CredentialMaterialSource {
    private let source: ClaudeCredentialSource

    public init(source: ClaudeCredentialSource = KeychainClaudeCredentialSource()) {
        self.source = source
    }

    public func resolve(now: Date) async throws -> CredentialMaterial? {
        try load(now: now)?.material
    }

    /// Typed side channel (A1): subscription type for window detail labels.
    public func load(now: Date) throws -> (material: CredentialMaterial, subscriptionType: String?)? {
        guard let data = try source.read(),
              let oauth = try? JSONDecoder().decode(ClaudeCredentials.self, from: data).claudeAiOauth,
              let token = oauth.accessToken,
              token.isEmpty == false
        else {
            return nil
        }

        return (
            CredentialMaterial(
                accessToken: token,
                isExpired: ClaudeProbe.isExpired(oauth, now: now),
                refresh: nil
            ),
            oauth.subscriptionType
        )
    }
}
