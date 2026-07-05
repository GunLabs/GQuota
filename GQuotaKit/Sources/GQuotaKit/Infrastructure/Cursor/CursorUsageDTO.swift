import Foundation

/// Connect RPC `GetCurrentPeriodUsage` 响应子集。
struct CursorPeriodUsageDTO: Decodable {
    let billingCycleEnd: String?
    let planUsage: PlanUsage?
    let spendLimitUsage: SpendLimitUsage?

    struct PlanUsage: Decodable {
        let includedSpend: Int?
        let limit: Int?
        let remaining: Int?
        let totalPercentUsed: Double?
    }

    struct SpendLimitUsage: Decodable {
        let individualLimit: Int?
        let individualUsed: Int?
        let pooledLimit: Int?
        let pooledUsed: Int?
        let limitType: String?
    }
}

/// Legacy `GET /auth/usage` 模型桶（Enterprise 请求次数配额）。
struct CursorLegacyUsageDTO {
    struct ModelUsage {
        let numRequests: Int?
        let maxRequestUsage: Int?
    }
}

struct CursorRefreshResponse: Decodable {
    let access_token: String
    let shouldLogout: Bool?
}

enum CursorParseError: Error {
    case noWindows
}

enum CursorUsageMapper {
    static func parsePeriodUsage(
        _ data: Data,
        membershipType: String?,
        preferredModelKey: String = "gpt-4"
    ) throws -> [UsageWindow] {
        let dto = try JSONDecoder().decode(CursorPeriodUsageDTO.self, from: data)
        var windows: [UsageWindow] = []
        let resetsAt = parseUnixMillis(dto.billingCycleEnd)
        let planDetail = normalizedPlan(membershipType)

        if let plan = dto.planUsage, let planWindow = planWindow(from: plan, resetsAt: resetsAt, detail: planDetail) {
            windows.append(planWindow)
        }

        if let spend = dto.spendLimitUsage, let onDemand = onDemandWindow(from: spend, resetsAt: resetsAt) {
            windows.append(onDemand)
        }

        if windows.isEmpty {
            throw CursorParseError.noWindows
        }

        return windows
    }

    static func parseLegacyUsage(_ data: Data, preferredModelKey: String = "gpt-4") throws -> [UsageWindow] {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CursorParseError.noWindows
        }

        let startOfMonth = json["startOfMonth"] as? String
        var models: [(String, CursorLegacyUsageDTO.ModelUsage)] = []
        for (key, value) in json where key != "startOfMonth" {
            guard let dict = value as? [String: Any] else { continue }
            let usage = CursorLegacyUsageDTO.ModelUsage(
                numRequests: dict["numRequests"] as? Int,
                maxRequestUsage: dict["maxRequestUsage"] as? Int
            )
            models.append((key, usage))
        }

        let selected = models.first(where: { $0.0 == preferredModelKey })
            ?? models.first(where: { ($0.1.maxRequestUsage ?? 0) > 0 })
            ?? models.first

        guard let selected,
              let max = selected.1.maxRequestUsage,
              max > 0
        else {
            throw CursorParseError.noWindows
        }

        let used = selected.1.numRequests ?? 0
        return [
            UsageWindow(
                label: "Fast requests",
                measure: .usedFraction(Double(used) / Double(max)),
                resetsAt: parseISO8601(startOfMonth),
                confidence: .exact,
                detail: selected.0
            )
        ]
    }

    private static func planWindow(
        from plan: CursorPeriodUsageDTO.PlanUsage,
        resetsAt: Date?,
        detail: String?
    ) -> UsageWindow? {
        let fraction: Double?
        if let percent = plan.totalPercentUsed {
            fraction = percent / 100
        } else if let limit = plan.limit, limit > 0, let spent = plan.includedSpend {
            fraction = Double(spent) / Double(limit)
        } else {
            fraction = nil
        }

        guard let fraction else { return nil }

        var detailParts: [String] = []
        if let detail, detail.isEmpty == false {
            detailParts.append(detail)
        }
        if let limit = plan.limit, limit > 0 {
            detailParts.append(formatCents(spent: plan.includedSpend ?? 0, limit: limit))
        }

        return UsageWindow(
            label: "本期额度",
            measure: .usedFraction(min(1, max(0, fraction))),
            resetsAt: resetsAt,
            confidence: .exact,
            detail: detailParts.isEmpty ? nil : detailParts.joined(separator: " · ")
        )
    }

    private static func onDemandWindow(
        from spend: CursorPeriodUsageDTO.SpendLimitUsage,
        resetsAt: Date?
    ) -> UsageWindow? {
        let limitType = spend.limitType?.lowercased() ?? "user"
        let used: Int
        let limit: Int
        let detail: String

        if limitType == "team", let pooledLimit = spend.pooledLimit, pooledLimit > 0 {
            used = spend.pooledUsed ?? 0
            limit = pooledLimit
            detail = "团队池 · \(formatCents(spent: used, limit: limit))"
        } else if let individualLimit = spend.individualLimit, individualLimit > 0 {
            used = spend.individualUsed ?? 0
            limit = individualLimit
            detail = "个人 · \(formatCents(spent: used, limit: limit))"
        } else {
            return nil
        }

        return UsageWindow(
            label: "按需预算",
            measure: .usedFraction(min(1, max(0, Double(used) / Double(limit)))),
            resetsAt: resetsAt,
            confidence: .exact,
            detail: detail
        )
    }

    static func parseUnixMillis(_ raw: String?) -> Date? {
        guard let raw, let ms = Double(raw) else { return nil }
        return Date(timeIntervalSince1970: ms / 1_000)
    }

    static func parseISO8601(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: raw) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }

    private static func normalizedPlan(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return nil }
        return trimmed.capitalized
    }

    private static func formatCents(spent: Int, limit: Int) -> String {
        let spentDollars = Double(spent) / 100
        let limitDollars = Double(limit) / 100
        return String(format: "$%.0f/$%.0f", spentDollars, limitDollars)
    }
}
