import GQuotaKit
import SwiftUI

struct ProviderRow: View {
    let snapshot: UsageSnapshot

    private var presentation: ProviderRowPresentation {
        ProviderRowPresentation(snapshot: snapshot, referenceDate: Date())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if presentation.windowRows.count > 1 {
                Text(presentation.providerName)
                    .font(.system(size: 13, weight: .semibold))

                ForEach(Array(presentation.windowRows.enumerated()), id: \.offset) { _, row in
                    windowSection(row)
                }
            } else if let row = presentation.windowRows.first {
                singleWindowHeader(row)
                ProgressView(value: row.progressValue)
                    .tint(color(for: row))
                    .controlSize(.small)
                    .accessibilityHidden(true)

                if let detailText = row.detailText {
                    Text(detailText)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                HStack(spacing: 8) {
                    Text(presentation.providerName)
                        .font(.system(size: 13, weight: .semibold))

                    Spacer(minLength: 8)

                    Text(presentation.fallbackStatusText)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if let detailText = presentation.fallbackDetailText {
                    Text(detailText)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.accessibilityLabel)
    }

    @ViewBuilder
    private func singleWindowHeader(_ row: WindowRowPresentation) -> some View {
        HStack(spacing: 8) {
            Text(presentation.providerName)
                .font(.system(size: 13, weight: .semibold))

            Spacer(minLength: 8)

            Text(row.statusText)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(color(for: row))
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func windowSection(_ row: WindowRowPresentation) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(row.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                Text(row.statusText)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(color(for: row))
                    .lineLimit(1)
            }

            ProgressView(value: row.progressValue)
                .tint(color(for: row))
                .controlSize(.small)
                .accessibilityHidden(true)

            if let detailText = row.detailText {
                Text(detailText)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 2)
    }

    private func color(for row: WindowRowPresentation) -> Color {
        guard row.usesSeverityColor else { return .secondary }

        let rgb = row.tier.colorRGB
        return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
    }
}

struct WindowRowPresentation: Equatable {
    let label: String
    let statusText: String
    let detailText: String?
    let progressValue: Double
    let tier: SeverityTier
    let usesSeverityColor: Bool
    let accessibilityFragment: String
}

struct ProviderRowPresentation: Equatable {
    let providerName: String
    let windowRows: [WindowRowPresentation]
    let fallbackStatusText: String
    let fallbackDetailText: String?
    let accessibilityLabel: String

    init(snapshot: UsageSnapshot, referenceDate: Date) {
        providerName = Self.displayName(for: snapshot.providerID)

        let displayableWindows = Self.displayableWindows(in: snapshot)
        if displayableWindows.isEmpty {
            windowRows = []
            fallbackStatusText = Self.stateStatusText(snapshot.state)
            fallbackDetailText = Self.stateDetailText(snapshot.state, referenceDate: referenceDate)
            accessibilityLabel = "\(providerName)，\(Self.stateDescription(snapshot.state, referenceDate: referenceDate))"
        } else {
            windowRows = displayableWindows.map { window in
                Self.windowRow(for: window, state: snapshot.state, referenceDate: referenceDate)
            }
            fallbackStatusText = ""
            fallbackDetailText = nil
            accessibilityLabel = Self.accessibilityLabel(
                providerName: providerName,
                windowRows: windowRows
            )
        }
    }

    private static func displayableWindows(in snapshot: UsageSnapshot) -> [UsageWindow] {
        guard hasUsageValue(snapshot.state) else { return [] }
        return snapshot.windows.sorted {
            Severity.normalized($0.measure) > Severity.normalized($1.measure)
        }
    }

    private static func windowRow(
        for window: UsageWindow,
        state: ProbeState,
        referenceDate: Date
    ) -> WindowRowPresentation {
        let severity = Severity.normalized(window.measure)
        let tier = Severity.tier(for: severity)
        let percent = Int((severity * 100).rounded())
        let percentText = "\(window.confidence == .estimated ? "~" : "")\(percent)%"
        let statusContext = displayableStatusContext(for: state)

        return WindowRowPresentation(
            label: window.label,
            statusText: "\(tier.iconSymbol) \(percentText)\(statusContext.map { " · \($0)" } ?? "")",
            detailText: detailText(for: window, state: state, referenceDate: referenceDate),
            progressValue: severity,
            tier: tier,
            usesSeverityColor: true,
            accessibilityFragment: accessibilityFragment(
                for: window,
                percent: percent,
                state: state,
                referenceDate: referenceDate
            )
        )
    }

    private static func hasUsageValue(_ state: ProbeState) -> Bool {
        switch state {
        case .ok, .stale, .rateLimited, .unavailable:
            return true
        case .needsAuth:
            return false
        }
    }

    private static func detailText(
        for window: UsageWindow,
        state: ProbeState,
        referenceDate: Date
    ) -> String? {
        var parts: [String] = []

        if let detail = window.detail, detail.isEmpty == false {
            parts.append(detail)
        }

        if let resetsAt = window.resetsAt {
            parts.append("\(relativeString(for: resetsAt, relativeTo: referenceDate)) 重置")
        }

        if let stateDetail = displayableStateDetail(state, referenceDate: referenceDate) {
            parts.append(stateDetail)
        }

        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func accessibilityFragment(
        for window: UsageWindow,
        percent: Int,
        state: ProbeState,
        referenceDate: Date
    ) -> String {
        var label = "\(window.label)已用 \(percent)%"

        if window.confidence == .estimated {
            label += "，估算"
        }

        if let resetsAt = window.resetsAt {
            label += "，\(relativeString(for: resetsAt, relativeTo: referenceDate)) 重置"
        }

        if let stateDescription = displayableStateDescription(state, referenceDate: referenceDate) {
            label += "，\(stateDescription)"
        }

        return label
    }

    private static func accessibilityLabel(
        providerName: String,
        windowRows: [WindowRowPresentation]
    ) -> String {
        let fragments = windowRows.map(\.accessibilityFragment)
        return "\(providerName)，" + fragments.joined(separator: "，")
    }

    private static func displayableStatusContext(for state: ProbeState) -> String? {
        switch state {
        case .stale:
            return "陈旧"
        case .rateLimited:
            return "限流"
        case .unavailable:
            return "不可用"
        case .ok, .needsAuth:
            return nil
        }
    }

    private static func displayableStateDetail(
        _ state: ProbeState,
        referenceDate: Date
    ) -> String? {
        switch state {
        case .stale:
            return "数据陈旧 · 运行 CLI 刷新"
        case .rateLimited(let retryAfter):
            guard let retryAfter else { return "限流中" }
            return "限流中 · \(relativeString(for: retryAfter, relativeTo: referenceDate)) 可重试"
        case .unavailable(let reason):
            return "不可用 · \(reason)"
        case .ok, .needsAuth:
            return nil
        }
    }

    private static func displayableStateDescription(
        _ state: ProbeState,
        referenceDate: Date
    ) -> String? {
        switch state {
        case .stale:
            return "数据陈旧"
        case .rateLimited(let retryAfter):
            guard let retryAfter else { return "限流中" }
            return "限流中，\(relativeString(for: retryAfter, relativeTo: referenceDate)) 可重试"
        case .unavailable(let reason):
            return "不可用，\(reason)"
        case .ok, .needsAuth:
            return nil
        }
    }

    private static func stateStatusText(_ state: ProbeState) -> String {
        switch state {
        case .needsAuth:
            return "未检测到登录"
        case .rateLimited:
            return "限流中"
        case .unavailable:
            return "不可用"
        case .stale:
            return "数据陈旧"
        case .ok:
            return "—"
        }
    }

    private static func stateDetailText(_ state: ProbeState, referenceDate: Date) -> String? {
        switch state {
        case .rateLimited(let retryAfter):
            guard let retryAfter else { return nil }
            return "\(relativeString(for: retryAfter, relativeTo: referenceDate)) 可重试"
        case .unavailable(let reason):
            return reason
        case .stale:
            return "运行 CLI 刷新"
        case .ok, .needsAuth:
            return nil
        }
    }

    private static func stateDescription(_ state: ProbeState, referenceDate: Date) -> String {
        switch state {
        case .needsAuth:
            return "未检测到登录"
        case .rateLimited(let retryAfter):
            guard let retryAfter else { return "限流中" }
            return "限流中，\(relativeString(for: retryAfter, relativeTo: referenceDate)) 可重试"
        case .unavailable(let reason):
            return "不可用，\(reason)"
        case .stale:
            return "数据陈旧"
        case .ok:
            return "正常"
        }
    }

    private static func relativeString(for date: Date, relativeTo referenceDate: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: referenceDate)
    }

    private static func displayName(for providerID: ProviderID) -> String {
        switch providerID {
        case .openai:
            return "OpenAI"
        case .gemini:
            return "Gemini"
        case .claude:
            return "Claude"
        case .copilot:
            return "Copilot"
        case .cursor:
            return "Cursor"
        }
    }
}
