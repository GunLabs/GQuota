import Foundation

/// Shared probe orchestration: credentials, optional refresh, HTTP status mapping → snapshot.
public enum ProbePipeline {
    /// Terminal result of a pipeline step (before binding to a provider snapshot).
    public enum Outcome: Sendable, Equatable, Error {
        case ok([UsageWindow])
        case stale
        case needsAuth
        case rateLimited(retryAfter: Date?)
        case unavailable(reason: String)
    }

    /// How to interpret 401 / 403 (provider adapter policy — not a provider-ID switch).
    public indirect enum AuthFailurePolicy: Sendable, Equatable {
        case needsAuth
        case unavailable(String)
        /// If `Retry-After` is present → rateLimited; otherwise fall back.
        case rateLimitIfRetryAfterElse(AuthFailurePolicy)
    }

    public struct HTTPPolicy: Sendable, Equatable {
        public var parseFailureReason: String
        public var on401: AuthFailurePolicy
        public var on403: AuthFailurePolicy

        public init(
            parseFailureReason: String = "Parse failed",
            on401: AuthFailurePolicy = .needsAuth,
            on403: AuthFailurePolicy = .needsAuth
        ) {
            self.parseFailureReason = parseFailureReason
            self.on401 = on401
            self.on403 = on403
        }

        public static let `default` = HTTPPolicy()

        public static let copilot = HTTPPolicy(
            parseFailureReason: "Copilot 响应格式已变化",
            on401: .unavailable("Copilot token 被拒绝"),
            on403: .rateLimitIfRetryAfterElse(.unavailable("Copilot token 被拒绝"))
        )

        public static let cursorLegacy = HTTPPolicy(
            parseFailureReason: "Cursor 响应格式已变化",
            on401: .unavailable("Cursor token 被拒绝"),
            on403: .unavailable("Cursor token 被拒绝")
        )

        public static let geminiQuota = HTTPPolicy(
            parseFailureReason: "Parse failed",
            on401: .needsAuth,
            on403: .unavailable("Code Assist 未启用")
        )

        public static let openCodeGo = HTTPPolicy(
            parseFailureReason: "OpenCode Go 响应格式已变化",
            on401: .unavailable("OpenCode Go 密钥被拒绝"),
            on403: .unavailable("无 OpenCode Go 订阅")
        )

        public static let commandCode = HTTPPolicy(
            parseFailureReason: "Command Code 响应格式已变化",
            on401: .unavailable("Command Code 密钥被拒绝"),
            on403: .unavailable("无 Command Code 订阅")
        )
    }

    // MARK: - Snapshot binding

    public static func snapshot(
        providerID: ProviderID,
        fetchedAt: Date,
        from outcome: Outcome
    ) -> UsageSnapshot {
        switch outcome {
        case .ok(let windows):
            return UsageSnapshot(providerID: providerID, windows: windows, fetchedAt: fetchedAt, state: .ok)
        case .stale:
            return UsageSnapshot(
                providerID: providerID,
                windows: [],
                fetchedAt: fetchedAt,
                state: .stale(since: fetchedAt)
            )
        case .needsAuth:
            return UsageSnapshot(providerID: providerID, windows: [], fetchedAt: fetchedAt, state: .needsAuth)
        case .rateLimited(let retryAfter):
            return UsageSnapshot(
                providerID: providerID,
                windows: [],
                fetchedAt: fetchedAt,
                state: .rateLimited(retryAfter: retryAfter)
            )
        case .unavailable(let reason):
            return UsageSnapshot(
                providerID: providerID,
                windows: [],
                fetchedAt: fetchedAt,
                state: .unavailable(reason: reason)
            )
        }
    }

    // MARK: - Token resolution

