import Foundation

/// Menu bar multi-column segment for a configured provider slot.
public enum MenuBarIconSegment: Sendable, Equatable {
    case usage(Double)
    case neutral
}

/// Panel body mode derived from the current snapshot set.
public enum PanelContentState: Sendable, Equatable {
    case coldStart
    case allAuthMissing
    case allProvidersHidden
    case providers
}

public struct WindowRowPresentation: Sendable, Equatable {
    public let label: String
    public let statusText: String
    public let detailText: String?
    public let progressValue: Double
    public let tier: SeverityTier
    public let usesSeverityColor: Bool
    public let accessibilityFragment: String

    public init(
        label: String,
        statusText: String,
        detailText: String?,
        progressValue: Double,
        tier: SeverityTier,
        usesSeverityColor: Bool,
        accessibilityFragment: String
    ) {
        self.label = label
        self.statusText = statusText
        self.detailText = detailText
        self.progressValue = progressValue
        self.tier = tier
        self.usesSeverityColor = usesSeverityColor
        self.accessibilityFragment = accessibilityFragment
    }
}

public struct ProviderRowPresentation: Sendable, Equatable {
    public let providerID: ProviderID
    public let providerName: String
    public let windowRows: [WindowRowPresentation]
    public let fallbackStatusText: String
    public let fallbackDetailText: String?
    public let accessibilityLabel: String

    public init(
        providerID: ProviderID,
        providerName: String,
        windowRows: [WindowRowPresentation],
        fallbackStatusText: String,
        fallbackDetailText: String?,
        accessibilityLabel: String
    ) {
        self.providerID = providerID
        self.providerName = providerName
        self.windowRows = windowRows
        self.fallbackStatusText = fallbackStatusText
        self.fallbackDetailText = fallbackDetailText
        self.accessibilityLabel = accessibilityLabel
    }
}

/// Deep presentation module: one interface turns snapshots + catalog into UI-ready models.
public enum SnapshotPresentation {
    public struct Board: Sendable, Equatable {
        public let iconSegments: [MenuBarIconSegment]
        public let menuBarAccessibilityLabel: String
        public let panelContent: PanelContentState
        public let providerRows: [ProviderRowPresentation]
        /// Tightest severity per snapshot in catalog order (only providers present in `snapshots`).
        public let severities: [Double]

        public init(
            iconSegments: [MenuBarIconSegment],
            menuBarAccessibilityLabel: String,
            panelContent: PanelContentState,
            providerRows: [ProviderRowPresentation],
            severities: [Double]
        ) {
            self.iconSegments = iconSegments
            self.menuBarAccessibilityLabel = menuBarAccessibilityLabel
            self.panelContent = panelContent
            self.providerRows = providerRows
            self.severities = severities
        }

        public static let empty = Board(
            iconSegments: [],
            menuBarAccessibilityLabel: "GQuota，首次检测中",
            panelContent: .coldStart,
            providerRows: [],
            severities: []
        )
    }

    public static let allAuthMissingTitle = "未检测到已登录的 CLI/IDE"
    public static let allAuthMissingHint =
        "登录 codex / gemini / claude / gh、GitHub Copilot、Cursor Desktop、OpenCode Go 或 Command Code 后，这里会显示额度"

    public static func present(
        snapshots: [UsageSnapshot],
        catalog: [ProviderPollConfig] = ProviderRegistry.production.configs,
        referenceDate: Date = Date()
    ) -> Board {
        let order = catalog.map(\.providerID)
        guard order.isEmpty == false else {
            return Board(
                iconSegments: [],
                menuBarAccessibilityLabel: "GQuota，所有厂商均已隐藏",
                panelContent: .allProvidersHidden,
                providerRows: [],
                severities: []
            )
        }
        let names = Dictionary(uniqueKeysWithValues: catalog.map { ($0.providerID, $0.displayName) })
        let byProvider = Dictionary(snapshots.map { ($0.providerID, $0) }) { _, newest in newest }
        let ordered = order.compactMap { byProvider[$0] }

        let rows = ordered.map { snapshot in
            row(
                for: snapshot,
                displayName: names[snapshot.providerID] ?? snapshot.providerID.rawValue,
                referenceDate: referenceDate
            )
        }

        return Board(
            iconSegments: iconSegments(byProvider: byProvider, order: order),
            menuBarAccessibilityLabel: menuBarAccessibilityLabel(
                byProvider: byProvider,
                order: order,
                names: names
            ),
            panelContent: panelContent(for: snapshots),
            providerRows: rows,
            severities: ordered.map { Severity.tightest(in: [$0]) }
        )
    }

