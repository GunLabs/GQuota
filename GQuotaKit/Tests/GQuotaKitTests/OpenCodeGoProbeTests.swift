import Testing
import Foundation
import SQLite3
@testable import GQuotaKit

private func openCodeGoFixtureData() throws -> Data {
    let url = try #require(Bundle.module.url(
        forResource: "opencode-go-usage",
        withExtension: "json",
        subdirectory: "Fixtures"
    ))
    return try Data(contentsOf: url)
}

private struct StubOpenCodeGoSource: OpenCodeGoCredentialSource {
    let credentials: OpenCodeGoCredentials?

    func read() throws -> OpenCodeGoCredentials? { credentials }
}

private final class OpenCodeGoCapturingHTTPClient: HTTPClient, @unchecked Sendable {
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
        .appendingPathComponent("gquota-opencode-\(UUID().uuidString)", isDirectory: true)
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

private enum TestDBError: Error {
    case openFailed
    case execFailed(String)
}

private func writeOpenCodeDatabase(
    at url: URL,
    integrationID: String,
    valueJSON: String,
    active: Int = 1
) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    var db: OpaquePointer?
    guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
          let db
    else {
        throw TestDBError.openFailed
    }
    defer { sqlite3_close(db) }

    let createSQL = """
    CREATE TABLE credential (
      id text PRIMARY KEY,
      integration_id text,
      label text NOT NULL,
      value text NOT NULL,
      connector_id text,
      method_id text,
      active integer,
      time_created integer NOT NULL,
      time_updated integer NOT NULL
    );
    """
    var errorMessage: UnsafeMutablePointer<CChar>?
    guard sqlite3_exec(db, createSQL, nil, nil, &errorMessage) == SQLITE_OK else {
        let message = errorMessage.map { String(cString: $0) } ?? "create failed"
        sqlite3_free(errorMessage)
        throw TestDBError.execFailed(message)
    }

    let insertSQL = """
    INSERT INTO credential (id, integration_id, label, value, active, time_created, time_updated)
    VALUES ('cred_test', ?, 'Test', ?, ?, 1, 1);
    """
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    guard sqlite3_prepare_v2(db, insertSQL, -1, &statement, nil) == SQLITE_OK,
          let statement
    else {
        throw TestDBError.execFailed("prepare failed")
    }

    sqlite3_bind_text(statement, 1, integrationID, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    sqlite3_bind_text(statement, 2, valueJSON, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    sqlite3_bind_int(statement, 3, Int32(active))

    guard sqlite3_step(statement) == SQLITE_DONE else {
        throw TestDBError.execFailed("insert failed")
    }
}

@Test func openCodeGoProbe_parsesRollingWeeklyMonthlyWindows() throws {
    let windows = try OpenCodeGoProbe.parse(try openCodeGoFixtureData())

    #expect(windows.count == 3)

    let rolling = try #require(windows.first { $0.label == "5 小时窗口" })
    #expect(rolling.measure == .usedFraction(0.03))
    #expect(rolling.resetsAt == ISO8601Timestamp.parse("2026-11-07T12:42:26.000Z"))
    #expect(rolling.confidence == .exact)
    #expect(rolling.detail == nil)

    let weekly = try #require(windows.first { $0.label == "周限额" })
    #expect(weekly.measure == .usedFraction(0.14))
    #expect(weekly.resetsAt == ISO8601Timestamp.parse("2026-11-09T00:00:00.000Z"))

    let monthly = try #require(windows.first { $0.label == "月限额" })
    #expect(monthly.measure == .usedFraction(0.07))
    #expect(monthly.resetsAt == ISO8601Timestamp.parse("2026-12-03T13:15:46.000Z"))
}

@Test func openCodeGoProbe_acceptsUppercaseRootNullResetAndRateLimitedStatus() throws {
    let json = """
    {
      "Usage": {
        "rolling": { "percent": 100, "resetsAt": null, "status": "rate-limited" },
        "unknown": { "percent": 50 }
      }
    }
    """

    let windows = try OpenCodeGoProbe.parse(Data(json.utf8))
    #expect(windows.count == 1)
    #expect(windows[0].label == "5 小时窗口")
    #expect(windows[0].measure == .usedFraction(1))
    #expect(windows[0].resetsAt == nil)
    #expect(windows[0].detail == "已达限额")
}

@Test func openCodeGoProbe_skipsMalformedWindowsAndRejectsEmptyPayload() throws {
    let json = """
    { "usage": { "rolling": { "percent": 20 }, "weekly": { "resetsAt": "2026-11-09T00:00:00Z" } } }
    """
    let windows = try OpenCodeGoProbe.parse(Data(json.utf8))
    #expect(windows.map(\.label) == ["5 小时窗口"])

    #expect(throws: OpenCodeGoParseError.self) {
        try OpenCodeGoProbe.parse(Data("{}".utf8))
    }
    #expect(throws: OpenCodeGoParseError.self) {
        try OpenCodeGoProbe.parse(Data("not-json".utf8))
    }
}

