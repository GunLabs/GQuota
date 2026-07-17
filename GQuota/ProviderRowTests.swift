import GQuotaKit
@testable import GQuota
import XCTest

/// View wiring smoke tests — presentation semantics live in GQuotaKit SnapshotPresentationTests.
final class ProviderRowTests: XCTestCase {
    func testProviderRowAcceptsPresentationModel() {
        let presentation = SnapshotPresentation.row(
            for: UsageSnapshot(
                providerID: .openai,
                windows: [
                    UsageWindow(
                        label: "5 小时窗口",
                        measure: .usedFraction(0.5),
                        resetsAt: nil,
                        confidence: .exact,
                        detail: nil
                    ),
                ],
                fetchedAt: Date(),
                state: .ok
            ),
            displayName: "OpenAI",
            referenceDate: Date()
        )

        let view = ProviderRow(presentation: presentation)
        XCTAssertEqual(view.presentation.providerName, "OpenAI")
        XCTAssertEqual(view.presentation.windowRows.count, 1)
    }
}
