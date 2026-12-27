import Foundation

public struct OpenCodeGoProbe: UsageProbe {
    public let providerID: ProviderID = .opencodeGo
    public let displayName = "OpenCode Go"

    private let credentialSource: OpenCodeGoCredentialSource
    private let client: HTTPClient
    private let now: @Sendable () -> Date

    public init(
        credentialSource: OpenCodeGoCredentialSource = DefaultOpenCodeGoCredentialSource(),
        client: HTTPClient = URLSessionHTTPClient(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.credentialSource = credentialSource
        self.client = client
        self.now = now
    }

    public func fetch() async throws -> UsageSnapshot {
        let fetchedAt = now()
        let credentials = try credentialSource.read()
        let material = credentials.map {
            CredentialMaterial(
                accessToken: $0.apiKey,
                isExpired: $0.expiresAt.map { $0 <= fetchedAt } ?? false
            )
        }

        let outcome = await ProbePipeline.run(
            material: material,
            request: Self.usageRequest,
            client: client,
            now: fetchedAt,
            policy: .openCodeGo,
            parse: Self.parse
        )
        return ProbePipeline.snapshot(providerID: providerID, fetchedAt: fetchedAt, from: outcome)
    }

    public static func parse(_ data: Data) throws -> [UsageWindow] {
        try OpenCodeGoUsageMapper.parse(data)
    }

    private static func usageRequest(accessToken: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://opencode.ai/zen/go/v1/usage")!)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("GQuota/1.0", forHTTPHeaderField: "User-Agent")
        return request
    }
}
