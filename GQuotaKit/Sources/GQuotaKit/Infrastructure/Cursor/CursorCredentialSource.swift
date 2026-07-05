import Foundation
import SQLite3

/// Cursor 凭证来源（只读）。从 Cursor Desktop 的 SQLite 读 OAuth token；无凭证返回 nil。绝不写回。
public protocol CursorCredentialSource: Sendable {
    func read() throws -> CursorCredentials?
}

/// 生产实现：读 `~/Library/Application Support/Cursor/User/globalStorage/state.vscdb`。
public struct SQLiteCursorCredentialSource: CursorCredentialSource {
    private let databaseURL: URL

    public init(
        databaseURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
    ) {
        self.databaseURL = databaseURL
    }

    public func read() throws -> CursorCredentials? {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else {
            return nil
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(databaseURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let db
        else {
            return nil
        }
        defer { sqlite3_close(db) }

        let accessToken = Self.query(db: db, key: "cursorAuth/accessToken")
        guard let accessToken, accessToken.isEmpty == false else {
            return nil
        }

        return CursorCredentials(
            accessToken: accessToken,
            refreshToken: Self.query(db: db, key: "cursorAuth/refreshToken"),
            membershipType: Self.query(db: db, key: "cursorAuth/stripeMembershipType")
        )
    }

    private static func query(db: OpaquePointer, key: String) -> String? {
        let sql = "SELECT value FROM ItemTable WHERE key = ? LIMIT 1;"
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
              let statement
        else {
            return nil
        }

        sqlite3_bind_text(statement, 1, key, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))

        guard sqlite3_step(statement) == SQLITE_ROW,
              let cString = sqlite3_column_text(statement, 0)
        else {
            return nil
        }

        let value = String(cString: cString)
        return value.isEmpty ? nil : value
    }
}
