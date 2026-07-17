import Foundation
import Testing
@testable import GQuotaKit

@Test func codexCredentialSourceLoadsTokenAndAccountID() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let authURL = dir.appendingPathComponent(".codex")
    try FileManager.default.createDirectory(at: authURL, withIntermediateDirectories: true)
    let json = """
    {"tokens":{"access_token":"tok","account_id":"acct-1"}}
    """
    try Data(json.utf8).write(to: authURL.appendingPathComponent("auth.json"))

    let source = CodexCredentialSource(reader: FileCredentialReader(baseDirectory: dir))
    let bundle = try source.load(now: Date(timeIntervalSince1970: 1_000))
    #expect(bundle?.material.accessToken == "tok")
    #expect(bundle?.accountID == "acct-1")
    #expect(bundle?.material.isExpired == false)
}

@Test func geminiCredentialSourceMissingFileYieldsNil() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let source = GeminiCredentialSource(reader: FileCredentialReader(baseDirectory: dir))
    #expect(try source.load(now: Date()) == nil)
}

@Test func copilotCredentialMaterialSourceWrapsTokenSource() async throws {
    struct Fixed: CopilotTokenSource {
        func token() async -> String? { "gh-token" }
    }
    let source = CopilotCredentialMaterialSource(tokenSource: Fixed())
    let material = try await source.resolve(now: Date())
    #expect(material?.accessToken == "gh-token")
    #expect(material?.isExpired == false)
}

@Test func pipelineRunAcceptsMaterial() async {
    let material = CredentialMaterial(accessToken: "t", isExpired: false)
    let outcome = await ProbePipeline.run(
        material: material,
        request: { _ in URLRequest(url: URL(string: "https://x.test")!) },
        client: MockHTTPClient(responses: [.init(status: 200, body: Data("{}".utf8))]),
        now: Date(),
        parse: { _ in
            [
                UsageWindow(
                    label: "w",
                    measure: .usedFraction(0.5),
                    resetsAt: nil,
                    confidence: .exact,
                    detail: nil
                ),
            ]
        }
    )
    if case .ok(let windows) = outcome {
        #expect(windows.first?.label == "w")
    } else {
        Issue.record("expected ok, got \(outcome)")
    }
}
