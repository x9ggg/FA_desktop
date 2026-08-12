import Foundation

/// 程序确定性节点判定（§1.1 前置数据闸门、§2.3 五信号方向投票、§2.4 Always In）。
/// judgeDirection / judgeAlwaysIn 使用稳定的信号族与明确阈值。

struct NodeFill: Sendable {
    var nodeID: String
    var question: String
    var answer: String  // 是 / 否 / 中性
    var branch: String  // bullish / bearish / neutral / AIL / AIS / ""
    var reason: String
}

enum DecisionNodes {
    // MARK: - §1.1 前置数据闸门

    /// bars 非空 + OHLC 有效、≥20 根、EMA/ATR 非全 NaN。
    static func checkPreflightData(_ frame: KlineFrame) -> (ok: Bool, reason: String) {
        let bars = frame.bars
        if bars.isEmpty {
            return (false, "K线数据为空，无法分析。")
        }
        for bar in bars {
            let vals = [bar.open, bar.high, bar.low, bar.close]
            if vals.contains(where: { $0.isNaN || !$0.isFinite }) {
                return (false, "K\(bar.seq) 存在无效 OHLC 数据。")
            }
            if bar.high < bar.low {
                return (false, "K\(bar.seq) 最高价低于最低价，数据异常。")
            }
        }
        if bars.count < 20 {
            return (false, "已收盘K线仅 \(bars.count) 根（<20），数据量不足以诊断市场周期。")
        }
        if frame.indicators.ema20.allSatisfy({ $0.isNaN }) {
            return (false, "EMA20 指标全部为 NaN，指标预热失败。")
        }
        if frame.indicators.atr14.allSatisfy({ $0.isNaN }) {
            return (false, "ATR14 指标全部为 NaN，指标预热失败。")
        }
        return (true, "K线 \(bars.count) 根、OHLC 有效、EMA20/ATR14 已预热，数据量满足分析要求。")
    }

    // MARK: - §2.3 方向（五信号投票，简化可靠版）