@Test func openCodeGoProbe_fetchCallsUsageEndpointWithBearerKey() async throws {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let client = OpenCodeGoCapturingHTTPClient(responses: [(200, try openCodeGoFixtureData())])
    let probe = OpenCodeGoProbe(
        credentialSource: StubOpenCodeGoSource(credentials: OpenCodeGoCredentials(apiKey: "go-key")),
        client: client,
        now: { now }
    )

    let snapshot = try await probe.fetch()
    let request = try #require(await client.requests.first)

    #expect(snapshot.providerID == .opencodeGo)
    #expect(snapshot.state == .ok)
    #expect(snapshot.windows.count == 3)
    #expect(snapshot.fetchedAt == now)
    #expect(request.url?.absoluteString == "https://opencode.ai/zen/go/v1/usage")
    #expect(request.httpMethod == "GET")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer go-key")
    #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
    #expect(probe.providerID == .opencodeGo)
    #expect(probe.displayName == "OpenCode Go")
}

@Test func openCodeGoProbe_missingCredentialsYieldsNeedsAuth() async throws {
    let probe = OpenCodeGoProbe(
        credentialSource: StubOpenCodeGoSource(credentials: nil),
        client: OpenCodeGoCapturingHTTPClient(responses: []),
        now: { Date(timeIntervalSince1970: 1_700_000_000) }
    )

    let snapshot = try await probe.fetch()
    #expect(snapshot.state == .needsAuth)
    #expect(snapshot.windows.isEmpty)
}

@Test func openCodeGoProbe_maps401And403ToUnavailableReasons() async throws {
    let now = Date(timeIntervalSince1970: 1_700_000_000)

    let unauthorized = OpenCodeGoProbe(
        credentialSource: StubOpenCodeGoSource(credentials: OpenCodeGoCredentials(apiKey: "bad")),
        client: OpenCodeGoCapturingHTTPClient(responses: [(401, Data())]),
        now: { now }
    )
    #expect(try await unauthorized.fetch().state == .unavailable(reason: "OpenCode Go 密钥被拒绝"))

    let forbidden = OpenCodeGoProbe(
        credentialSource: StubOpenCodeGoSource(credentials: OpenCodeGoCredentials(apiKey: "no-go")),
        client: OpenCodeGoCapturingHTTPClient(responses: [(403, Data())]),
        now: { now }
    )
    #expect(try await forbidden.fetch().state == .unavailable(reason: "无 OpenCode Go 订阅"))
}

@Test func openCodeGoProbe_malformedResponseYieldsUnavailableReason() async throws {
    let probe = OpenCodeGoProbe(
        credentialSource: StubOpenCodeGoSource(credentials: OpenCodeGoCredentials(apiKey: "go-key")),
        client: OpenCodeGoCapturingHTTPClient(responses: [(200, Data("{}".utf8))]),
        now: { Date(timeIntervalSince1970: 1_700_000_000) }
    )

    #expect(try await probe.fetch().state == .unavailable(reason: "OpenCode Go 响应格式已变化"))
}

