import Foundation

public struct OpenAIProbe: UsageProbe {
    public let providerID: ProviderID = .openai
    public let displayName = "OpenAI"

    private let credentials: CodexCredentialSource
    private let client: HTTPClient
    private let now: @Sendable () -> Date

    public init(
        credentials: CodexCredentialSource = CodexCredentialSource(),
        client: HTTPClient = URLSessionHTTPClient(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.credentials = credentials
        self.client = client
        self.now = now
    }

    /// Back-compat for tests that inject a `CredentialReader`.
    public init(
        credentialReader: CredentialReader,
        client: HTTPClient = URLSessionHTTPClient(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.init(credentials: CodexCredentialSource(reader: credentialReader), client: client, now: now)
    }

    public func fetch() async throws -> UsageSnapshot {
        let fetchedAt = now()
        let bundle = try credentials.load(now: fetchedAt)
        let accountID = bundle?.accountID

        let outcome = await ProbePipeline.run(
            material: bundle?.material,
            request: { token in
                Self.whamUsageRequest(accessToken: token, accountID: accountID)
            },
            client: client,
            now: fetchedAt,
            parse: Self.parse
        )

        return ProbePipeline.snapshot(providerID: providerID, fetchedAt: fetchedAt, from: outcome)
    }

    static func parse(_ data: Data) throws -> [UsageWindow] {
        let dto = try JSONDecoder().decode(OpenAIUsageDTO.self, from: data)
        var windows: [UsageWindow] = []

        if let primary = dto.rateLimit?.primaryWindow {
            windows.append(window(from: primary, label: "5 小时窗口"))
        }

        if let secondary = dto.rateLimit?.secondaryWindow {
            windows.append(window(from: secondary, label: "周限额"))
        }

        for additional in dto.additionalRateLimits ?? [] {
            let limitName = normalizedLimitName(additional.limitName)

            if let primary = additional.rateLimit?.primaryWindow {
                windows.append(window(
                    from: primary,
                    label: "\(limitName) 5 小时窗口",
                    detail: additional.meteredFeature
                ))
            }

            if let secondary = additional.rateLimit?.secondaryWindow {
                windows.append(window(
                    from: secondary,
                    label: "\(limitName) 周限额",
                    detail: additional.meteredFeature
                ))
            }
        }

        return windows
    }

    static func planType(fromAccessToken token: String) -> String? {
        guard let claims = try? JWTDecoder.decodePayload(token) else { return nil }
        return claims["chatgpt_plan_type"] as? String
    }

    static func isExpired(_ token: String, now: Date) -> Bool {
        JWTDecoder.isExpired(token, now: now)
    }

    private static func whamUsageRequest(accessToken: String, accountID: String?) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://chatgpt.com/backend-api/wham/usage")!)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        if let accountID {
            request.setValue(accountID, forHTTPHeaderField: "chatgpt-account-id")
        }
        request.setValue("GQuota/0.1", forHTTPHeaderField: "User-Agent")
        return request
    }

    private static func window(
        from dto: OpenAIUsageDTO.Window,
        label: String,
        detail: String? = nil
    ) -> UsageWindow {
        UsageWindow(
            label: label,
            measure: .usedFraction(dto.usedPercent / 100),
            resetsAt: dto.resetAt.map { Date(timeIntervalSince1970: $0) },
            confidence: .exact,
            detail: detail
        )
    }

    private static func normalizedLimitName(_ limitName: String?) -> String {
        let trimmed = limitName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "附加限额" : trimmed
    }
}
