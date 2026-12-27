import Foundation

enum OpenCodeGoParseError: Error {
    case noWindows
}

/// Parses `GET https://opencode.ai/zen/go/v1/usage`.
/// The response is `{ "usage": { rolling, weekly, monthly } }` (community also observes `Usage`).
/// Each meter carries `percent` (used, 0-100) and an optional ISO-8601 `resetsAt`.
enum OpenCodeGoUsageMapper {
    private static let windowSpecs: [(key: String, label: String)] = [
        ("rolling", "5 小时窗口"),
        ("weekly", "周限额"),
        ("monthly", "月限额"),
    ]

    static func parse(_ data: Data) throws -> [UsageWindow] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw OpenCodeGoParseError.noWindows
        }

        guard let usage = (root["usage"] as? [String: Any]) ?? (root["Usage"] as? [String: Any]) else {
            throw OpenCodeGoParseError.noWindows
        }

        var windows: [UsageWindow] = []
        for spec in windowSpecs {
            guard let raw = usage[spec.key] as? [String: Any],
                  let percent = doubleValue(raw["percent"])
            else {
                continue
            }

            let resetsAt = ISO8601Timestamp.parse(
                (raw["resetsAt"] as? String) ?? (raw["resets_at"] as? String)
            )
            let status = (raw["status"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let detail: String? = (status == "rate-limited" || status == "rate_limited")
                ? "已达限额"
                : nil

            windows.append(UsageWindow(
                label: spec.label,
                measure: .usedFraction(min(1, max(0, percent / 100))),
                resetsAt: resetsAt,
                confidence: .exact,
                detail: detail
            ))
        }

        guard windows.isEmpty == false else {
            throw OpenCodeGoParseError.noWindows
        }
        return windows
    }

    private static func doubleValue(_ raw: Any?) -> Double? {
        if let number = raw as? NSNumber {
            return number.doubleValue
        }
        if let string = raw as? String {
            return Double(string)
        }
        return nil
    }
}
