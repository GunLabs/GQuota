import Foundation

/// File adapter: `~/.codex/auth.json` → material + typed account id side channel.
public struct CodexCredentialSource: CredentialMaterialSource {
    private let reader: CredentialReader

    public init(reader: CredentialReader = FileCredentialReader()) {
        self.reader = reader
    }

    public func resolve(now: Date) async throws -> CredentialMaterial? {
        try load(now: now)?.material
    }

    /// Typed side channel (A1): account id for wham headers, same read as material.
    public func load(now: Date) throws -> (material: CredentialMaterial, accountID: String?)? {
        let data: Data
        do {
            data = try reader.read(relativePath: ".codex/auth.json")
        } catch CredentialError.notFound {
            return nil
        }

        guard let auth = try? JSONDecoder().decode(CodexAuth.self, from: data),
              let token = auth.tokens.accessToken,
              token.isEmpty == false
        else {
            return nil
        }

        return (
            CredentialMaterial(
                accessToken: token,
                isExpired: OpenAIProbe.isExpired(token, now: now),
                refresh: nil
            ),
            auth.tokens.accountID
        )
    }
}