    /// Single-provider row model (tests and selective rendering).
    public static func row(
        for snapshot: UsageSnapshot,
        displayName: String,
        referenceDate: Date
    ) -> ProviderRowPresentation {
        let displayableWindows = displayableWindows(in: snapshot)
        if displayableWindows.isEmpty {
            return ProviderRowPresentation(
                providerID: snapshot.providerID,
                providerName: displayName,
                windowRows: [],
                fallbackStatusText: stateStatusText(snapshot.state),
                fallbackDetailText: stateDetailText(snapshot.state, referenceDate: referenceDate),
                accessibilityLabel: "\(displayName)，\(stateDescription(snapshot.state, referenceDate: referenceDate))"
            )
        }

        let windowRows = displayableWindows.map { window in
            windowRow(for: window, state: snapshot.state, referenceDate: referenceDate)
        }
        return ProviderRowPresentation(
            providerID: snapshot.providerID,
            providerName: displayName,
            windowRows: windowRows,
            fallbackStatusText: "",
            fallbackDetailText: nil,
            accessibilityLabel: accessibilityLabel(providerName: displayName, windowRows: windowRows)
        )
    }

    public static func panelContent(for snapshots: [UsageSnapshot]) -> PanelContentState {
        guard snapshots.isEmpty == false else { return .coldStart }

        if snapshots.allSatisfy(isNeedsAuth) {
            return .allAuthMissing
        }

        return .providers
    }

    // MARK: - Menu bar

    private static func iconSegments(
        byProvider: [ProviderID: UsageSnapshot],
        order: [ProviderID]
    ) -> [MenuBarIconSegment] {
        let segments = order.map { providerID -> MenuBarIconSegment in
            guard let snapshot = byProvider[providerID], hasDisplayableUsage(snapshot) else {
                return .neutral
            }
            return .usage(Severity.tightest(in: [snapshot]))
        }

        let hasUsage = segments.contains { segment in
            if case .usage = segment { return true }
            return false
        }
        return hasUsage ? segments : []
    }

    private static func menuBarAccessibilityLabel(
        byProvider: [ProviderID: UsageSnapshot],
        order: [ProviderID],
        names: [ProviderID: String]
    ) -> String {
        if byProvider.isEmpty {
            return "GQuota，首次检测中"
        }

        let configuredSnapshots = order.compactMap { byProvider[$0] }
        if configuredSnapshots.isEmpty {
            return "GQuota，首次检测中"
        }

        if configuredSnapshots.allSatisfy(isNeedsAuth) {
            return "GQuota，未检测到已登录的 CLI"
        }

        let parts = order.map { providerID -> String in
            let providerName = names[providerID] ?? providerID.rawValue
            guard let snapshot = byProvider[providerID] else {
                return "\(providerName) 未检测到登录"
            }

            guard hasDisplayableUsage(snapshot) else {
                return "\(providerName) \(menuBarStateDescription(for: snapshot.state))"
            }

            let percent = Int((Severity.tightest(in: [snapshot]) * 100).rounded())
            if let context = menuBarDisplayableStateContext(for: snapshot.state) {
                return "\(providerName) \(percent)% \(context)"
            }
            return "\(providerName) \(percent)%"
        }

        return "GQuota，" + parts.joined(separator: "，")
    }

    // MARK: - Row building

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

    // MARK: - State copy

    private static func hasUsageValue(_ state: ProbeState) -> Bool {
        switch state {
        case .ok, .stale, .rateLimited, .unavailable:
            return true
        case .needsAuth:
            return false
        }
    }

    private static func hasDisplayableUsage(_ snapshot: UsageSnapshot) -> Bool {
        guard snapshot.windows.isEmpty == false else { return false }
        return hasUsageValue(snapshot.state)
    }

    private static func isNeedsAuth(_ snapshot: UsageSnapshot) -> Bool {
        if case .needsAuth = snapshot.state { return true }
        return false
    }

    private static func displayableStatusContext(for state: ProbeState) -> String? {
        switch state {
        case .stale: return "陈旧"
        case .rateLimited: return "限流"
        case .unavailable: return "不可用"
        case .ok, .needsAuth: return nil
        }
    }

    private static func displayableStateDetail(_ state: ProbeState, referenceDate: Date) -> String? {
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

    private static func displayableStateDescription(_ state: ProbeState, referenceDate: Date) -> String? {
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
        case .needsAuth: return "未检测到登录"
        case .rateLimited: return "限流中"
        case .unavailable: return "不可用"
        case .stale: return "数据陈旧"
        case .ok: return "—"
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
        case .needsAuth: return "未检测到登录"
        case .rateLimited(let retryAfter):
            guard let retryAfter else { return "限流中" }
            return "限流中，\(relativeString(for: retryAfter, relativeTo: referenceDate)) 可重试"
        case .unavailable(let reason):
            return "不可用，\(reason)"
        case .stale: return "数据陈旧"
        case .ok: return "正常"
        }
    }

    /// Menu-bar a11y uses slightly flatter state labels (no relative retry time).
    private static func menuBarStateDescription(for state: ProbeState) -> String {
        switch state {
        case .needsAuth: return "未检测到登录"
        case .rateLimited: return "限流中"
        case .unavailable: return "不可用"
        case .stale: return "数据陈旧"
        case .ok: return "无可显示额度"
        }
    }

    private static func menuBarDisplayableStateContext(for state: ProbeState) -> String? {
        switch state {
        case .rateLimited: return "限流中"
        case .unavailable: return "不可用"
        case .stale: return "数据陈旧"
        case .ok, .needsAuth: return nil
        }
    }

    private static func relativeString(for date: Date, relativeTo referenceDate: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: referenceDate)
    }
}
