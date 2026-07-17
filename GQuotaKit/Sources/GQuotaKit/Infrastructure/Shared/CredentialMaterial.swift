import Foundation

/// Resolved access credentials for a probe: token lifecycle only (A1 — no provider extras).
public struct CredentialMaterial: Sendable {
    public let accessToken: String
    /// Evaluated at resolve time against the caller's `now`.
    public let isExpired: Bool
    /// Optional silent refresh; nil means expired tokens map to `.stale` without refresh.
    public let refresh: (@Sendable () async -> String?)?

    public init(
        accessToken: String,
        isExpired: Bool,
        refresh: (@Sendable () async -> String?)? = nil
    ) {
        self.accessToken = accessToken
        self.isExpired = isExpired
        self.refresh = refresh
    }
}

/// Seam for obtaining `CredentialMaterial`. File / Keychain / SQLite / CLI are adapters.
public protocol CredentialMaterialSource: Sendable {
    func resolve(now: Date) async throws -> CredentialMaterial?
}

extension ProbePipeline {
    /// Resolve a usable access token from material (missing → needsAuth; expired+no refresh → stale).
    public static func resolveAccessToken(
        from material: CredentialMaterial?
    ) async -> Result<String, Outcome> {
        await resolveAccessToken(
            accessToken: material?.accessToken,
            isExpired: material?.isExpired ?? false,
            refresh: material?.refresh
        )
    }

    /// Single-step run using material (token lifecycle owned by the credential seam).
    public static func run(
        material: CredentialMaterial?,
        request: @Sendable (String) -> URLRequest,
        client: HTTPClient,
        now: Date,
        policy: HTTPPolicy = .default,
        parse: @Sendable (Data) throws -> [UsageWindow]
    ) async -> Outcome {
        await run(
            accessToken: material?.accessToken,
            isExpired: material?.isExpired ?? false,
            refresh: material?.refresh,
            request: request,
            client: client,
            now: now,
            policy: policy,
            parse: parse
        )
    }
}
