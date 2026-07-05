import Foundation

/// 用 refresh_token 向 Cursor OAuth 换取新的 access_token（仅内存使用，不写回 SQLite）。
struct CursorTokenRefresher {
    private static let clientID = "KbZUR41cY7W6zRSdpSUJ7I7mLYBKOCmB"
    private static let tokenURL = URL(string: "https://api2.cursor.sh/oauth/token")!
    private let client: HTTPClient

    init(client: HTTPClient = URLSessionHTTPClient()) {
        self.client = client
    }

    func refresh(refreshToken: String) async -> String? {
        var request = URLRequest(url: Self.tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(RefreshBody(
            grant_type: "refresh_token",
            client_id: Self.clientID,
            refresh_token: refreshToken
        ))

        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await client.send(request)
        } catch {
            return nil
        }

        guard (200..<300).contains(http.statusCode),
              let refreshed = try? JSONDecoder().decode(CursorRefreshResponse.self, from: data),
              refreshed.shouldLogout != true,
              refreshed.access_token.isEmpty == false
        else {
            return nil
        }

        return refreshed.access_token
    }
}

private struct RefreshBody: Encodable {
    let grant_type: String
    let client_id: String
    let refresh_token: String
}
