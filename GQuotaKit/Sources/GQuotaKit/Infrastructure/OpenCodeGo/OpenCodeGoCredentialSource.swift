import Foundation
import SQLite3

public struct OpenCodeGoCredentials: Sendable, Equatable {
    public let apiKey: String
    public let expiresAt: Date?

    public init(apiKey: String, expiresAt: Date? = nil) {
        self.apiKey = apiKey
        self.expiresAt = expiresAt
    }
}

/// OpenCode Go 凭证来源（只读）。读取环境变量、OpenCode 本地 SQLite 或旧版 auth.json，绝不写回。
public protocol OpenCodeGoCredentialSource: Sendable {
    func read() throws -> OpenCodeGoCredentials?
}

/// 生产实现：
/// - `OPENCODE_GO_API_KEY` 环境变量（显式覆盖）
/// - `$OPENCODE_DATA_DIR/opencode.db`（OpenCode v2 `/connect` 保存的 `credential` 表）
/// - `$XDG_DATA_HOME/opencode/opencode.db`
/// - `~/.local/share/opencode/opencode.db`
/// - 旧版 `auth.json` 中的 `opencode-go` 条目
public struct DefaultOpenCodeGoCredentialSource: OpenCodeGoCredentialSource {
    private let environment: [String: String]
    private let homeDirectory: URL

    public init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.environment = environment
        self.homeDirectory = homeDirectory
    }

    public func read() throws -> OpenCodeGoCredentials? {
        if let envKey = Self.nonEmpty(environment["OPENCODE_GO_API_KEY"]) {
            return OpenCodeGoCredentials(apiKey: envKey)
        }

        if let databaseCredential = readDatabaseCredential() {
            return databaseCredential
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

    var dataDirectoryURL: URL {
        if let dataDir = Self.nonEmpty(environment["OPENCODE_DATA_DIR"]) {
            return URL(fileURLWithPath: dataDir, isDirectory: true)
        }
        if let xdgDataHome = Self.nonEmpty(environment["XDG_DATA_HOME"]) {
            return URL(fileURLWithPath: xdgDataHome, isDirectory: true)
                .appendingPathComponent("opencode", isDirectory: true)
        }
        return homeDirectory
            .appendingPathComponent(".local", isDirectory: true)
            .appendingPathComponent("share", isDirectory: true)
            .appendingPathComponent("opencode", isDirectory: true)
    }

    var databaseURL: URL {
        dataDirectoryURL.appendingPathComponent("opencode.db")
    }

    var authFileURL: URL {
        dataDirectoryURL.appendingPathComponent("auth.json")
    }

    private func readDatabaseCredential() -> OpenCodeGoCredentials? {
        let url = databaseURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let db
        else {
            return nil
        }
        defer { sqlite3_close(db) }

        let sql = """
        SELECT value FROM credential
        WHERE integration_id IN ('opencode', 'opencode-go') AND active = 1
        ORDER BY time_updated DESC LIMIT 1;
        """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
              let statement
        else {
            return nil
        }

        guard sqlite3_step(statement) == SQLITE_ROW,
              let cString = sqlite3_column_text(statement, 0)
        else {
            return nil
        }

        let value = String(cString: cString)
        return Self.parseCredentialValue(Data(value.utf8))
    }

    static func parseCredentialValue(_ data: Data) -> OpenCodeGoCredentials? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let rawKey = (root["access"] as? String)
            ?? (root["key"] as? String)
            ?? (root["token"] as? String)
        guard let apiKey = rawKey.flatMap(nonEmpty) else {
            return nil
        }

        let expiresAt = (root["expires"] as? NSNumber).map {
            Date(timeIntervalSince1970: $0.doubleValue / 1_000)
        }
        return OpenCodeGoCredentials(apiKey: apiKey, expiresAt: expiresAt)
    }

    static func parseAuthJSON(_ data: Data) -> OpenCodeGoCredentials? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entry = root["opencode-go"]
        else {
            return nil
        }

        let rawKey: String?
        if let dict = entry as? [String: Any] {
            rawKey = dict["key"] as? String
        } else if let string = entry as? String {
            rawKey = string
        } else {
            rawKey = nil
        }

        guard let apiKey = rawKey.flatMap(nonEmpty) else {
            return nil
        }
        return OpenCodeGoCredentials(apiKey: apiKey)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
