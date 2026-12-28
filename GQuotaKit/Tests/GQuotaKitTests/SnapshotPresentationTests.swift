import Foundation
import Testing
@testable import GQuotaKit

private let catalog = ProviderRegistry.production.configs
private let ref = Date(timeIntervalSince1970: 1_700_000_000)

private func makeSnapshot(
    providerID: ProviderID,
    measures: [UsageMeasure] = [],
    state: ProbeState = .ok,
    windows: [UsageWindow]? = nil
) -> UsageSnapshot {
    let resolvedWindows = windows ?? measures.enumerated().map { index, measure in
        UsageWindow(
            label: "Window \(index)",
            measure: measure,
            resetsAt: nil,
            confidence: .exact,
            detail: nil
        )
    }
    return UsageSnapshot(
        providerID: providerID,
        windows: resolvedWindows,
        fetchedAt: ref,
        state: state
    )
}

@Test func presentBuildsIconSegmentsWithNeutralSlots() {
    let board = SnapshotPresentation.present(
        snapshots: [
            makeSnapshot(providerID: .openai, measures: [.usedFraction(0.80)]),
            makeSnapshot(providerID: .claude, measures: [.usedFraction(0.99)]),
        ],
        catalog: catalog,
        referenceDate: ref
    )

    #expect(board.iconSegments == [.usage(0.80), .neutral, .usage(0.99), .neutral, .neutral, .neutral, .neutral])
}

@Test func presentUsesEmptyIconSegmentsForColdStartAndAllAuthMissing() {
    #expect(
        SnapshotPresentation.present(snapshots: [], catalog: catalog, referenceDate: ref)
            .iconSegments.isEmpty
    )

    let board = SnapshotPresentation.present(
        snapshots: [
            makeSnapshot(providerID: .openai, state: .needsAuth),
            makeSnapshot(providerID: .gemini, state: .needsAuth),
        ],
        catalog: catalog,
        referenceDate: ref
    )
    #expect(board.iconSegments.isEmpty)
}

@Test func presentIconSegmentsKeepPreservedFailureWindows() {
    let board = SnapshotPresentation.present(
        snapshots: [
            makeSnapshot(
                providerID: .openai,
                measures: [.usedFraction(0.72)],
                state: .rateLimited(retryAfter: Date(timeIntervalSince1970: 1_700_000_300))
            ),
            makeSnapshot(
                providerID: .gemini,
                measures: [.remainingFraction(0.25)],
                state: .unavailable(reason: "temporary")
            ),
        ],
        catalog: catalog,
        referenceDate: ref
    )

    #expect(board.iconSegments == [.usage(0.72), .usage(0.75), .neutral, .neutral, .neutral, .neutral, .neutral])
}

@Test func presentSeveritiesFollowCatalogOrderAndTightestWindow() {
    let board = SnapshotPresentation.present(
        snapshots: [
            makeSnapshot(providerID: .gemini, measures: [.remainingFraction(0.60)]),
            makeSnapshot(providerID: .openai, measures: [.usedFraction(0.20), .usedFraction(0.95)]),
        ],
        catalog: catalog,
        referenceDate: ref
    )

    #expect(board.severities == [0.95, 0.40])
}

@Test func presentMenuBarAccessibilityCoversMissingConfiguredProviders() {
    let board = SnapshotPresentation.present(
        snapshots: [
            makeSnapshot(providerID: .openai, measures: [.usedFraction(0.72)]),
            makeSnapshot(providerID: .gemini, state: .needsAuth),
        ],
        catalog: catalog,
        referenceDate: ref
    )

    let label = board.menuBarAccessibilityLabel
    #expect(label.contains("OpenAI 72%"))
    #expect(label.contains("Gemini 未检测到登录"))
    #expect(label.contains("Claude 未检测到登录"))
    #expect(label.contains("Copilot 未检测到登录"))
    #expect(label.contains("OpenCode Go 未检测到登录"))
    #expect(label.contains("Command Code 未检测到登录"))
    #expect(label.contains("Grok") == false)
}

@Test func presentMenuBarAccessibilityKeepsStateContextForPreservedFailures() {
    let board = SnapshotPresentation.present(
        snapshots: [
            makeSnapshot(
                providerID: .openai,
                measures: [.usedFraction(0.72)],
                state: .rateLimited(retryAfter: Date(timeIntervalSince1970: 1_700_000_300))
            ),
            makeSnapshot(
                providerID: .gemini,
                measures: [.remainingFraction(0.25)],
                state: .unavailable(reason: "temporary")
            ),
        ],
        catalog: catalog,
        referenceDate: ref
    )

    let label = board.menuBarAccessibilityLabel
    #expect(label.contains("OpenAI 72%"))
    #expect(label.contains("限流中"))
    #expect(label.contains("Gemini 75%"))
    #expect(label.contains("不可用"))
}

