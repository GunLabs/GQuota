import Foundation

public struct CursorProbe: UsageProbe {
    public let providerID: ProviderID = .cursor
    public let displayName = "Cursor"

    private let credentialSource: CursorCredentialSource
    private let client: HTTPClient
    private let now: @Sendable () -> Date

    public init(
        credentialSource: CursorCredentialSource = SQLiteCursorCredentialSource(),
        client: HTTPClient = URLSessionHTTPClient(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.credentialSource = credentialSource
        self.client = client
        self.now = now
    }

    public func fetch() async throws -> UsageSnapshot {
        let fetchedAt = now()
        guard let credentials = try credentialSource.read() else {
            return snapshot(state: .needsAuth, fetchedAt: fetchedAt)
        }

        let accessToken = await effectiveAccessToken(from: credentials, now: fetchedAt)
        guard let accessToken else {
            return snapshot(state: .stale(since: fetchedAt), fetchedAt: fetchedAt)
        }

        if let periodSnapshot = await fetchPeriodUsage(
            accessToken: accessToken,
            membershipType: credentials.membershipType,
            fetchedAt: fetchedAt
        ) {
            return periodSnapshot
        }

        return await fetchLegacyUsage(accessToken: accessToken, fetchedAt: fetchedAt)
    }

    static func parsePeriodUsage(_ data: Data, membershipType: String?) throws -> [UsageWindow] {
        try CursorUsageMapper.parsePeriodUsage(data, membershipType: membershipType)
    }

    static func parseLegacyUsage(_ data: Data) throws -> [UsageWindow] {
        try CursorUsageMapper.parseLegacyUsage(data)
    }

    static func isExpired(_ jwt: String, now: Date, leeway: TimeInterval = 300) -> Bool {
        guard let payload = try? JWTDecoder.decodePayload(jwt),
              let exp = payload["exp"] as? TimeInterval
        else {
            return false
        }
        return Date(timeIntervalSince1970: exp) <= now.addingTimeInterval(leeway)
    }

    private func effectiveAccessToken(from credentials: CursorCredentials, now: Date) async -> String? {
        if Self.isExpired(credentials.accessToken, now: now) == false {
            return credentials.accessToken
        }

        guard let refreshToken = credentials.refreshToken else {
            return nil
        }

        return await CursorTokenRefresher(client: client).refresh(refreshToken: refreshToken)
    }

    private func fetchPeriodUsage(
        accessToken: String,
        membershipType: String?,
        fetchedAt: Date
    ) async -> UsageSnapshot? {
        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await client.send(Self.periodUsageRequest(accessToken: accessToken))
        } catch {
            return nil
        }

        switch http.statusCode {
        case 200..<300:
            do {
                let windows = try Self.parsePeriodUsage(data, membershipType: membershipType)
                return UsageSnapshot(providerID: providerID, windows: windows, fetchedAt: fetchedAt, state: .ok)
            } catch {
                return nil
            }
        case 401:
            return snapshot(state: .needsAuth, fetchedAt: fetchedAt)
        case 429:
            return snapshot(
                state: .rateLimited(retryAfter: RetryAfterParser.parse(from: http, now: fetchedAt)),
                fetchedAt: fetchedAt
            )
        default:
            return nil
        }
    }

    private func fetchLegacyUsage(accessToken: String, fetchedAt: Date) async -> UsageSnapshot {
        let outcome = await AuthenticatedRequest.run(
            provider: providerID,
            accessToken: accessToken,
            isExpired: false,
            request: Self.legacyUsageRequest,
            client: client,
            now: { fetchedAt },
            parseFailureReason: "Cursor 响应格式已变化",
            authFailureReason: "Cursor token 被拒绝",
            parse: Self.parseLegacyUsage
        )

        return snapshot(from: outcome, fetchedAt: fetchedAt)
    }

    private func snapshot(from outcome: AuthOutcome, fetchedAt: Date) -> UsageSnapshot {
        switch outcome {
        case .ok(let windows):
            return UsageSnapshot(providerID: providerID, windows: windows, fetchedAt: fetchedAt, state: .ok)
        case .stale:
            return snapshot(state: .stale(since: fetchedAt), fetchedAt: fetchedAt)
        case .needsAuth:
            return snapshot(state: .needsAuth, fetchedAt: fetchedAt)
        case .rateLimited(let retryAfter):
            return snapshot(state: .rateLimited(retryAfter: retryAfter), fetchedAt: fetchedAt)
        case .unavailable(let reason):
            return snapshot(state: .unavailable(reason: reason), fetchedAt: fetchedAt)
        }
    }

    private func snapshot(state: ProbeState, fetchedAt: Date) -> UsageSnapshot {
        UsageSnapshot(providerID: providerID, windows: [], fetchedAt: fetchedAt, state: state)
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
