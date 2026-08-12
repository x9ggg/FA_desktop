import UserNotifications
import XCTest
@testable import FinanceAgentCore

/// Issue #6: Immediate Opportunity Notice → macOS local notification (no prices).
final class LocalOpportunityNotificationTests: XCTestCase {

    // MARK: - Copy invariants

    func testNotificationCopyHasNoPriceFieldsOrAvoidWording() {
        let text = ImmediateOpportunityNotificationCopy.allText
        XCTAssertFalse(text.isEmpty)
        XCTAssertFalse(
            ImmediateOpportunityNotificationCopy.containsForbiddenWording(text),
            "notification copy must not use CONTEXT _Avoid_ terms or price-field names"
        )
        XCTAssertFalse(
            ImmediateOpportunityNotificationCopy.containsPriceLikeDigits(text),
            "notification copy must not embed price-like decimals"
        )
        // Explicit field names from acceptance criteria.
        for banned in ["入场价", "止损价", "止盈价"] {
            XCTAssertFalse(text.contains(banned), "must not contain \(banned)")
        }
        // Semantic: recheck live price, not place an order.
        XCTAssertTrue(text.contains("即时机会"))
        XCTAssertTrue(text.contains("核对") || text.contains("当前价"))
    }

    func testForbiddenDetectorCatchesAvoidAndPriceTokens() {
        XCTAssertTrue(
            ImmediateOpportunityNotificationCopy.containsForbiddenWording("发现下单机会请操作")
        )
        XCTAssertTrue(
            ImmediateOpportunityNotificationCopy.containsForbiddenWording("entry_price=100")
        )
        XCTAssertTrue(ImmediateOpportunityNotificationCopy.containsPriceLikeDigits("入场 1234.56"))
        XCTAssertFalse(
            ImmediateOpportunityNotificationCopy.containsForbiddenWording(
                ImmediateOpportunityNotificationCopy.body
            )
        )
    }

    // MARK: - Settings default + decode

    func testNotifySettingDefaultsOn() {
        let g = GeneralSettings()
        XCTAssertTrue(g.notifyOnImmediateOpportunity)
        let app = AppSettings()
        XCTAssertTrue(app.general.notifyOnImmediateOpportunity)
    }

    func testMissingNotifyKeyDefaultsOn() throws {
        let json = """
        {
          "general": {
            "alert_on_order_opportunity": false,
            "last_symbol": "XAUUSD"
          }
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertTrue(
            decoded.general.notifyOnImmediateOpportunity,
            "absent key must default to on (fresh-semantics via decode fallback)"
        )
        XCTAssertFalse(decoded.general.alertOnOrderOpportunity)
    }

    func testNotifySettingRoundTrip() throws {
        var settings = AppSettings()
        settings.general.notifyOnImmediateOpportunity = false
        let data = try JSONEncoder().encode(settings)
        let json = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(json.contains("notify_on_immediate_opportunity"))
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertFalse(decoded.general.notifyOnImmediateOpportunity)
    }

    // MARK: - Delivery gate

    func testShouldAttemptOnlyWhenEnabledAndImmediateNotice() {
        XCTAssertTrue(
            LocalOpportunityNotificationGate.shouldAttempt(
                settingEnabled: true, hasImmediateNotice: true
            )
        )
        XCTAssertFalse(
            LocalOpportunityNotificationGate.shouldAttempt(
                settingEnabled: false, hasImmediateNotice: true
            )
        )
        XCTAssertFalse(
            LocalOpportunityNotificationGate.shouldAttempt(
                settingEnabled: true, hasImmediateNotice: false
            )
        )
        XCTAssertFalse(
            LocalOpportunityNotificationGate.shouldAttempt(
                settingEnabled: false, hasImmediateNotice: false
            )
        )
    }

    func testActionRequestsAuthOnlyWhenNotDetermined() {
        XCTAssertEqual(
            LocalOpportunityNotificationGate.action(
                settingEnabled: true,
                hasImmediateNotice: true,
                authorizationStatus: .notDetermined
            ),
            .requestThenDeliverIfGranted
        )
        XCTAssertEqual(
            LocalOpportunityNotificationGate.action(
                settingEnabled: true,
                hasImmediateNotice: true,
                authorizationStatus: .authorized
            ),
            .deliver
        )
        XCTAssertEqual(
            LocalOpportunityNotificationGate.action(
                settingEnabled: true,
                hasImmediateNotice: true,
                authorizationStatus: .provisional
            ),
            .deliver
        )
        // User refused: never re-prompt.
        XCTAssertEqual(
            LocalOpportunityNotificationGate.action(
                settingEnabled: true,
                hasImmediateNotice: true,
                authorizationStatus: .denied
            ),
            .skip
        )
    }

    func testActionSkipsWhenSettingOffOrNoNoticeEvenIfAuthorized() {
        XCTAssertEqual(
            LocalOpportunityNotificationGate.action(
                settingEnabled: false,
                hasImmediateNotice: true,
                authorizationStatus: .authorized
            ),
            .skip
        )
        XCTAssertEqual(
            LocalOpportunityNotificationGate.action(
                settingEnabled: true,
                hasImmediateNotice: false,
                authorizationStatus: .authorized
            ),
            .skip
        )
        XCTAssertEqual(
            LocalOpportunityNotificationGate.action(
                settingEnabled: true,
                hasImmediateNotice: false,
                authorizationStatus: .notDetermined
            ),
            .skip
        )
    }
}
