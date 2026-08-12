import Foundation
import UserNotifications

// MARK: - Fixed copy (no prices; Immediate Opportunity Notice semantics)

/// Fixed system-notification copy for Immediate Opportunity Notice (no price interpolation).
enum ImmediateOpportunityNotificationCopy {
    static let title = "即时机会提示"
    static let body = "有即时机会，请核对当前价格后再决定。"

    /// CONTEXT _Avoid_ terms and plan price field names — copy must never include these.
    static let forbiddenSubstrings: [String] = [
        "下单机会",
        "该下单",
        "自动下单",
        "入场价",
        "止损价",
        "止盈价",
        "entry_price",
        "stop_loss",
        "take_profit",
        "Market order",
        "market order",
        "市价指令",
    ]

    static var allText: String { title + "\n" + body }

    static func containsForbiddenWording(_ text: String) -> Bool {
        forbiddenSubstrings.contains { text.localizedCaseInsensitiveContains($0) }
    }

    /// True when text embeds decimal number tokens that could be price levels.
    static func containsPriceLikeDigits(_ text: String) -> Bool {
        let pattern = #"\d+[.,]\d+"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }
}

// MARK: - Delivery gate (pure; unit-tested)

enum LocalNotificationDeliveryAction: Equatable {
    case requestThenDeliverIfGranted
    case deliver
    /// Setting off, no notice, or authorization denied (do not re-prompt).
    case skip
}

enum LocalOpportunityNotificationGate {
    static func shouldAttempt(settingEnabled: Bool, hasImmediateNotice: Bool) -> Bool {
        settingEnabled && hasImmediateNotice
    }

    /// Denied → `.skip` so we never re-present the system authorization dialog.
    static func action(
        settingEnabled: Bool,
        hasImmediateNotice: Bool,
        authorizationStatus: UNAuthorizationStatus
    ) -> LocalNotificationDeliveryAction {
        guard shouldAttempt(settingEnabled: settingEnabled, hasImmediateNotice: hasImmediateNotice) else {
            return .skip
        }
        switch authorizationStatus {
        case .notDetermined:
            return .requestThenDeliverIfGranted
        case .authorized, .provisional, .ephemeral:
            return .deliver
        case .denied:
            return .skip
        @unknown default:
            return .skip
        }
    }
}

// MARK: - UNUserNotificationCenter delivery

/// macOS local delivery for Immediate Opportunity Notice (system framework only).
enum LocalOpportunityNotifier {
    private static let requestIDPrefix = "fa.immediate-opportunity."

    static func notifyImmediateOpportunityIfNeeded(
        settingEnabled: Bool,
        hasImmediateNotice: Bool,
        center: UNUserNotificationCenter = .current()
    ) {
        guard LocalOpportunityNotificationGate.shouldAttempt(
            settingEnabled: settingEnabled,
            hasImmediateNotice: hasImmediateNotice
        ) else { return }

        center.getNotificationSettings { settings in
            let next = LocalOpportunityNotificationGate.action(
                settingEnabled: settingEnabled,
                hasImmediateNotice: hasImmediateNotice,
                authorizationStatus: settings.authorizationStatus
            )
            switch next {
            case .skip:
                return
            case .deliver:
                postImmediateOpportunity(center: center)
            case .requestThenDeliverIfGranted:
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    guard granted else { return }
                    postImmediateOpportunity(center: center)
                }
            }
        }
    }

    private static func postImmediateOpportunity(center: UNUserNotificationCenter) {
        let content = UNMutableNotificationContent()
        content.title = ImmediateOpportunityNotificationCopy.title
        content.body = ImmediateOpportunityNotificationCopy.body
        content.sound = .default
        let id = requestIDPrefix + UUID().uuidString
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        center.add(request, withCompletionHandler: nil)
    }
}
