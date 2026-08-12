import Foundation

// MARK: - Forecast Conflict (ADR-0029, CONTEXT: Forecast Conflict)

/// Visible disagreement between a Model Forecast Probability and a Reference Trading Plan.
///
/// Both the forecast and the plan remain unchanged. Forecast Conflict is display/record only:
/// it must never approve, veto, reverse, rewrite, or force no-plan on a Reference Trading Plan.
struct ForecastConflict: Equatable, Sendable, Codable {
    static let kind = "forecast_conflict"

    /// Plan order direction as stored on the decision (`做多` / `做空`).
    var planDirection: String
    /// Cycle forecast direction key when that was the conflicting signal (`bullish` / `bearish` / `neutral`).
    var cycleForecastDirection: String?
    /// Next-bar forecast direction key when that was a conflicting signal.
    var nextBarForecastDirection: String?
    /// Human-readable note (display / trace).
    var note: String

    /// Canonical explanatory note used when a conflict is recorded.
    static let defaultNote =
        "预测与方案方向不一致；预测不否决、不批准、不反转 Reference Trading Plan。"

    /// Whether this record represents an actual conflict (at least one forecast side disagrees).
    var isConflict: Bool {
        cycleForecastDirection != nil || nextBarForecastDirection != nil
    }

    /// Forecast Conflict never participates in plan governance.
    /// Always `false` so callers cannot treat conflict as a safety veto.
    var forcesNoPlan: Bool { false }
    var rewritesPlan: Bool { false }
    var reversesPlanDirection: Bool { false }
    var approvesPlan: Bool { false }

    func asJSON() -> JSONValue {
        var obj: [String: JSONValue] = [
            "kind": .string(Self.kind),
            "plan_direction": .string(planDirection),
            "note": .string(note),
            // Explicit governance non-intervention flags (tests / consumers).
            "forces_no_plan": .bool(false),
            "rewrites_plan": .bool(false),
            "reverses_plan_direction": .bool(false),
            "approves_plan": .bool(false),
        ]
        if let cycleForecastDirection {
            obj["cycle_forecast_direction"] = .string(cycleForecastDirection)
        }
        if let nextBarForecastDirection {
            obj["next_bar_forecast_direction"] = .string(nextBarForecastDirection)
        }
        return .object(obj)
    }

    static func fromJSON(_ value: JSONValue) -> ForecastConflict? {
        guard let obj = value.objectValue,
              (obj["kind"]?.stringValue ?? Self.kind) == Self.kind
        else { return nil }
        guard let planDirection = obj["plan_direction"]?.stringValue else { return nil }
        return ForecastConflict(
            planDirection: planDirection,
            cycleForecastDirection: obj["cycle_forecast_direction"]?.stringValue,
            nextBarForecastDirection: obj["next_bar_forecast_direction"]?.stringValue,
            note: obj["note"]?.stringValue ?? Self.defaultNote
        )
    }
}

// MARK: - Detection (pure; no plan mutation)

enum ForecastConflictDetector {
    /// Detect Forecast Conflict between a Reference Trading Plan and model forecasts.
    ///
    /// - Parameters:
    ///   - planOrderType: Normalized order type; only plan types participate.
    ///   - planDirection: `做多` / `做空` (or aliases already normalized).
    ///   - cycleForecastDirection: next_cycle_prediction.direction when predictable.
    ///   - cycleUnpredictable: when true, cycle side is ignored.
    ///   - nextBarForecastDirection: next_bar_prediction.direction when predictable.
    ///   - nextBarUnpredictable: when true, next-bar side is ignored.
    /// - Returns: A `ForecastConflict` when directions oppose, otherwise `nil`.
    ///
    /// Opposing pairs only: long vs bearish, short vs bullish.
    /// Neutral forecasts do not create a conflict.
    static func detect(
        planOrderType: String,
        planDirection: String,
        cycleForecastDirection: String?,
        cycleUnpredictable: Bool,
        nextBarForecastDirection: String? = nil,
        nextBarUnpredictable: Bool = true
    ) -> ForecastConflict? {
        guard ReferenceOrderType.planTypes.contains(planOrderType) else { return nil }

        let planBull = planDirection == "做多" || planDirection.lowercased() == "long"
            || planDirection.lowercased() == "buy"
        let planBear = planDirection == "做空" || planDirection.lowercased() == "short"
            || planDirection.lowercased() == "sell"
        guard planBull || planBear else { return nil }

        var cycleSide: String?
        if !cycleUnpredictable, let raw = cycleForecastDirection?.trimmingCharacters(in: .whitespaces).lowercased(),
           !raw.isEmpty {
            if (planBull && raw == "bearish") || (planBear && raw == "bullish") {
                cycleSide = raw
            }
        }

        var barSide: String?
        if !nextBarUnpredictable, let raw = nextBarForecastDirection?.trimmingCharacters(in: .whitespaces).lowercased(),
           !raw.isEmpty {
            if (planBull && raw == "bearish") || (planBear && raw == "bullish") {
                barSide = raw
            }
        }

        guard cycleSide != nil || barSide != nil else { return nil }

        return ForecastConflict(
            planDirection: planDirection,
            cycleForecastDirection: cycleSide,
            nextBarForecastDirection: barSide,
            note: ForecastConflict.defaultNote
        )
    }
}
