import Foundation

/// 策略文件路由（纯函数）。
enum StrategyRouter {
    static let bullishChannelFiles = ["上涨通道分析识别.txt", "上涨通道交易策略.txt"]
    static let bearishChannelFiles = ["下跌通道分析识别.txt", "下跌通道交易策略.txt"]
    static let channelWidthFile = "文件13-窄通道与宽通道策略.txt"
    static let bullishSpikeFiles = ["极速上涨分析识别.txt", "极速上涨交易策略.txt"]
    static let bearishSpikeFiles = ["极速下跌分析识别.txt", "极速下跌交易策略.txt"]
    static let rangeFiles = ["震荡区间分析识别.txt", "震荡区间交易策略.txt"]

    static let wedgeFile = "文件14-楔形形态分析交易.txt"
    static let reversalFile = "文件15-二次入场机会.txt"
    static let breakoutFailureFile = "文件18-突破失败与突破测试.txt"
    static let h1h2File = "文件19-H1H2-L1L2计数.txt"
    static let alwaysInFile = "文件20-AlwaysIn与20GB.txt"
    static let barbwireFile = "文件21-铁丝网与无交易环境.txt"
    static let magnetFile = "文件22-信号失败后的磁力位.txt"
    static let finalFlagFile = "文件24-最终旗形与趋势末端.txt"
    static let mtrFile = "文件25-主要趋势反转MTR.txt"
    static let triangleFile = "文件27-三角形与收敛形态.txt"
    static let doubleTopBottomFile = "文件28-双重顶底与微型结构.txt"

    static let channelStates: Set<String> = ["micro_channel", "tight_channel", "normal_channel", "broad_channel"]
    static let rangeStates: Set<String> = ["trading_range", "trending_tr"]
    static let skipStates: Set<String> = ["extreme_tr", "unknown"]

    /// 阶段一任务区固定文件
    static let stage1TaskPromptTxtFiles = ["市场诊断框架.txt", "文件16-K线信号识别.txt"]
    /// 共享 system 固定文件
    static let commonSystemPromptTxtFiles = ["提示词大纲_人设与思维方式.txt", "二元决策.txt"]
    /// 阶段二常驻文件
    static let stage2BasePromptTxtFiles = [
        "逐棒分析检查单.txt",
        "文件16-K线信号识别.txt",
        "文件17-止损和止盈与仓位管理.txt",
        "文件23-MeasuredMove与结构目标.txt",
    ]
    /// 全量策略库（load_full=true 时）
    static let stage2FullStrategyPromptTxtFiles = [
        "上涨通道分析识别.txt", "上涨通道交易策略.txt",
        "下跌通道分析识别.txt", "下跌通道交易策略.txt",
        "极速上涨分析识别.txt", "极速上涨交易策略.txt",
        "极速下跌分析识别.txt", "极速下跌交易策略.txt",
        "震荡区间分析识别.txt", "震荡区间交易策略.txt",
        "文件13-窄通道与宽通道策略.txt", "文件14-楔形形态分析交易.txt",
        "文件15-二次入场机会.txt", "文件18-突破失败与突破测试.txt",
        "文件19-H1H2-L1L2计数.txt", "文件20-AlwaysIn与20GB.txt",
        "文件21-铁丝网与无交易环境.txt", "文件22-信号失败后的磁力位.txt",
        "文件24-最终旗形与趋势末端.txt", "文件25-主要趋势反转MTR.txt",
        "文件27-三角形与收敛形态.txt", "文件28-双重顶底与微型结构.txt",
    ]

    // MARK: - 路由

