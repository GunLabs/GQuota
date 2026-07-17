import Foundation

public struct CopilotProbe: UsageProbe {
    public let providerID: ProviderID = .copilot
    public let displayName = "Copilot"

    private let credentials: CopilotCredentialMaterialSource
    private let client: HTTPClient
    private let now: @Sendable () -> Date

    public init(
        credentials: CopilotCredentialMaterialSource = CopilotCredentialMaterialSource(),
        client: HTTPClient = URLSessionHTTPClient(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.credentials = credentials
        self.client = client
        self.now = now
    }

    /// Back-compat for tests that inject a `CopilotTokenSource`.
    public init(
        tokenSource: any CopilotTokenSource,
        client: HTTPClient = URLSessionHTTPClient(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.init(
            credentials: CopilotCredentialMaterialSource(tokenSource: tokenSource),
            client: client,
            now: now
        )
    }

    public func fetch() async throws -> UsageSnapshot {
        let fetchedAt = now()
        let material = try await credentials.resolve(now: fetchedAt)

        let outcome = await ProbePipeline.run(
            material: material,
            request: Self.usageRequest,
            client: client,
            now: fetchedAt,
            policy: .copilot,
            parse: Self.parse
        )

        return ProbePipeline.snapshot(providerID: providerID, fetchedAt: fetchedAt, from: outcome)
    }

    public static func parse(_ data: Data) throws -> [UsageWindow] {
        try CopilotUsageMapper.parse(data)
    }

    private static func usageRequest(accessToken: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.github.com/copilot_internal/user")!)
        request.setValue("token \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("vscode/1.96.2", forHTTPHeaderField: "Editor-Version")
        request.setValue("copilot-chat/0.26.7", forHTTPHeaderField: "Editor-Plugin-Version")
        request.setValue("GitHubCopilotChat/0.26.7", forHTTPHeaderField: "User-Agent")
        request.setValue("2025-04-01", forHTTPHeaderField: "X-Github-Api-Version")
        return request
    }
}
