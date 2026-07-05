import Testing
import Foundation
@testable import GQuotaKit

private func cursorPeriodFixtureData() throws -> Data {
    let url = try #require(Bundle.module.url(
        forResource: "cursor-period-usage",
        withExtension: "json",
        subdirectory: "Fixtures"
    ))
    return try Data(contentsOf: url)
}

private func cursorLegacyFixtureData() throws -> Data {
    let url = try #require(Bundle.module.url(
        forResource: "cursor-legacy-usage",
        withExtension: "json",
        subdirectory: "Fixtures"
    ))
    return try Data(contentsOf: url)
}

private struct StubCursorSource: CursorCredentialSource {
    let credentials: CursorCredentials?

    func read() throws -> CursorCredentials? { credentials }
}

private final class CursorCapturingHTTPClient: HTTPClient, @unchecked Sendable {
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

@Test func cursorProbe_parsesPlanAndOnDemandWindows() throws {
    let windows = try CursorProbe.parsePeriodUsage(try cursorPeriodFixtureData(), membershipType: "pro")

    #expect(windows.count == 2)

    let plan = try #require(windows.first { $0.label == "本期额度" })
    #expect(plan.measure == .usedFraction(0.58055))
    #expect(plan.detail == "Pro · $232/$400")
    #expect(plan.resetsAt == Date(timeIntervalSince1970: 1_771_077_734))

    let onDemand = try #require(windows.first { $0.label == "按需预算" })
    #expect(onDemand.measure == .usedFraction(0.12))
    #expect(onDemand.detail == "个人 · $12/$100")
}

@Test func cursorProbe_parsesLegacyUsageWindow() throws {
    let windows = try CursorProbe.parseLegacyUsage(try cursorLegacyFixtureData())

    #expect(windows.count == 1)
    #expect(windows[0].label == "Fast requests")
    #expect(windows[0].measure == .usedFraction(0.3))
    #expect(windows[0].detail == "gpt-4")
}

@Test func cursorProbe_fetchUsesConnectRPCFirst() async throws {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let client = CursorCapturingHTTPClient(responses: [(200, try cursorPeriodFixtureData())])
    let probe = CursorProbe(
        credentialSource: StubCursorSource(credentials: CursorCredentials(
            accessToken: "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJleHAiOjk5OTk5OTk5OTl9.sig",
            refreshToken: "refresh",
            membershipType: "pro"
        )),
        client: client,
        now: { now }
    )

    let snapshot = try await probe.fetch()
    let request = try #require(await client.requests.first)

    #expect(snapshot.providerID == .cursor)
    #expect(snapshot.state == .ok)
    #expect(snapshot.windows.count == 2)
    #expect(request.url?.absoluteString.contains("GetCurrentPeriodUsage") == true)
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "Connect-Protocol-Version") == "1")
}

@Test func cursorProbe_missingCredentialsYieldsNeedsAuth() async throws {
    let probe = CursorProbe(
        credentialSource: StubCursorSource(credentials: nil),
        client: CursorCapturingHTTPClient(responses: []),
        now: { Date(timeIntervalSince1970: 1_700_000_000) }
    )

    let snapshot = try await probe.fetch()
    #expect(snapshot.state == .needsAuth)
    #expect(snapshot.windows.isEmpty)
}

@Test func cursorProbe_fallsBackToLegacyUsageWhenPeriodParseFails() async throws {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let client = CursorCapturingHTTPClient(responses: [
        (200, Data("{}".utf8)),
        (200, try cursorLegacyFixtureData()),
    ])
    let probe = CursorProbe(
        credentialSource: StubCursorSource(credentials: CursorCredentials(
            accessToken: "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJleHAiOjk5OTk5OTk5OTl9.sig"
        )),
        client: client,
        now: { now }
    )

    let snapshot = try await probe.fetch()
    let requests = await client.requests

    #expect(requests.count == 2)
    #expect(snapshot.state == .ok)
    #expect(snapshot.windows.count == 1)
    #expect(snapshot.windows[0].label == "Fast requests")
}

@Test func cursorProbe_isExpiredRespectsJWTExpClaim() {
    let jwt = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJleHAiOjEwMDAwfQ.sig"
    let now = Date(timeIntervalSince1970: 20_000)
    #expect(CursorProbe.isExpired(jwt, now: now))
    #expect(CursorProbe.isExpired(jwt, now: Date(timeIntervalSince1970: 5_000)) == false)
}
