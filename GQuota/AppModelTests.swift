import GQuotaKit
@testable import GQuota
import XCTest

final class AppModelTests: XCTestCase {
    func testShouldNotifyRespectsCooldown() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertTrue(AppModel.shouldNotify(providerID: .openai, now: now, lastNotified: [:], cooldown: 1_800))
        XCTAssertFalse(AppModel.shouldNotify(
            providerID: .openai, now: now,
            lastNotified: [.openai: now.addingTimeInterval(-60)], cooldown: 1_800
        ))
        XCTAssertTrue(AppModel.shouldNotify(
            providerID: .openai, now: now,
            lastNotified: [.openai: now.addingTimeInterval(-2_000)], cooldown: 1_800
        ))
    }

    func testShouldPostNotificationRespectsEnabledSwitch() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertFalse(AppModel.shouldPostNotification(
            enabled: false, providerID: .openai, now: now, lastNotified: [:], cooldown: 1_800
        ))
        XCTAssertTrue(AppModel.shouldPostNotification(
            enabled: true, providerID: .openai, now: now, lastNotified: [:], cooldown: 1_800
        ))
        XCTAssertFalse(AppModel.shouldPostNotification(
            enabled: true, providerID: .openai, now: now,
            lastNotified: [.openai: now.addingTimeInterval(-60)], cooldown: 1_800
        ))
    }
}
