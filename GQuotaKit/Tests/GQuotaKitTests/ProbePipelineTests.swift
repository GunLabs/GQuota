import Foundation
import Testing
@testable import GQuotaKit

private func win(_ s: Double) -> [UsageWindow] {
    [UsageWindow(label: "w", measure: .usedFraction(s), resetsAt: nil, confidence: .exact, detail: nil)]
}

private enum ParseError: Error {
    case malformed
}

private struct HeaderHTTPClient: HTTPClient {
    let status: Int
    let headers: [String: String]

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: nil,
            headerFields: headers
        )!
        return (Data(), response)
    }
}

@Test func missingCredsYieldsNeedsAuth() async {
    let outcome = await ProbePipeline.run(
        accessToken: nil,
        isExpired: false,
        request: { _ in URLRequest(url: URL(string: "https://x.test")!) },
        client: MockHTTPClient(responses: [.init(status: 200, body: Data())]),
        now: Date(),
        parse: { _ in win(0.5) }
    )
    #expect(outcome == .needsAuth)
}

@Test func expiredTokenYieldsStaleNotRefresh() async {
    let outcome = await ProbePipeline.run(
        accessToken: "t",
        isExpired: true,
        request: { _ in URLRequest(url: URL(string: "https://x.test")!) },
        client: MockHTTPClient(responses: [.init(status: 200, body: Data())]),
        now: Date(),
        parse: { _ in win(0.5) }
    )
    if case .stale = outcome {} else { Issue.record("expected .stale, got \(outcome)") }
}

@Test func expiredTokenRefreshesWhenHookProvided() async {
    let outcome = await ProbePipeline.run(
        accessToken: "old",
        isExpired: true,
        refresh: { "new" },
        request: { token in
            #expect(token == "new")
            return URLRequest(url: URL(string: "https://x.test")!)
        },
        client: MockHTTPClient(responses: [.init(status: 200, body: Data("{}".utf8))]),
        now: Date(),
        parse: { _ in win(0.72) }
    )
    #expect(outcome == .ok(win(0.72)))
}

@Test func ok200ParsesWindows() async {
    final class TokenBox: @unchecked Sendable {
        var value: String?
    }
    let box = TokenBox()
    let outcome = await ProbePipeline.run(
        accessToken: "t",
        isExpired: false,
        request: { token in
            box.value = token
            return URLRequest(url: URL(string: "https://x.test")!)
        },
        client: MockHTTPClient(responses: [.init(status: 200, body: Data("{}".utf8))]),
        now: Date(),
        parse: { _ in win(0.72) }
    )
    #expect(outcome == .ok(win(0.72)))
    #expect(box.value == "t")
}

@Test func http401YieldsNeedsAuth() async {
    let outcome = await ProbePipeline.run(
        accessToken: "t",
        isExpired: false,
        request: { _ in URLRequest(url: URL(string: "https://x.test")!) },
        client: MockHTTPClient(responses: [.init(status: 401, body: Data())]),
        now: Date(),
        parse: { _ in win(0.5) }
    )
    #expect(outcome == .needsAuth)
}

@Test func http403YieldsNeedsAuth() async {
    let outcome = await ProbePipeline.run(
        accessToken: "t",
        isExpired: false,
        request: { _ in URLRequest(url: URL(string: "https://x.test")!) },
        client: MockHTTPClient(responses: [.init(status: 403, body: Data())]),
        now: Date(),
        parse: { _ in win(0.5) }
    )
    #expect(outcome == .needsAuth)
}

@Test func copilotPolicyTreats403WithRetryAfterAsRateLimited() async {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let outcome = await ProbePipeline.run(
        accessToken: "t",
        isExpired: false,
        request: { _ in URLRequest(url: URL(string: "https://x.test")!) },
        client: HeaderHTTPClient(status: 403, headers: ["Retry-After": "60"]),
        now: now,
        policy: .copilot,
        parse: { _ in win(0.5) }
    )
    if case .rateLimited(let retryAfter) = outcome {
        #expect(retryAfter == now.addingTimeInterval(60))
    } else {
        Issue.record("expected .rateLimited, got \(outcome)")
    }
}

