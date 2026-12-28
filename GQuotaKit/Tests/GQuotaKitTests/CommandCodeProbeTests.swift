import Testing
import Foundation
@testable import GQuotaKit

private func commandCodeFixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(
        forResource: name,
        withExtension: "json",
        subdirectory: "Fixtures"
    ))
    return try Data(contentsOf: url)
}

private struct StubCommandCodeSource: CommandCodeCredentialSource {
    let credentials: CommandCodeCredentials?

    func read() throws -> CommandCodeCredentials? { credentials }
}

private final class CommandCodeCapturingHTTPClient: HTTPClient, @unchecked Sendable {
    private actor Store {
        var requests: [URLRequest] = []
        var responses: [(Int, Data)]
        var index = 0

        init(responses: [(Int, Data)]) {
            self.responses = responses
        }

        func next(for request: URLRequest) -> (Int, Data) {
            requests.append(request)
            let response = responses[min(index, responses.count - 1)]
            index += 1
            return response
        }

        var capturedRequests: [URLRequest] { requests }
    }

    private let store: Store

    init(responses: [(Int, Data)]) {
        self.store = Store(responses: responses)
    }

    var requests: [URLRequest] { get async { await store.capturedRequests } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (status, body) = await store.next(for: request)
        let http = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (body, http)
    }
}

private func temporaryDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("gquota-commandcode-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func writeAuthJSON(at url: URL, contents: String) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data(contents.utf8).write(to: url)
}

@Test func commandCodeProbe_parsesFiveHourWeeklyAndMonthlyWindows() throws {
    let credits = try commandCodeFixture("commandcode-credits")
    let subscriptions = try commandCodeFixture("commandcode-subscriptions")

    let windows = try CommandCodeProbe.parseWindows(creditsData: credits, subscriptionData: subscriptions)
    #expect(windows.count == 3)

    let fiveHour = try #require(windows.first { $0.label == "5 小时窗口" })
    #expect(fiveHour.measure == .usedFraction(0))
    #expect(fiveHour.resetsAt == nil)
    #expect(fiveHour.detail == "$0.00 / $14.00")
    #expect(fiveHour.confidence == .exact)

    let weekly = try #require(windows.first { $0.label == "周限额" })
    if case .usedFraction(let fraction) = weekly.measure {
        #expect(abs(fraction - 18.7023322451 / 35) < 1e-9)
    } else {
        Issue.record("expected usedFraction")
    }
    #expect(weekly.resetsAt == Date(timeIntervalSince1970: 1_798_612_161.065))
    #expect(weekly.detail == "$18.70 / $35.00")

    let monthly = try #require(windows.first { $0.label == "月额度" })
    if case .usedFraction(let fraction) = monthly.measure {
        #expect(abs(fraction - 18.7023322451 / 70) < 1e-9)
    } else {
        Issue.record("expected usedFraction")
    }
    #expect(monthly.resetsAt == ISO8601Timestamp.parse("2027-01-23T06:27:04.000Z"))
    #expect(monthly.detail == "$18.70 / $70.00 · GOAT")
}

@Test func commandCodeProbe_planLookupMirrorsCliPrefixMap() {
    #expect(CommandCodeUsageMapper.plan(for: "individual-go")?.monthlyCredits == 10)
    #expect(CommandCodeUsageMapper.plan(for: "individual-go-v1")?.monthlyCredits == 10)
    #expect(CommandCodeUsageMapper.plan(for: "individual-goat")?.monthlyCredits == 70)
    #expect(CommandCodeUsageMapper.plan(for: "individual-pro")?.monthlyCredits == 30)
    #expect(CommandCodeUsageMapper.plan(for: "individual-pro-v1")?.monthlyCredits == 80)
    #expect(CommandCodeUsageMapper.plan(for: "individual-provider")?.monthlyCredits == 15)
    #expect(CommandCodeUsageMapper.plan(for: "individual-max")?.monthlyCredits == 150)
    #expect(CommandCodeUsageMapper.plan(for: "individual-ultra")?.monthlyCredits == 300)
    #expect(CommandCodeUsageMapper.plan(for: "teams-pro")?.monthlyCredits == 40)
    #expect(CommandCodeUsageMapper.plan(for: "individual_goat")?.name == "GOAT")
    #expect(CommandCodeUsageMapper.plan(for: "unknown-plan") == nil)
    #expect(CommandCodeUsageMapper.plan(for: nil) == nil)
}

