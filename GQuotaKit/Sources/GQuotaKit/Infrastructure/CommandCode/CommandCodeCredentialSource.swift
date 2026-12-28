import Foundation

public struct CommandCodeCredentials: Sendable, Equatable {
    public let apiKey: String

    public init(apiKey: String) {
        self.apiKey = apiKey
    }
}

/// Command Code 凭证来源（只读）。读取环境变量或本地 auth.json，绝不写回。
public protocol CommandCodeCredentialSource: Sendable {
    func read() throws -> CommandCodeCredentials?
}

/// 生产实现：
/// - `COMMAND_CODE_API_KEY` 环境变量（显式覆盖）
/// - `~/.commandcode/auth.json` 的 `apiKey` 字段
public struct DefaultCommandCodeCredentialSource: CommandCodeCredentialSource {
    private let environment: [String: String]
    private let homeDirectory: URL

    public init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.environment = environment
        self.homeDirectory = homeDirectory
    }

    public func read() throws -> CommandCodeCredentials? {
        if let envKey = Self.nonEmpty(environment["COMMAND_CODE_API_KEY"]) {
            return CommandCodeCredentials(apiKey: envKey)
        }

        let url = authFileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw CredentialError.unreadable
        }

        return Self.parseAuthJSON(data)
    }

    var authFileURL: URL {
        homeDirectory
            .appendingPathComponent(".commandcode", isDirectory: true)
            .appendingPathComponent("auth.json")
    }

    static func parseAuthJSON(_ data: Data) -> CommandCodeCredentials? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let apiKey = nonEmpty(root["apiKey"] as? String)
        else {
            return nil
        }
        return CommandCodeCredentials(apiKey: apiKey)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