@Test func http429YieldsRateLimited() async {
    let outcome = await ProbePipeline.run(
        accessToken: "t",
        isExpired: false,
        request: { _ in URLRequest(url: URL(string: "https://x.test")!) },
        client: MockHTTPClient(responses: [.init(status: 429, body: Data())]),
        now: Date(),
        parse: { _ in win(0.5) }
    )
    if case .rateLimited = outcome {} else { Issue.record("expected .rateLimited") }
}

@Test func http429ParsesRetryAfterDeltaSeconds() async {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let outcome = await ProbePipeline.run(
        accessToken: "t",
        isExpired: false,
        request: { _ in URLRequest(url: URL(string: "https://x.test")!) },
        client: HeaderHTTPClient(status: 429, headers: ["Retry-After": "120"]),
        now: now,
        parse: { _ in win(0.5) }
    )

    if case .rateLimited(let retryAfter) = outcome {
        #expect(retryAfter == now.addingTimeInterval(120))
    } else {
        Issue.record("expected .rateLimited")
    }
}

@Test func http500YieldsUnavailable() async {
    let outcome = await ProbePipeline.run(
        accessToken: "t",
        isExpired: false,
        request: { _ in URLRequest(url: URL(string: "https://x.test")!) },
        client: MockHTTPClient(responses: [.init(status: 500, body: Data())]),
        now: Date(),
        parse: { _ in win(0.5) }
    )
    #expect(outcome == .unavailable(reason: "HTTP 500"))
}

@Test func clientThrowYieldsStale() async {
    let outcome = await ProbePipeline.run(
        accessToken: "t",
        isExpired: false,
        request: { _ in URLRequest(url: URL(string: "https://x.test")!) },
        client: MockHTTPClient(responses: []),
        now: Date(),
        parse: { _ in win(0.5) }
    )
    if case .stale = outcome {} else { Issue.record("expected .stale, got \(outcome)") }
}

@Test func parserThrowYieldsUnavailable() async {
    let outcome = await ProbePipeline.run(
        accessToken: "t",
        isExpired: false,
        request: { _ in URLRequest(url: URL(string: "https://x.test")!) },
        client: MockHTTPClient(responses: [.init(status: 200, body: Data("{}".utf8))]),
        now: Date(),
        parse: { _ in throw ParseError.malformed }
    )
    #expect(outcome == .unavailable(reason: "Parse failed"))
}

@Test func runSoftFallsThroughOnTransportAndSoftHTTP() async {
    let soft = await ProbePipeline.runSoft(
        token: "t",
        request: { _ in URLRequest(url: URL(string: "https://x.test")!) },
        client: MockHTTPClient(responses: []),
        now: Date(),
        parse: { _ in win(0.5) }
    )
    #expect(soft == nil)

    let soft500 = await ProbePipeline.runSoft(
        token: "t",
        request: { _ in URLRequest(url: URL(string: "https://x.test")!) },
        client: MockHTTPClient(responses: [.init(status: 500, body: Data())]),
        now: Date(),
        parse: { _ in win(0.5) }
    )
    #expect(soft500 == nil)
}

@Test func runSoftKeepsHard401AndSuccess() async {
    let unauthorized = await ProbePipeline.runSoft(
        token: "t",
        request: { _ in URLRequest(url: URL(string: "https://x.test")!) },
        client: MockHTTPClient(responses: [.init(status: 401, body: Data())]),
        now: Date(),
        parse: { _ in win(0.5) }
    )
    #expect(unauthorized == .needsAuth)

    let ok = await ProbePipeline.runSoft(
        token: "t",
        request: { _ in URLRequest(url: URL(string: "https://x.test")!) },
        client: MockHTTPClient(responses: [.init(status: 200, body: Data("{}".utf8))]),
        now: Date(),
        parse: { _ in win(0.4) }
    )
    #expect(ok == .ok(win(0.4)))
}

@Test func snapshotBindsOutcomeToProvider() {
    let at = Date(timeIntervalSince1970: 42)
    let snap = ProbePipeline.snapshot(providerID: .openai, fetchedAt: at, from: .stale)
    #expect(snap.providerID == .openai)
    if case .stale(let since) = snap.state {
        #expect(since == at)
    } else {
        Issue.record("expected stale")
    }
}