@Test func commandCodeProbe_marksExceededWindowAndOmitsUnknownPlanMonthly() throws {
    let credits = Data("""
    {
      "credits": { "monthlyCredits": 10 },
      "windowLimits": {
        "fiveHour": { "used": 14, "cap": 14, "exceeded": true, "resetAt": 0 },
        "weekly": { "used": 1, "cap": 35, "exceeded": false, "resetAt": 0 }
      }
    }
    """.utf8)
    let subscription = Data("""
    { "data": { "planId": "mystery-plan", "currentPeriodEnd": "2027-01-23T06:27:04.000Z" } }
    """.utf8)

    let windows = try CommandCodeProbe.parseWindows(creditsData: credits, subscriptionData: subscription)
    #expect(windows.map(\.label) == ["5 小时窗口", "周限额"])
    #expect(windows[0].measure == .usedFraction(1))
    #expect(windows[0].detail == "$14.00 / $14.00 · 已达限额")
}

@Test func commandCodeProbe_rejectsPayloadWithoutAnyWindows() throws {
    let credits = Data(#"{ "credits": { "monthlyCredits": 10 } }"#.utf8)
    #expect(throws: CommandCodeParseError.self) {
        try CommandCodeProbe.parseWindows(creditsData: credits, subscriptionData: nil)
    }
}

@Test func commandCodeProbe_parsesWhoamiOrgID() throws {
    #expect(try CommandCodeProbe.parseWhoami(try commandCodeFixture("commandcode-whoami")) == nil)
    #expect(try CommandCodeProbe.parseWhoami(Data(#"{"org":{"id":"org_123"}}"#.utf8)) == "org_123")
    #expect(try CommandCodeProbe.parseWhoami(Data(#"{"org":{"id":"  "}}"#.utf8)) == nil)
}

@Test func commandCodeProbe_fetchCallsBillingEndpointsWithBearerKey() async throws {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let client = CommandCodeCapturingHTTPClient(responses: [
        (200, try commandCodeFixture("commandcode-whoami")),
        (200, try commandCodeFixture("commandcode-credits")),
        (200, try commandCodeFixture("commandcode-subscriptions")),
    ])
    let probe = CommandCodeProbe(
        credentialSource: StubCommandCodeSource(credentials: CommandCodeCredentials(apiKey: "cc-key")),
        client: client,
        now: { now }
    )

    let snapshot = try await probe.fetch()
    let requests = await client.requests

    #expect(snapshot.providerID == .commandCode)
    #expect(snapshot.state == .ok)
    #expect(snapshot.windows.count == 3)
    #expect(snapshot.fetchedAt == now)
    #expect(probe.providerID == .commandCode)
    #expect(probe.displayName == "Command Code")

    #expect(requests.count == 3)
    #expect(requests.map { $0.url?.absoluteString } == [
        "https://api.commandcode.ai/v1/whoami?limits=1",
        "https://api.commandcode.ai/v1/billing/credits",
        "https://api.commandcode.ai/v1/billing/subscriptions",
    ])
    for request in requests {
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer cc-key")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "GQuota/1.0")
    }
}

@Test func commandCodeProbe_passesOrgIDToBillingEndpoints() async throws {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let client = CommandCodeCapturingHTTPClient(responses: [
        (200, Data(#"{"org":{"id":"org_123"}}"#.utf8)),
        (200, try commandCodeFixture("commandcode-credits")),
        (200, try commandCodeFixture("commandcode-subscriptions")),
    ])
    let probe = CommandCodeProbe(
        credentialSource: StubCommandCodeSource(credentials: CommandCodeCredentials(apiKey: "cc-key")),
        client: client,
        now: { now }
    )

    _ = try await probe.fetch()
    let requests = await client.requests
    #expect(requests.map { $0.url?.absoluteString } == [
        "https://api.commandcode.ai/v1/whoami?limits=1",
        "https://api.commandcode.ai/v1/billing/credits?orgId=org_123",
        "https://api.commandcode.ai/v1/billing/subscriptions?orgId=org_123",
    ])
}

@Test func commandCodeProbe_missingCredentialsYieldsNeedsAuth() async throws {
    let client = CommandCodeCapturingHTTPClient(responses: [])
    let probe = CommandCodeProbe(
        credentialSource: StubCommandCodeSource(credentials: nil),
        client: client,
        now: { Date(timeIntervalSince1970: 1_700_000_000) }
    )

    let snapshot = try await probe.fetch()
    #expect(snapshot.state == .needsAuth)
    #expect(snapshot.windows.isEmpty)
    #expect(await client.requests.isEmpty)
}

