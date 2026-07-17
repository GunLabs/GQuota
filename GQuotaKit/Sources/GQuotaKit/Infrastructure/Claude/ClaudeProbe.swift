import Foundation

public struct ClaudeProbe: UsageProbe {
    public let providerID: ProviderID = .claude
    public let displayName = "Claude"

    private let credentials: ClaudeOAuthCredentialSource
    private let client: HTTPClient
    private let now: @Sendable () -> Date
    private let userAgent: String

    public init(
        credentials: ClaudeOAuthCredentialSource = ClaudeOAuthCredentialSource(),
        client: HTTPClient = URLSessionHTTPClient(),
        now: @escaping @Sendable () -> Date = Date.init,
        userAgent: String = "claude-code/1.0.0"
    ) {
        self.credentials = credentials
        self.client = client
        self.now = now
        self.userAgent = userAgent
    }

    /// Back-compat for tests that inject a raw `ClaudeCredentialSource`.
    public init(
        credentialSource: ClaudeCredentialSource,
        client: HTTPClient = URLSessionHTTPClient(),
        now: @escaping @Sendable () -> Date = Date.init,
        userAgent: String = "claude-code/1.0.0"
    ) {
        self.init(
            credentials: ClaudeOAuthCredentialSource(source: credentialSource),
            client: client,
            now: now,
            userAgent: userAgent
        )
    }

    public func fetch() async throws -> UsageSnapshot {
        let fetchedAt = now()
        let bundle = try credentials.load(now: fetchedAt)
        let subscriptionType = bundle?.subscriptionType
        let agent = userAgent

        let outcome = await ProbePipeline.run(
            material: bundle?.material,
            request: { token in Self.usageRequest(accessToken: token, userAgent: agent) },
            client: client,
            now: fetchedAt,
            parse: { try Self.parse($0, subscriptionType: subscriptionType) }
        )

        return ProbePipeline.snapshot(providerID: providerID, fetchedAt: fetchedAt, from: outcome)
    }

    static func parse(_ data: Data, subscriptionType: String?) throws -> [UsageWindow] {
        let dto = try JSONDecoder().decode(ClaudeUsageDTO.self, from: data)
        var windows: [UsageWindow] = []

        func append(_ window: ClaudeUsageDTO.Window?, label: String, detail: String?) {
            guard let window else { return }
            windows.append(UsageWindow(
                label: label,
                measure: .usedFraction(window.utilization / 100),
                resetsAt: ISO8601Timestamp.parse(window.resetsAt),
                confidence: .exact,
                detail: detail
            ))
        }

        append(dto.fiveHour, label: "5 小时窗口", detail: subscriptionType.map { $0.capitalized })
        append(dto.sevenDay, label: "周限额", detail: nil)
        append(dto.sevenDayOpus, label: "周限额 · Opus", detail: nil)
        append(dto.sevenDaySonnet, label: "周限额 · Sonnet", detail: nil)

        if let extra = dto.extraUsage, extra.isEnabled == true, let utilization = extra.utilization {
            windows.append(UsageWindow(
                label: "额外用量",
                measure: .usedFraction(utilization / 100),
                resetsAt: nil,
                confidence: .exact,
                detail: nil
            ))
        }

        return windows
    }

    /// Back-compat alias; prefer `ISO8601Timestamp.parse`.
    static func parseISO8601(_ string: String?) -> Date? {
        ISO8601Timestamp.parse(string)
    }

    static func isExpired(_ oauth: ClaudeCredentials.OAuth, now: Date) -> Bool {
        guard let expiresAt = oauth.expiresAt else { return false }
        return Date(timeIntervalSince1970: expiresAt / 1_000) <= now
    }

    private static func usageRequest(accessToken: String, userAgent: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }
}
