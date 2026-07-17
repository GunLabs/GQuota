import GQuotaKit
@testable import GQuota
import XCTest

/// Copy constants stay on SnapshotPresentation; panel only renders board.panelContent.
final class MenuBarPanelTests: XCTestCase {
    func testAllAuthMissingCopyIsSharedFromSnapshotPresentation() {
        XCTAssertTrue(SnapshotPresentation.allAuthMissingTitle.contains("CLI/IDE"))
        XCTAssertTrue(SnapshotPresentation.allAuthMissingHint.contains("codex"))
        XCTAssertTrue(SnapshotPresentation.allAuthMissingHint.contains("gemini"))
        XCTAssertTrue(SnapshotPresentation.allAuthMissingHint.contains("claude"))
        XCTAssertTrue(SnapshotPresentation.allAuthMissingHint.contains("gh"))
        XCTAssertTrue(SnapshotPresentation.allAuthMissingHint.contains("GitHub Copilot"))
    }
}