    /// 返回 (direction, NodeFill)。五信号：EMA 斜率 / 近10棒收盘重心位移 /
    /// 趋势棒占比 / swing 结构 / 重叠度。
    static func judgeDirection(_ frame: KlineFrame) -> (String, NodeFill) {
        let bars = frame.bars
        guard bars.count >= 5 else {
            return ("neutral", NodeFill(
                nodeID: "2.3", question: "当前主导方向是多头、空头还是中性？",
                answer: "中性", branch: "neutral",
                reason: "K线不足 5 根，无法投票，默认中性。"
            ))
        }
        var bullVotes = 0
        var bearVotes = 0
        var details: [String] = []

        // 信号1：EMA20 斜率（最新 vs 5 棒前）
        let ema = frame.indicators.ema20
        if ema.count > 5, !ema[0].isNaN, !ema[5].isNaN {
            let slope = ema[0] - ema[5]
            let atr = frame.indicators.atr14.first ?? .nan
            let threshold = (!atr.isNaN && atr > 0) ? atr * 0.1 : abs(ema[0]) * 0.0002
            if slope > threshold { bullVotes += 1; details.append("EMA20斜率向上(+\(fmt(slope)))") }
            else if slope < -threshold { bearVotes += 1; details.append("EMA20斜率向下(\(fmt(slope)))") }
            else { details.append("EMA20斜率平缓") }
        } else {
            details.append("EMA20斜率不可用")
        }

        // 信号2：近10棒收盘重心位移（新5棒均值 vs 旧5棒均值）
        let window = Array(bars.prefix(10))
        if window.count >= 10 {
            let newerMean = window.prefix(5).map(\.close).reduce(0, +) / 5
            let olderMean = window.suffix(5).map(\.close).reduce(0, +) / 5
            let shift = newerMean - olderMean
            let atr = frame.indicators.atr14.first ?? .nan
            let threshold = (!atr.isNaN && atr > 0) ? atr * 0.3 : abs(newerMean) * 0.0005
            if shift > threshold { bullVotes += 1; details.append("近10棒收盘重心上移") }
            else if shift < -threshold { bearVotes += 1; details.append("近10棒收盘重心下移") }
            else { details.append("收盘重心持平") }
        }

        // 信号3：近10棒趋势棒占比
        let feats = KlineFeatures.computeKlineGeometryFeatures(frame, limit: 10)
        let bullTrend = feats.filter { $0.barType == "trend_bull" || $0.barType == "outside_bull" }.count
        let bearTrend = feats.filter { $0.barType == "trend_bear" || $0.barType == "outside_bear" }.count
        if bullTrend >= bearTrend + 2 { bullVotes += 1; details.append("阳趋势棒占优(\(bullTrend):\(bearTrend))") }
        else if bearTrend >= bullTrend + 2 { bearVotes += 1; details.append("阴趋势棒占优(\(bearTrend):\(bullTrend))") }
        else { details.append("趋势棒比例接近(\(bullTrend):\(bearTrend))") }

        // 信号4：swing 结构
        let mf = MarketFeatures.computeSimpleMarketFeatures(frame)
        switch mf.swingStructure {
        case "HH+HL": bullVotes += 1; details.append("波段结构 HH+HL")
        case "LL+LH": bearVotes += 1; details.append("波段结构 LL+LH")
        default: details.append("波段结构 \(mf.swingStructure)")
        }

        // 信号5：重叠度（高重叠削弱方向性 → 中性票）
        if let overlap = mf.overlapMean10 {
            if overlap >= 0.75 {
                details.append("近10棒重叠度高(\(fmt(overlap)))，方向性弱")
            } else if overlap <= 0.45 {
                // 低重叠强化已占优一侧
                if bullVotes > bearVotes { bullVotes += 1; details.append("低重叠(\(fmt(overlap)))强化多头") }
                else if bearVotes > bullVotes { bearVotes += 1; details.append("低重叠(\(fmt(overlap)))强化空头") }
                else { details.append("低重叠(\(fmt(overlap)))但方向未定") }
            } else {
                details.append("重叠度中等(\(fmt(overlap)))")
            }
        }

        let direction: String
        let answer: String
        if bullVotes >= bearVotes + 2 { direction = "bullish"; answer = "是" }
        else if bearVotes >= bullVotes + 2 { direction = "bearish"; answer = "是" }
        else { direction = "neutral"; answer = "中性" }

        let reason = "五信号投票 多头\(bullVotes)票/空头\(bearVotes)票 → \(direction)；" + details.joined(separator: "；")
        return (direction, NodeFill(
            nodeID: "2.3", question: "当前主导方向是多头、空头还是中性？",
            answer: answer, branch: direction, reason: reason
        ))
    }

    // MARK: - §2.4 Always In（简化版）

    /// 趋势棒比率 + EMA 斜率同向 → AIL/AIS，否则「否」。
    static func judgeAlwaysIn(_ frame: KlineFrame) -> NodeFill {
        let bars = frame.bars
        guard bars.count >= 8 else {
            return NodeFill(
                nodeID: "2.4", question: "市场是否处于 Always In 状态？",
                answer: "否", branch: "",
                reason: "近端K线不足 8 根，无法判定 Always In。"
            )
        }
        let feats = KlineFeatures.computeKlineGeometryFeatures(frame, limit: 8)
        let bullBars = feats.filter { $0.barType == "trend_bull" || $0.barType == "outside_bull" }.count
        let bearBars = feats.filter { $0.barType == "trend_bear" || $0.barType == "outside_bear" }.count

        var emaSlope = 0.0
        let ema = frame.indicators.ema20
        if ema.count > 5, !ema[0].isNaN, !ema[5].isNaN { emaSlope = ema[0] - ema[5] }

        let bullRatio = Double(bullBars) / 8.0
        let bearRatio = Double(bearBars) / 8.0

        if bullRatio >= 0.5 && emaSlope > 0 {
            return NodeFill(
                nodeID: "2.4", question: "市场是否处于 Always In 状态？",
                answer: "是", branch: "AIL",
                reason: "近8棒阳趋势棒 \(bullBars)/8 且 EMA20 斜率向上，判定持续看多（AIL）。"
            )
        }
        if bearRatio >= 0.5 && emaSlope < 0 {
            return NodeFill(
                nodeID: "2.4", question: "市场是否处于 Always In 状态？",
                answer: "是", branch: "AIS",
                reason: "近8棒阴趋势棒 \(bearBars)/8 且 EMA20 斜率向下，判定持续看空（AIS）。"
            )
        }
        return NodeFill(
            nodeID: "2.4", question: "市场是否处于 Always In 状态？",
            answer: "否", branch: "",
            reason: "近8棒趋势棒比率（阳\(bullBars)/阴\(bearBars)）与 EMA20 斜率未同向共振，非 Always In。"
        )
    }

