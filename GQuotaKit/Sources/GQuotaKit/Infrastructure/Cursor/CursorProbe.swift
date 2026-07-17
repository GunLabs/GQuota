import Foundation

public struct CursorProbe: UsageProbe {
    public let providerID: ProviderID = .cursor
    public let displayName = "Cursor"

    private let credentials: CursorCredentialMaterialSource
    private let client: HTTPClient
    private let now: @Sendable () -> Date

    public init(
        credentials: CursorCredentialMaterialSource = CursorCredentialMaterialSource(),
        client: HTTPClient = URLSessionHTTPClient(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.credentials = credentials
        self.client = client
        self.now = now
    }

    /// Back-compat for tests that inject a raw `CursorCredentialSource`.
    public init(
        credentialSource: CursorCredentialSource,
        client: HTTPClient = URLSessionHTTPClient(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.init(
            credentials: CursorCredentialMaterialSource(source: credentialSource, client: client),
            client: client,
            now: now
        )
    }

    public func fetch() async throws -> UsageSnapshot {
        let fetchedAt = now()
        let bundle = try credentials.load(now: fetchedAt)

        guard let bundle else {
            return ProbePipeline.snapshot(providerID: providerID, fetchedAt: fetchedAt, from: .needsAuth)
        }

        let tokenResult = await ProbePipeline.resolveAccessToken(from: bundle.material)
        let accessToken: String
        switch tokenResult {
        case .success(let token):
            accessToken = token
        case .failure(let outcome):
            return ProbePipeline.snapshot(providerID: providerID, fetchedAt: fetchedAt, from: outcome)
        }

        let membershipType = bundle.membershipType
        if let periodOutcome = await ProbePipeline.runSoft(
            token: accessToken,
            request: Self.periodUsageRequest,
            client: client,
            now: fetchedAt,
            parse: { try Self.parsePeriodUsage($0, membershipType: membershipType) }
        ) {
            return ProbePipeline.snapshot(providerID: providerID, fetchedAt: fetchedAt, from: periodOutcome)
        }

        let legacyOutcome = await ProbePipeline.run(
            accessToken: accessToken,
            isExpired: false,
            request: Self.legacyUsageRequest,
            client: client,
            now: fetchedAt,
            policy: .cursorLegacy,
            parse: Self.parseLegacyUsage
        )
        return ProbePipeline.snapshot(providerID: providerID, fetchedAt: fetchedAt, from: legacyOutcome)
    }

    static func parsePeriodUsage(_ data: Data, membershipType: String?) throws -> [UsageWindow] {
        try CursorUsageMapper.parsePeriodUsage(data, membershipType: membershipType)
    }

    static func parseLegacyUsage(_ data: Data) throws -> [UsageWindow] {
        try CursorUsageMapper.parseLegacyUsage(data)
    }

    static func isExpired(_ jwt: String, now: Date, leeway: TimeInterval = 300) -> Bool {
        JWTDecoder.isExpired(jwt, now: now, leeway: leeway)
    }

    private static func periodUsageRequest(accessToken: String) -> URLRequest {
        var request = URLRequest(
            url: URL(string: "https://api2.cursor.sh/aiserver.v1.DashboardService/GetCurrentPeriodUsage")!
        )
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private static func legacyUsageRequest(accessToken: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api2.cursor.sh/auth/usage")!)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }
}
