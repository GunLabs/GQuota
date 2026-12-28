import Foundation

public struct CommandCodeProbe: UsageProbe {
    public let providerID: ProviderID = .commandCode
    public let displayName = "Command Code"

    private static let baseURL = "https://api.commandcode.ai"

    private let credentialSource: CommandCodeCredentialSource
    private let client: HTTPClient
    private let now: @Sendable () -> Date

    public init(
        credentialSource: CommandCodeCredentialSource = DefaultCommandCodeCredentialSource(),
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
        guard let credentials else {
            return ProbePipeline.snapshot(providerID: providerID, fetchedAt: fetchedAt, from: .needsAuth)
        }

        let token = credentials.apiKey

        let whoamiData: Data
        switch await send(Self.whoamiRequest(accessToken: token), now: fetchedAt) {
        case .success(let data):
            whoamiData = data
        case .failure(let outcome):
            return ProbePipeline.snapshot(providerID: providerID, fetchedAt: fetchedAt, from: outcome)
        }

        let orgID: String?
        do {
            orgID = try Self.parseWhoami(whoamiData)
        } catch {
            return unavailableParseFailure(fetchedAt: fetchedAt)
        }

        let creditsData: Data
        switch await send(Self.creditsRequest(accessToken: token, orgID: orgID), now: fetchedAt) {
        case .success(let data):
            creditsData = data
        case .failure(let outcome):
            return ProbePipeline.snapshot(providerID: providerID, fetchedAt: fetchedAt, from: outcome)
        }

        var subscriptionData: Data?
        switch await send(Self.subscriptionsRequest(accessToken: token, orgID: orgID), now: fetchedAt) {
        case .success(let data):
            subscriptionData = data
        case .failure(let outcome):
            if case .rateLimited = outcome {
                return ProbePipeline.snapshot(providerID: providerID, fetchedAt: fetchedAt, from: outcome)
            }
        }

        let windows: [UsageWindow]
        do {
            windows = try Self.parseWindows(creditsData: creditsData, subscriptionData: subscriptionData)
        } catch {
            return unavailableParseFailure(fetchedAt: fetchedAt)
        }

        return ProbePipeline.snapshot(providerID: providerID, fetchedAt: fetchedAt, from: .ok(windows))
    }

    static func parseWhoami(_ data: Data) throws -> String? {
        try JSONDecoder().decode(CommandCodeWhoamiDTO.self, from: data).orgID
    }

    static func parseWindows(creditsData: Data, subscriptionData: Data?) throws -> [UsageWindow] {
        let credits = try JSONDecoder().decode(CommandCodeCreditsDTO.self, from: creditsData)
        let subscription: CommandCodeSubscriptionDTO.Subscription?
        if let subscriptionData {
            subscription = (try? JSONDecoder().decode(CommandCodeSubscriptionDTO.self, from: subscriptionData))?.data
        } else {
            subscription = nil
        }
        return try CommandCodeUsageMapper.map(credits: credits, subscription: subscription)
    }

    private func unavailableParseFailure(fetchedAt: Date) -> UsageSnapshot {
        ProbePipeline.snapshot(
            providerID: providerID,
            fetchedAt: fetchedAt,
            from: .unavailable(reason: ProbePipeline.HTTPPolicy.commandCode.parseFailureReason)
        )
    }

    private func send(
        _ request: URLRequest,
        now: Date
    ) async -> Result<Data, ProbePipeline.Outcome> {
        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await client.send(request)
        } catch {
            return .failure(.stale)
        }

        let outcome = ProbePipeline.mapResponse(
            data: data,
            http: http,
            now: now,
            policy: .commandCode,
            parse: { _ in [] }
        )
        switch outcome {
        case .ok:
            return .success(data)
        default:
            return .failure(outcome)
        }
    }

    private static func whoamiRequest(accessToken: String) -> URLRequest {
        request(path: "/v1/whoami", queryItems: [URLQueryItem(name: "limits", value: "1")], accessToken: accessToken)
    }

    private static func creditsRequest(accessToken: String, orgID: String?) -> URLRequest {
        request(path: "/v1/billing/credits", orgID: orgID, accessToken: accessToken)
    }

    private static func subscriptionsRequest(accessToken: String, orgID: String?) -> URLRequest {
        request(path: "/v1/billing/subscriptions", orgID: orgID, accessToken: accessToken)
    }

    private static func request(
        path: String,
        orgID: String? = nil,
        accessToken: String
    ) -> URLRequest {
        var queryItems: [URLQueryItem] = []
        if let orgID, orgID.isEmpty == false {
            queryItems.append(URLQueryItem(name: "orgId", value: orgID))
        }
        return request(path: path, queryItems: queryItems, accessToken: accessToken)
    }

    private static func request(
        path: String,
        queryItems: [URLQueryItem],
        accessToken: String
    ) -> URLRequest {
        var components = URLComponents(string: "\(baseURL)\(path)")!
        if queryItems.isEmpty == false {
            components.queryItems = queryItems
        }
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("GQuota/1.0", forHTTPHeaderField: "User-Agent")
        return request
    }
}