    /// 按阶段一诊断路由阶段二策略文件（稳定去重保序）。
    static func routeStrategyFiles(stage1: JSONValue, frame: KlineFrame? = nil) -> [String] {
        let cp = stage1["cycle_position"].stringValue ?? "unknown"
        let direction = stage1["direction"].stringValue ?? "neutral"
        let patterns = Set(PatternRouting.mergeDetectedPatterns(stage1, frame: frame))
        let spikeStage = stage1["spike_stage"].stringValue
        let alternativeCP = stage1["alternative_cycle_position"].stringValue

        var files: [String] = []
        files.append(contentsOf: baseFilesForCycle(cp, direction: direction, spikeStage: spikeStage))

        // 近端尖峰同向时追加尖峰文件
        let recentSpike = stage1["trend_context"]["recent_spike"].stringValue
        if recentSpike == "bullish" && cp != "spike" && direction == "bullish" {
            files.append(contentsOf: bullishSpikeFiles)
        } else if recentSpike == "bearish" && cp != "spike" && direction == "bearish" {
            files.append(contentsOf: bearishSpikeFiles)
        }

        // alternative_cycle 二跑
        if let alt = alternativeCP, !alt.isEmpty, alt != cp {
            files.append(contentsOf: baseFilesForCycle(alt, direction: direction, spikeStage: nil))
        }

        // 形态叠加（11 条）
        if patterns.contains("wedge") { files.append(wedgeFile) }
        if channelStates.contains(cp)
            || patterns.contains("reversal_attempt") || patterns.contains("mtr")
            || patterns.contains("final_flag") || patterns.contains("h2") || patterns.contains("l2") {
            files.append(reversalFile)
        }
        if patterns.contains("mtr") { files.append(mtrFile) }
        if patterns.contains("final_flag") { files.append(finalFlagFile) }
        if channelStates.contains(cp) || !patterns.isDisjoint(with: ["h1", "h2", "l1", "l2"]) {
            files.append(h1h2File)
        }
        if !patterns.isDisjoint(with: ["breakout_failure", "failed_breakout", "breakout_test", "breakout_pullback"]) {
            files.append(breakoutFailureFile)
        }
        if !patterns.isDisjoint(with: ["always_in", "ail", "ais", "20gb", "gap_bar"]) {
            files.append(alwaysInFile)
        }
        if rangeStates.contains(cp) || !patterns.isDisjoint(with: ["barbwire", "wire", "overlap", "middle_range"]) {
            files.append(barbwireFile)
        }
        if !patterns.isDisjoint(with: ["failed_signal", "breakout_failure", "failed_breakout", "magnet", "trapped_traders"]) {
            files.append(magnetFile)
        }
        if !patterns.isDisjoint(with: ["ascending_triangle", "descending_triangle", "symmetrical_triangle", "expanding_triangle"]) {
            files.append(triangleFile)
        }
        if patterns.contains("double_top_bottom") { files.append(doubleTopBottomFile) }

        return stableDedupe(files)
    }

    /// 阶段二 user 区加载的 txt 列表（load_full=false 时剔除反向文件 + 追加 4 常驻，去重保序）。
    static func stage2UserTaskTxtFiles(
        strategyFiles: [String],
        direction: String,
        loadFullStrategyLibrary: Bool
    ) -> [String] {
        let routed = strategyFiles.filter { !$0.isEmpty }
        var core: [String]
        if loadFullStrategyLibrary {
            core = stage2FullStrategyPromptTxtFiles + stage2BasePromptTxtFiles
        } else {
            let dirKey = direction.trimmingCharacters(in: .whitespaces).lowercased()
            var skip: Set<String> = []
            if dirKey == "bullish" {
                skip.formUnion(bearishChannelFiles)
                skip.formUnion(bearishSpikeFiles)
            } else if dirKey == "bearish" {
                skip.formUnion(bullishChannelFiles)
                skip.formUnion(bullishSpikeFiles)
            }
            core = routed.filter { !skip.contains($0) }
            core.append(contentsOf: stage2BasePromptTxtFiles)
        }
        return stableDedupe(core)
    }

    // MARK: - 内部

    private static func baseFilesForCycle(_ cp: String, direction: String, spikeStage: String?) -> [String] {
        var files: [String] = []

        // spike transitioning 已表现为通道
        if cp == "spike" && spikeStage == "transitioning" {
            return channelFiles(direction)
        }

        if channelStates.contains(cp) {
            files.append(contentsOf: channelFiles(direction))
            if cp == "micro_channel", let ss = spikeStage, ss == "active" || ss == "ending" {
                if direction == "bullish" { files.append(contentsOf: bullishSpikeFiles) }
                else if direction == "bearish" { files.append(contentsOf: bearishSpikeFiles) }
            }
        } else if cp == "spike" {
            if direction == "bullish" { files.append(contentsOf: bullishSpikeFiles) }
            else if direction == "bearish" { files.append(contentsOf: bearishSpikeFiles) }
            if spikeStage == "ending" { files.append(contentsOf: channelFiles(direction)) }
        } else if rangeStates.contains(cp) {
            files.append(contentsOf: rangeFiles)
        } else if skipStates.contains(cp) {
            // 不交易，不加载
        }
        return files
    }

    private static func channelFiles(_ direction: String) -> [String] {
        var files: [String] = []
        if direction == "bullish" {
            files.append(contentsOf: bullishChannelFiles)
        } else if direction == "bearish" {
            files.append(contentsOf: bearishChannelFiles)
        } else {
            // 中性通道：不加载方向文件，预载区间策略供边界限价
            files.append(contentsOf: rangeFiles)
        }
        files.append(channelWidthFile)
        return files
    }

    static func stableDedupe(_ files: [String]) -> [String] {
        var seen: Set<String> = []
        var out: [String] = []
        for f in files where !seen.contains(f) {
            seen.insert(f)
            out.append(f)
        }
        return out
    }
}
