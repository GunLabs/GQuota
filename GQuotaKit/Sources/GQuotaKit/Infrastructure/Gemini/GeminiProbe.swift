import Foundation

public struct GeminiProbe: UsageProbe {
    public let providerID: ProviderID = .gemini
    public let displayName = "Gemini"

    private let credentials: GeminiCredentialSource
    private let client: HTTPClient
    private let now: @Sendable () -> Date

    public init(
        credentials: GeminiCredentialSource = GeminiCredentialSource(),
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
        self.init(
            credentials: GeminiCredentialSource(reader: credentialReader),
            client: client,
            now: now
        )
    }

    public func fetch() async throws -> UsageSnapshot {
        let fetchedAt = now()
        let material = try credentials.load(now: fetchedAt)

        let tokenResult = await ProbePipeline.resolveAccessToken(from: material)
        let effectiveToken: String
        switch tokenResult {
        case .success(let token):
            effectiveToken = token
        case .failure(let outcome):
            return ProbePipeline.snapshot(providerID: providerID, fetchedAt: fetchedAt, from: outcome)
        }

        // Step 1: loadCodeAssist → project (provider-specific intermediate).
        let loadData: Data
        let loadResponse: HTTPURLResponse
        do {
            (loadData, loadResponse) = try await client.send(Self.loadCodeAssistRequest(accessToken: effectiveToken))
        } catch {
            return ProbePipeline.snapshot(providerID: providerID, fetchedAt: fetchedAt, from: .stale)
        }

        guard (200..<300).contains(loadResponse.statusCode),
              let project = try? Self.project(from: loadData),
              project.isEmpty == false
        else {
            return ProbePipeline.snapshot(
                providerID: providerID,
                fetchedAt: fetchedAt,
                from: .unavailable(reason: "需配置 GCP 项目")
            )
        }

        // Step 2: retrieveUserQuota via shared status mapping.
        let outcome = await ProbePipeline.execute(
            token: effectiveToken,
            request: { token in Self.retrieveUserQuotaRequest(accessToken: token, project: project) },
            client: client,
            now: fetchedAt,
            policy: .geminiQuota,
            parse: Self.parse
        )

        return ProbePipeline.snapshot(providerID: providerID, fetchedAt: fetchedAt, from: outcome)
    }

    static func parse(_ data: Data) throws -> [UsageWindow] {
        let dto = try JSONDecoder().decode(GeminiQuotaDTO.self, from: data)
        let formatter = ISO8601DateFormatter()

        return dto.buckets.map { bucket in
            UsageWindow(
                label: bucket.modelId,
                measure: .remainingFraction(bucket.remainingFraction),
                resetsAt: bucket.resetTime.flatMap { formatter.date(from: $0) },
                confidence: .exact,
                detail: nil
            )
        }
    }

    // dummy-100% 二级启发式（「全 bucket remainingFraction==1.0 即假数据」）已移除：
    // 它会把「当天还没用过 Gemini 的合法新用户」误报成 unavailable。
    // 真正的 dummy 风险（拿不到 project）由 fetch() 的 project 一级防线兜住
    // （空/缺 project → .unavailable("需配置 GCP 项目")）。决定见 spec 第 5.3 节。

    private static func project(from data: Data) throws -> String? {
        let dto = try JSONDecoder().decode(GeminiLoadCodeAssistDTO.self, from: data)
        return dto.cloudaicompanionProject?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func loadCodeAssistRequest(accessToken: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(#"{"metadata":{"ideType":"GEMINI_CLI","pluginType":"GEMINI"}}"#.utf8)
        return request
    }

    // internal（非 private）以便单测直接验证 body 转义。
    static func retrieveUserQuotaRequest(accessToken: String, project: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // 用 JSONSerialization 安全构造：project（来自服务端响应）若含引号/控制字符也会被正确转义。
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["project": project])
        return request
    }
}