@Test func presentAllProvidersHiddenWhenCatalogIsEmpty() {
    let board = SnapshotPresentation.present(
        snapshots: [makeSnapshot(providerID: .openai, measures: [.usedFraction(0.5)])],
        catalog: [],
        referenceDate: ref
    )

    #expect(board.panelContent == .allProvidersHidden)
    #expect(board.providerRows.isEmpty)
    #expect(board.iconSegments.isEmpty)
    #expect(board.menuBarAccessibilityLabel == "GQuota，所有厂商均已隐藏")
}

@Test func panelContentDistinguishesColdStartAllAuthMissingAndProviders() {
    #expect(SnapshotPresentation.panelContent(for: []) == .coldStart)
    #expect(
        SnapshotPresentation.panelContent(for: [
            makeSnapshot(providerID: .openai, state: .needsAuth),
            makeSnapshot(providerID: .gemini, state: .needsAuth),
        ]) == .allAuthMissing
    )
    #expect(
        SnapshotPresentation.panelContent(for: [
            makeSnapshot(providerID: .openai, measures: [.usedFraction(0.25)]),
            makeSnapshot(providerID: .gemini, state: .needsAuth),
        ]) == .providers
    )
}

@Test func rowExactUsageUsesSeveritySymbolPercentAndSemanticAccessibility() {
    let snapshot = makeSnapshot(
        providerID: .openai,
        windows: [
            UsageWindow(
                label: "5 小时窗口",
                measure: .usedFraction(0.92),
                resetsAt: Date(timeIntervalSince1970: 1_700_003_600),
                confidence: .exact,
                detail: nil
            ),
        ]
    )

    let presentation = SnapshotPresentation.row(
        for: snapshot,
        displayName: "OpenAI",
        referenceDate: ref
    )
    let row = presentation.windowRows.first
    #expect(presentation.providerName == "OpenAI")
    #expect(row?.statusText == "● 92%")
    #expect(abs((row?.progressValue ?? 0) - 0.92) < 1e-9)
    #expect(presentation.accessibilityLabel.contains("OpenAI，5 小时窗口已用 92%"))
    #expect(presentation.accessibilityLabel.contains("估算") == false)
}

@Test func rowShowsAllWindowsSortedBySeverity() {
    let snapshot = makeSnapshot(
        providerID: .cursor,
        windows: [
            UsageWindow(label: "本期额度", measure: .usedFraction(0.20), resetsAt: nil, confidence: .exact, detail: "Pro"),
            UsageWindow(label: "按需预算", measure: .usedFraction(0.92), resetsAt: nil, confidence: .exact, detail: "个人 · $92/$100"),
        ]
    )

    let presentation = SnapshotPresentation.row(for: snapshot, displayName: "Cursor", referenceDate: ref)
    #expect(presentation.windowRows.count == 2)
    #expect(presentation.windowRows[0].label == "按需预算")
    #expect(presentation.windowRows[0].statusText == "● 92%")
    #expect(presentation.windowRows[1].label == "本期额度")
}

@Test func rowEstimatedStaleAddsMarkers() {
    let snapshot = makeSnapshot(
        providerID: .gemini,
        state: .stale(since: Date(timeIntervalSince1970: 1_699_999_000)),
        windows: [
            UsageWindow(
                label: "gemini-2.5-pro",
                measure: .remainingFraction(0.25),
                resetsAt: nil,
                confidence: .estimated,
                detail: nil
            ),
        ]
    )

    let presentation = SnapshotPresentation.row(for: snapshot, displayName: "Gemini", referenceDate: ref)
    let row = presentation.windowRows.first
    #expect(row?.statusText == "◐ ~75% · 陈旧")
    #expect(presentation.accessibilityLabel.contains("估算"))
    #expect(presentation.accessibilityLabel.contains("数据陈旧"))
}

@Test func rowNeedsAuthUsesFallbackStatus() {
    let presentation = SnapshotPresentation.row(
        for: makeSnapshot(providerID: .gemini, state: .needsAuth),
        displayName: "Gemini",
        referenceDate: ref
    )
    #expect(presentation.fallbackStatusText == "未检测到登录")
    #expect(presentation.windowRows.isEmpty)
    #expect(presentation.accessibilityLabel == "Gemini，未检测到登录")
}

@Test func allAuthMissingCopyMentionsLoginSources() {
    #expect(SnapshotPresentation.allAuthMissingTitle.contains("CLI/IDE"))
    #expect(SnapshotPresentation.allAuthMissingHint.contains("codex"))
    #expect(SnapshotPresentation.allAuthMissingHint.contains("GitHub Copilot"))
    #expect(SnapshotPresentation.allAuthMissingHint.contains("Command Code"))
}