    // MARK: - 程序预填充提示块

    /// 「## 程序预填充节点判断依据」中文块（§1.1 / §2.3 / §2.4 + 锁定说明）。
    static func renderProgramPrefillHint(_ frame: KlineFrame) -> String {
        let pf = checkPreflightData(frame)
        let (_, fill23) = judgeDirection(frame)
        let fill24 = judgeAlwaysIn(frame)

        var lines: [String] = [
            "## 程序预填充节点判断依据（§1.1 / §2.3 / §2.4，供 AI 参考）",
            "",
            "程序已确定性计算以下节点，结果将写入 gate_trace。"
                + "你可以在理解以下依据后，于 node_overrides 中提交有充分理由的覆盖。",
            "",
            "**§1.1 数据是否足够** → \(pf.ok ? "是" : "否")",
            "  依据：\(pf.reason)",
            "",
            "**§2.3 当前方向（多/空/中性）** → \(fill23.answer)"
                + (fill23.branch.isEmpty ? "" : "（branch=\(fill23.branch)）"),
            "  依据：\(fill23.reason)",
            "",
            "**§2.4 是否 Always In** → \(fill24.answer)"
                + (fill24.branch.isEmpty ? "" : "（branch=\(fill24.branch)）"),
            "  依据：\(fill24.reason)",
            "",
        ]
        lines.append(
            "⚠️ §1.1 为锁定节点不可覆盖。§2.3/§2.4 可通过 node_overrides 覆盖，但门槛较高：\n"
            + "  • §2.3 覆盖须指明具体 K 线序号+结构特征，且该特征超出五信号投票的计算范围；\n"
            + "  • §2.4 近端K8-K1为主判、背景K20-K1仅参考；覆盖须基于近端结构突变证据；\n"
            + "  • override_reason 必须具体，不接受「整体看跌」「感觉已变」等模糊描述。"
        )
        return lines.joined(separator: "\n")
    }

    /// 程序 gate_trace 节点（§1.1 / §2.3 / §2.4）供 Stage1Normalizer 注入。
    static func programGateNodes(_ frame: KlineFrame) -> [JSONValue] {
        let pf = checkPreflightData(frame)
        let (_, fill23) = judgeDirection(frame)
        let fill24 = judgeAlwaysIn(frame)
        let maxSeq = frame.bars.map(\.seq).max() ?? 1
        func node(_ id: String, _ q: String, _ answer: String, _ branch: String, _ reason: String, barRange: String) -> JSONValue {
            var o: [String: JSONValue] = [
                "node_id": .string(id),
                "question": .string(q),
                "answer": .string(answer),
                "reason": .string(reason),
                "bar_range": .string(barRange),
                "program_filled": .bool(true),
            ]
            if !branch.isEmpty { o["branch"] = .string(branch) }
            return .object(o)
        }
        return [
            node("1.1", "数据是否足够？", pf.ok ? "是" : "否", "", pf.reason,
                 barRange: "K\(maxSeq)-K1"),
            node("2.3", fill23.question, fill23.answer, fill23.branch, fill23.reason,
                 barRange: "K\(min(40, maxSeq))-K1"),
            node("2.4", fill24.question, fill24.answer, fill24.branch, fill24.reason,
                 barRange: "K\(min(8, maxSeq))-K1"),
        ]
    }

    private static func fmt(_ v: Double) -> String { String(format: "%.3f", v) }
}
