import Foundation

enum CommandCodeParseError: Error {
    case noWindows
}

struct CommandCodeWhoamiDTO: Decodable {
    struct Org: Decodable {
        let id: String?
    }

    let org: Org?

    var orgID: String? {
        guard let id = org?.id?.trimmingCharacters(in: .whitespacesAndNewlines), id.isEmpty == false else {
            return nil
        }
        return id
    }
}

struct CommandCodeCreditsDTO: Decodable {
    struct Credits: Decodable {
        let monthlyCredits: Double?
        let purchasedCredits: Double?
        let freeCredits: Double?
    }

    struct Window: Decodable {
        let used: Double?
        let cap: Double?
        let exceeded: Bool?
        let resetAt: Double?
    }

    struct WindowLimits: Decodable {
        let fiveHour: Window?
        let weekly: Window?
    }

    let credits: Credits?
    let windowLimits: WindowLimits?
}

struct CommandCodeSubscriptionDTO: Decodable {
    struct Subscription: Decodable {
        let planId: String?
        let status: String?
        let currentPeriodStart: String?
        let currentPeriodEnd: String?
    }

    let data: Subscription?
}

/// Parses Command Code billing endpoints into GQuota windows.
/// Endpoints:
/// - `GET /v1/whoami?limits=1`
/// - `GET /v1/billing/credits[?orgId=]`
/// - `GET /v1/billing/subscriptions[?orgId=]`
enum CommandCodeUsageMapper {
    struct Plan {
        let name: String
        let monthlyCredits: Double
    }

    /// Mirrors the plan → monthly credit map embedded in the Command Code CLI.
    private static let plans: [String: Plan] = [
        "individual-go": Plan(name: "Go", monthlyCredits: 10),
        "individual-go-v1": Plan(name: "Go", monthlyCredits: 10),
        "individual-goat": Plan(name: "GOAT", monthlyCredits: 70),
        "individual-pro": Plan(name: "Pro", monthlyCredits: 30),
        "individual-pro-v1": Plan(name: "Pro", monthlyCredits: 80),
        "individual-provider": Plan(name: "Provider", monthlyCredits: 15),
        "individual-max": Plan(name: "Max", monthlyCredits: 150),
        "individual-ultra": Plan(name: "Ultra", monthlyCredits: 300),
        "teams-pro": Plan(name: "Teams Pro", monthlyCredits: 40),
    ]

    private static let planKeysByLength = plans.keys.sorted { $0.count > $1.count }

    static func plan(for planID: String?) -> Plan? {
        guard let planID else { return nil }
        let normalized = planID
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        guard normalized.isEmpty == false else { return nil }
        for key in planKeysByLength where normalized.hasPrefix(key) {
            return plans[key]
        }
        return nil
    }

    static func map(
        credits: CommandCodeCreditsDTO,
        subscription: CommandCodeSubscriptionDTO.Subscription?
    ) throws -> [UsageWindow] {
        var windows: [UsageWindow] = []

        if let fiveHour = credits.windowLimits?.fiveHour,
           let window = makeLimitWindow(fiveHour, label: "5 小时窗口") {
            windows.append(window)
        }

        if let weekly = credits.windowLimits?.weekly,
           let window = makeLimitWindow(weekly, label: "周限额") {
            windows.append(window)
        }

        if let monthly = makeMonthlyWindow(credits: credits, subscription: subscription) {
            windows.append(monthly)
        }

        guard windows.isEmpty == false else {
            throw CommandCodeParseError.noWindows
        }
        return windows
    }

    private static func makeLimitWindow(
        _ window: CommandCodeCreditsDTO.Window,
        label: String
    ) -> UsageWindow? {
        guard let used = window.used,
              let cap = window.cap,
              cap > 0
        else {
            return nil
        }

        let clampedUsed = max(0, used)
        let fraction = min(1, clampedUsed / cap)
        var detail = "\(formatCredits(clampedUsed)) / \(formatCredits(cap))"
        if window.exceeded == true {
            detail += " · 已达限额"
        }

        return UsageWindow(
            label: label,
            measure: .usedFraction(fraction),
            resetsAt: parseEpochMillis(window.resetAt),
            confidence: .exact,
            detail: detail
        )
    }

    private static func makeMonthlyWindow(
        credits: CommandCodeCreditsDTO,
        subscription: CommandCodeSubscriptionDTO.Subscription?
    ) -> UsageWindow? {
        guard let plan = plan(for: subscription?.planId),
              let monthlyCredits = credits.credits?.monthlyCredits
        else {
            return nil
        }

        let purchased = max(0, credits.credits?.purchasedCredits ?? 0)
        let free = max(0, credits.credits?.freeCredits ?? 0)
        let totalPool = plan.monthlyCredits + purchased + free
        guard totalPool > 0 else { return nil }

        let remaining = max(0, monthlyCredits) + purchased + free
        let used = max(0, totalPool - remaining)
        let fraction = min(1, used / totalPool)

        return UsageWindow(
            label: "月额度",
            measure: .usedFraction(fraction),
            resetsAt: ISO8601Timestamp.parse(subscription?.currentPeriodEnd),
            confidence: .exact,
            detail: "\(formatCredits(used)) / \(formatCredits(totalPool)) · \(plan.name)"
        )
    }

    private static func parseEpochMillis(_ raw: Double?) -> Date? {
        guard let raw, raw > 0 else { return nil }
        return Date(timeIntervalSince1970: raw / 1_000)
    }

    private static func formatCredits(_ value: Double) -> String {
        String(format: "$%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}