    /// Resolve a usable access token. Missing → needsAuth; expired without refresh → stale; refresh fail → stale.
    public static func resolveAccessToken(
        accessToken: String?,
        isExpired: Bool,
        refresh: (@Sendable () async -> String?)? = nil
    ) async -> Result<String, Outcome> {
        guard let accessToken, accessToken.isEmpty == false else {
            return .failure(.needsAuth)
        }

        if isExpired == false {
            return .success(accessToken)
        }

        guard let refresh else {
            return .failure(.stale)
        }

        guard let refreshed = await refresh(), refreshed.isEmpty == false else {
            return .failure(.stale)
        }

        return .success(refreshed)
    }

    // MARK: - Single authenticated step

    /// One request + parse. Replaces AuthenticatedRequest; policy carries provider-specific status mapping.
    public static func run(
        accessToken: String?,
        isExpired: Bool,
        refresh: (@Sendable () async -> String?)? = nil,
        request: @Sendable (String) -> URLRequest,
        client: HTTPClient,
        now: Date,
        policy: HTTPPolicy = .default,
        parse: @Sendable (Data) throws -> [UsageWindow]
    ) async -> Outcome {
        let token: String
        switch await resolveAccessToken(accessToken: accessToken, isExpired: isExpired, refresh: refresh) {
        case .success(let resolved):
            token = resolved
        case .failure(let outcome):
            return outcome
        }

        return await execute(token: token, request: request, client: client, now: now, policy: policy, parse: parse)
    }

    /// Soft step for fallback chains (e.g. Cursor period → legacy).
    /// Returns `nil` when the failure should fall through to the next step.
    /// Hard outcomes (401, 429, success) always return a value.
    public static func runSoft(
        token: String,
        request: @Sendable (String) -> URLRequest,
        client: HTTPClient,
        now: Date,
        policy: HTTPPolicy = .default,
        parse: @Sendable (Data) throws -> [UsageWindow]
    ) async -> Outcome? {
        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await client.send(request(token))
        } catch {
            return nil
        }

        switch http.statusCode {
        case 200..<300:
            do {
                return .ok(try parse(data))
            } catch {
                return nil
            }
        case 401:
            return mapAuthFailure(policy.on401, http: http, now: now)
        case 429:
            return .rateLimited(retryAfter: RetryAfterParser.parse(from: http, now: now))
        default:
            return nil
        }
    }

    // MARK: - HTTP mapping

    public static func execute(
        token: String,
        request: @Sendable (String) -> URLRequest,
        client: HTTPClient,
        now: Date,
        policy: HTTPPolicy = .default,
        parse: @Sendable (Data) throws -> [UsageWindow]
    ) async -> Outcome {
        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await client.send(request(token))
        } catch {
            return .stale
        }

        return mapResponse(data: data, http: http, now: now, policy: policy, parse: parse)
    }

    public static func mapResponse(
        data: Data,
        http: HTTPURLResponse,
        now: Date,
        policy: HTTPPolicy,
        parse: (Data) throws -> [UsageWindow]
    ) -> Outcome {
        switch http.statusCode {
        case 200..<300:
            do {
                return .ok(try parse(data))
            } catch {
                return .unavailable(reason: policy.parseFailureReason)
            }
        case 401:
            return mapAuthFailure(policy.on401, http: http, now: now)
        case 403:
            return mapAuthFailure(policy.on403, http: http, now: now)
        case 429:
            return .rateLimited(retryAfter: RetryAfterParser.parse(from: http, now: now))
        default:
            return .unavailable(reason: "HTTP \(http.statusCode)")
        }
    }

    private static func mapAuthFailure(
        _ policy: AuthFailurePolicy,
        http: HTTPURLResponse,
        now: Date
    ) -> Outcome {
        switch policy {
        case .needsAuth:
            return .needsAuth
        case .unavailable(let reason):
            return .unavailable(reason: reason)
        case .rateLimitIfRetryAfterElse(let fallback):
            if let retryAfter = RetryAfterParser.parse(from: http, now: now) {
                return .rateLimited(retryAfter: retryAfter)
            }
            return mapAuthFailure(fallback, http: http, now: now)
        }
    }
}

/// Historical name kept as a typealias so older call sites/docs can migrate gradually.
public typealias AuthOutcome = ProbePipeline.Outcome