@Test func commandCodeProbe_mapsAuthAndRateLimitFailures() async throws {
    let now = Date(timeIntervalSince1970: 1_700_000_000)

    let unauthorized = CommandCodeProbe(
        credentialSource: StubCommandCodeSource(credentials: CommandCodeCredentials(apiKey: "bad")),
        client: CommandCodeCapturingHTTPClient(responses: [(401, Data())]),
        now: { now }
    )
    #expect(try await unauthorized.fetch().state == .unavailable(reason: "Command Code 密钥被拒绝"))

    let forbidden = CommandCodeProbe(
        credentialSource: StubCommandCodeSource(credentials: CommandCodeCredentials(apiKey: "no-sub")),
        client: CommandCodeCapturingHTTPClient(responses: [
            (200, try commandCodeFixture("commandcode-whoami")),
            (403, Data()),
        ]),
        now: { now }
    )
    #expect(try await forbidden.fetch().state == .unavailable(reason: "无 Command Code 订阅"))

    let limited = CommandCodeProbe(
        credentialSource: StubCommandCodeSource(credentials: CommandCodeCredentials(apiKey: "cc-key")),
        client: CommandCodeCapturingHTTPClient(responses: [
            (200, try commandCodeFixture("commandcode-whoami")),
            (429, Data()),
        ]),
        now: { now }
    )
    if case .rateLimited = try await limited.fetch().state {
        // expected
    } else {
        Issue.record("expected rateLimited")
    }
}

@Test func commandCodeProbe_malformedCreditsYieldsUnavailableReason() async throws {
    let probe = CommandCodeProbe(
        credentialSource: StubCommandCodeSource(credentials: CommandCodeCredentials(apiKey: "cc-key")),
        client: CommandCodeCapturingHTTPClient(responses: [
            (200, try commandCodeFixture("commandcode-whoami")),
            (200, Data("{}".utf8)),
        ]),
        now: { Date(timeIntervalSince1970: 1_700_000_000) }
    )

    #expect(try await probe.fetch().state == .unavailable(reason: "Command Code 响应格式已变化"))
}

@Test func commandCodeProbe_subscriptionFailureStillShowsLimitWindows() async throws {
    let probe = CommandCodeProbe(
        credentialSource: StubCommandCodeSource(credentials: CommandCodeCredentials(apiKey: "cc-key")),
        client: CommandCodeCapturingHTTPClient(responses: [
            (200, try commandCodeFixture("commandcode-whoami")),
            (200, try commandCodeFixture("commandcode-credits")),
            (500, Data()),
        ]),
        now: { Date(timeIntervalSince1970: 1_700_000_000) }
    )

    let snapshot = try await probe.fetch()
    #expect(snapshot.state == .ok)
    #expect(snapshot.windows.map(\.label) == ["5 小时窗口", "周限额"])
}

@Test func commandCodeCredentialSource_readsEnvironmentVariableFirst() throws {
    let home = try temporaryDirectory()
    let authURL = home.appendingPathComponent(".commandcode/auth.json")
    try writeAuthJSON(at: authURL, contents: #"{"apiKey":"file-key"}"#)

    let source = DefaultCommandCodeCredentialSource(
        environment: ["COMMAND_CODE_API_KEY": "  env-key  "],
        homeDirectory: home
    )
    #expect(try source.read() == CommandCodeCredentials(apiKey: "env-key"))
}

@Test func commandCodeCredentialSource_readsDefaultAuthJSON() throws {
    let home = try temporaryDirectory()
    let authURL = home.appendingPathComponent(".commandcode/auth.json")
    try writeAuthJSON(
        at: authURL,
        contents: #"{"apiKey":"file-key","userId":"u","userName":"test","keyName":"cli"}"#
    )

    let source = DefaultCommandCodeCredentialSource(environment: [:], homeDirectory: home)
    #expect(try source.read() == CommandCodeCredentials(apiKey: "file-key"))
}

@Test func commandCodeCredentialSource_returnsNilWhenMissingOrInvalid() throws {
    let home = try temporaryDirectory()
    let source = DefaultCommandCodeCredentialSource(environment: [:], homeDirectory: home)
    #expect(try source.read() == nil)

    let authURL = home.appendingPathComponent(".commandcode/auth.json")
    try writeAuthJSON(at: authURL, contents: #"{"userName":"test"}"#)
    #expect(try source.read() == nil)

    try writeAuthJSON(at: authURL, contents: "not-json")
    #expect(try source.read() == nil)
}
