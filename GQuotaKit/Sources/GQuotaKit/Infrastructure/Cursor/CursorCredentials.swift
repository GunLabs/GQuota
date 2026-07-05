import Foundation

public struct CursorCredentials: Sendable, Equatable {
    public let accessToken: String
    public let refreshToken: String?
    public let membershipType: String?

    public init(accessToken: String, refreshToken: String? = nil, membershipType: String? = nil) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.membershipType = membershipType
    }
}
