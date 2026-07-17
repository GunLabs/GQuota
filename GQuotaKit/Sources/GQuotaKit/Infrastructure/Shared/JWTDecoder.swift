import Foundation

public enum JWTError: Error, Equatable { case malformed }

public enum JWTDecoder {
    /// 解 JWT 第二段（payload），不验签——仅用于本地读自己 token 的 claim。
    public static func decodePayload(_ jwt: String) throws -> [String: Any] {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2, let data = Data(base64URLEncoded: String(parts[1])) else {
            throw JWTError.malformed
        }
        do {
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw JWTError.malformed
            }
            return obj
        } catch {
            throw JWTError.malformed
        }
    }

    /// Whether the JWT `exp` claim is at or before `now` (plus optional leeway seconds into the future).
    /// Malformed tokens are treated as not expired (callers may still fail auth later).
    public static func isExpired(
        _ jwt: String,
        now: Date,
        leeway: TimeInterval = 0
    ) -> Bool {
        guard let claims = try? decodePayload(jwt),
              let seconds = expSeconds(from: claims["exp"])
        else {
            return false
        }
        return Date(timeIntervalSince1970: seconds) <= now.addingTimeInterval(leeway)
    }

    private static func expSeconds(from exp: Any?) -> Double? {
        guard let exp else { return nil }
        if let value = exp as? Double { return value }
        if let value = exp as? Int { return Double(value) }
        if let value = exp as? String { return Double(value) }
        return nil
    }
}

extension Data {
    init?(base64URLEncoded s: String) {
        var b = s.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b.append("=") }
        guard let d = Data(base64Encoded: b) else { return nil }
        self = d
    }

    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