@Test func openCodeGoCredentialSource_readsEnvironmentVariableFirst() throws {
    let home = try temporaryDirectory()
    let authURL = home.appendingPathComponent(".local/share/opencode/auth.json")
    try writeAuthJSON(at: authURL, contents: #"{"opencode-go":{"type":"api","key":"file-key"}}"#)

    let source = DefaultOpenCodeGoCredentialSource(
        environment: ["OPENCODE_GO_API_KEY": "  env-key  "],
        homeDirectory: home
    )
    #expect(try source.read() == OpenCodeGoCredentials(apiKey: "env-key"))
}

@Test func openCodeGoCredentialSource_readsDefaultAuthJSON() throws {
    let home = try temporaryDirectory()
    let authURL = home.appendingPathComponent(".local/share/opencode/auth.json")
    try writeAuthJSON(
        at: authURL,
        contents: #"{"anthropic":{"type":"api","key":"other"},"opencode-go":{"type":"api","key":"file-key"}}"#
    )

    let source = DefaultOpenCodeGoCredentialSource(environment: [:], homeDirectory: home)
    #expect(try source.read() == OpenCodeGoCredentials(apiKey: "file-key"))
}

@Test func openCodeGoCredentialSource_readsOpenCodeV2DatabaseCredential() throws {
    let home = try temporaryDirectory()
    let dbURL = home.appendingPathComponent(".local/share/opencode/opencode.db")
    let valueJSON = #"{"type":"oauth","access":"st_test_access","refresh":"rt_test_refresh","expires":1893456000000}"#
    try writeOpenCodeDatabase(at: dbURL, integrationID: "opencode", valueJSON: valueJSON)

    let source = DefaultOpenCodeGoCredentialSource(environment: [:], homeDirectory: home)
    let credentials = try #require(try source.read())
    #expect(credentials.apiKey == "st_test_access")
    #expect(credentials.expiresAt == Date(timeIntervalSince1970: 1_893_456_000))
}

@Test func openCodeGoCredentialSource_ignoresInactiveDatabaseCredentialAndFallsBackToAuthJSON() throws {
    let home = try temporaryDirectory()
    let dataDir = home.appendingPathComponent(".local/share/opencode")
    try writeOpenCodeDatabase(
        at: dataDir.appendingPathComponent("opencode.db"),
        integrationID: "opencode",
        valueJSON: #"{"access":"inactive"}"#,
        active: 0
    )
    try writeAuthJSON(
        at: dataDir.appendingPathComponent("auth.json"),
        contents: #"{"opencode-go":{"key":"file-key"}}"#
    )

    let source = DefaultOpenCodeGoCredentialSource(environment: [:], homeDirectory: home)
    #expect(try source.read() == OpenCodeGoCredentials(apiKey: "file-key"))
}

@Test func openCodeGoCredentialSource_respectsDataDirAndXDGDataHome() throws {
    let root = try temporaryDirectory()

    let dataDir = root.appendingPathComponent("custom-data", isDirectory: true)
    try writeAuthJSON(
        at: dataDir.appendingPathComponent("auth.json"),
        contents: #"{"opencode-go":{"key":"data-dir-key"}}"#
    )
    let dataDirSource = DefaultOpenCodeGoCredentialSource(
        environment: ["OPENCODE_DATA_DIR": dataDir.path],
        homeDirectory: root
    )
    #expect(try dataDirSource.read()?.apiKey == "data-dir-key")

    let xdg = root.appendingPathComponent("xdg", isDirectory: true)
    try writeAuthJSON(
        at: xdg.appendingPathComponent("opencode/auth.json"),
        contents: #"{"opencode-go":{"key":"xdg-key"}}"#
    )
    let xdgSource = DefaultOpenCodeGoCredentialSource(
        environment: ["XDG_DATA_HOME": xdg.path],
        homeDirectory: root
    )
    #expect(try xdgSource.read()?.apiKey == "xdg-key")
}

@Test func openCodeGoCredentialSource_returnsNilWhenMissingOrInvalid() throws {
    let home = try temporaryDirectory()
    let source = DefaultOpenCodeGoCredentialSource(environment: [:], homeDirectory: home)
    #expect(try source.read() == nil)

    let authURL = home.appendingPathComponent(".local/share/opencode/auth.json")
    try writeAuthJSON(at: authURL, contents: #"{"anthropic":{"key":"other"}}"#)
    #expect(try source.read() == nil)

    try writeAuthJSON(at: authURL, contents: "not-json")
    #expect(try source.read() == nil)
}
