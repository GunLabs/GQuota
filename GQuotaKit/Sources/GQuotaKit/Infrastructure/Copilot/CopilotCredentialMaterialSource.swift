import Foundation

/// Composite adapter wrapper: `CopilotTokenSource` → non-expiring material (token already fresh).
public struct CopilotCredentialMaterialSource: CredentialMaterialSource {
    private let tokenSource: any CopilotTokenSource

    public init(tokenSource: any CopilotTokenSource = DefaultCopilotTokenSource()) {
        self.tokenSource = tokenSource
    }

    public func resolve(now: Date) async throws -> CredentialMaterial? {
        guard let token = await tokenSource.token(), token.isEmpty == false else {
            return nil
        }
        return CredentialMaterial(accessToken: token, isExpired: false, refresh: nil)
    }
}
