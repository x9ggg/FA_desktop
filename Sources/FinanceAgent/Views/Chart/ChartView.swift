import SwiftUI

/// K 线主图：Canvas 全量重绘。
/// bars newest-first，渲染 x = n-1-i（x=0 最老，最新在最右）。
struct ChartView: View {
    @ObservedObject var vm: WorkbenchViewModel

    @State private var viewport: ChartGeometry = .empty
    @State private var hasData = false
    @State private var userAdjusted = false
    @State private var dragStart: ChartGeometry?
    @State private var magnifyStart: ChartGeometry?
    @State private var hover: CGPoint?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            GeometryReader { proxy in
                Canvas(rendersAsynchronously: false) { context, size in
                    draw(context: context, size: size)
                }
                .background(ScrollWheelCatcher { deltaX, deltaY, location in
                    handleScroll(deltaX: deltaX, deltaY: deltaY, location: location, size: proxy.size)
                })
                .gesture(dragGesture(size: proxy.size))
                .simultaneousGesture(magnifyGesture(size: proxy.size))
                .onTapGesture(count: 2) { fitView() }
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p): hover = p
                    case .ended: hover = nil
                    }
                }
            }

            if vm.displayFrame?.bars.isEmpty ?? true {
                emptyStateGuide
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if vm.barsAvailClosed > 0,
                      vm.barsAvailClosed < vm.settings.general.analysisBarCount {
                shortFrameChip
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(10)
            }

            Button {
                fitView()
            } label: {
                Image(systemName: "arrow.up.left.and.down.right.magnifyingglass")
                    .foregroundColor(Theme.fg2)
            }
            .buttonStyle(.plain)
            .padding(6)
            .background(Theme.surface2.opacity(0.85))
            .cornerRadius(Theme.radius)
            .padding(8)
            .help("适配视图（最右 20 根K线）")
        }
        .background(Theme.chartBG)
        .onChange(of: vm.currentFrame) { autoFit() }
        .onChange(of: vm.isChartFrozen) { autoFit() }
        .onChange(of: vm.chartFitTrigger) { fitView() }
        .onAppear { autoFit() }
    }

    // MARK: - 空态与短帧提示

    /// 首屏三步引导：已完成的打勾，未完成的可点直达
    private var emptyStateGuide: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("三步开始分析")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(Theme.fg)
            stepRow(1, "配置 API Key", done: vm.hasAPIKey, action: { vm.showAISettings = true })
            stepRow(2, "获取行情数据", done: vm.barsAvailClosed > 0, action: { vm.startFetch() })
            stepRow(3, "提交分析", done: vm.display != nil, action: { vm.submitAnalysis() })
            Text("品种改动后需按回车或点「获取数据」才生效")
                .font(.system(size: 10))
                .foregroundColor(Theme.fg3)
                .padding(.top, 2)
        }
        .padding(16)
        .background(Theme.surface2.opacity(0.92))
        .cornerRadius(Theme.radius)
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Theme.surface4, lineWidth: 1))
        .fixedSize()
    }

    private func stepRow(_ n: Int, _ title: String, done: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(n).circle")
                .foregroundColor(done ? Theme.success : Theme.accent)
            if done {
                Text(title).font(.system(size: 12)).foregroundColor(Theme.fg2)
            } else {
                Button(title, action: action)
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Theme.accent)
            }
        }
    }

    /// 已收盘棒不够分析所需时的提示（图表照常画，不挡手势）
    private var shortFrameChip: some View {
        Button {
            vm.showGeneralSettings = true
        } label: {
            Text("图表 \(vm.barsAvailClosed) 根 / 分析需 \(vm.settings.general.analysisBarCount) 根"
                 + "（\(vm.selectedTimeframe)）· 点此调小")
                .font(.system(size: 10))
                .foregroundColor(Theme.warning)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Theme.surface2.opacity(0.9))
                .cornerRadius(4)
        }
        .buttonStyle(.plain)
        .help("已收盘K线不足，分析会被拒绝；可在通用设置里调小「分析K线数」")
    }

    // MARK: - 视口控制

    private var decisionPrices: [Double] {
        guard let d = vm.display, d.hasOrder || d.planLifecycle == .expired else { return [] }
        return [d.entry, d.tp1, d.tp2, d.sl].compactMap { $0 }
    }

    private func fitView() {
        guard let frame = vm.displayFrame, !frame.bars.isEmpty else { return }
        viewport = ChartGeometry.fitted(frame: frame, decisionPrices: decisionPrices)
        hasData = true
        userAdjusted = false
    }

    private func autoFit() {
        guard let frame = vm.displayFrame, !frame.bars.isEmpty else { return }
        if !hasData || !userAdjusted {
            viewport = ChartGeometry.fitted(frame: frame, decisionPrices: decisionPrices)
            hasData = true
        }
    }

    private func dragGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if dragStart == nil { dragStart = viewport }
                var g = dragStart!.laidOut(in: size)
                g.pan(dxPixels: value.translation.width, dyPixels: value.translation.height)
                viewport = g
                userAdjusted = true
            }
            .onEnded { _ in dragStart = nil }
    }

    private func magnifyGesture(size: CGSize) -> some Gesture {
        MagnificationGesture()
            .onChanged { scale in
                if magnifyStart == nil { magnifyStart = viewport }
                var g = magnifyStart!.laidOut(in: size)
                let anchor = g.screenToX(g.plotRect.midX)
                g.zoomX(factor: Double(scale), anchorX: anchor)
                viewport = g
                userAdjusted = true
            }
            .onEnded { _ in magnifyStart = nil }
    }

    private func handleScroll(deltaX: CGFloat, deltaY: CGFloat, location: CGPoint, size: CGSize) {
        var g = viewport.laidOut(in: size)
        if abs(deltaY) >= abs(deltaX) {
            // 滚轮：x 方向缩放为主，锚定鼠标位置
            let factor = pow(1.0015, Double(deltaY) * 3)
            g.zoomX(factor: factor, anchorX: g.screenToX(location.x))
        } else {
            g.pan(dxPixels: deltaX, dyPixels: 0)
        }
        viewport = g
        userAdjusted = true
    }

    // MARK: - 绘制

    private func draw(context: GraphicsContext, size: CGSize) {
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.chartBG))
        guard let frame = vm.displayFrame, !frame.bars.isEmpty else {
            return // 空态提示改由外层可点 overlay 承担（Canvas 里画不出按钮）
        }
        let geo = viewport.laidOut(in: size)
        let display = vm.display

        drawGridAndAxes(context, geo: geo, frame: frame)

        // 绘图区裁剪
        var plot = context
        plot.clip(to: Path(geo.plotRect))
        if let d = display {
            drawLevels(&plot, geo: geo, levels: d.levels)
        }
        drawCandles(&plot, geo: geo, frame: frame)
        drawEMA(&plot, geo: geo, frame: frame)
        drawSeqLabels(&plot, geo: geo, frame: frame)
        if let d = display, d.hasOrder || d.planLifecycle == .expired {
            drawDecisionOverlay(&plot, geo: geo, frame: frame, display: d)
        }

        drawCrosshair(context, geo: geo, frame: frame)
    }

    private func drawGridAndAxes(_ ctx: GraphicsContext, geo: ChartGeometry, frame: KlineFrame) {
        // 仅横向网格线（0.3 透明度）
        for tick in geo.yTicks() {
            let y = geo.yToScreen(tick)
            guard y >= geo.plotRect.minY, y <= geo.plotRect.maxY else { continue }
            var line = Path()
            line.move(to: CGPoint(x: geo.plotRect.minX, y: y))
            line.addLine(to: CGPoint(x: geo.plotRect.maxX, y: y))
            ctx.stroke(line, with: .color(Theme.fg3.opacity(0.3)), lineWidth: 0.5)
            ctx.draw(
                Text(formatPrice(tick, grouped: false)).font(Theme.mono(10)).foregroundColor(Theme.fg2),
                at: CGPoint(x: geo.plotRect.maxX + ChartGeometry.axisWidth / 2, y: y)
            )
        }
        // 底部时间刻度
        let n = frame.bars.count
        for x in geo.xTicks(barCount: n) {
            let i = n - 1 - x
            guard frame.bars.indices.contains(i) else { continue }
            let sx = geo.xToScreen(Double(x))
            guard sx >= geo.plotRect.minX, sx <= geo.plotRect.maxX else { continue }
            ctx.draw(
                Text(timeLabel(frame.bars[i].tsOpen)).font(Theme.mono(9)).foregroundColor(Theme.fg3),
                at: CGPoint(x: sx, y: geo.plotRect.maxY + ChartGeometry.axisHeight / 2)
            )
        }
    }

    private func timeLabel(_ tsMs: Double) -> String {
        // Market Display Time: exchange-local with series IANA zone (identity remains UTC epoch).
        TimeFormat.chartAxisLabel(
            tsMs,
            ianaTimeZone: vm.chartTimeZoneID,
            timeframe: vm.selectedTimeframe
        )
    }

    private func drawCandles(_ ctx: inout GraphicsContext, geo: ChartGeometry, frame: KlineFrame) {
        let n = frame.bars.count
        let iLo = max(0, n - 1 - Int(geo.xMax.rounded(.up)))
        let iHi = min(n - 1, n - 1 - Int(geo.xMin.rounded(.down)))
        guard iLo <= iHi else { return }
        let spacing = geo.barPixelWidth

        for i in iLo...iHi {
            let b = frame.bars[i]
            let x = Double(n - 1 - i)
            let cx = geo.xToScreen(x)
            let color = b.isBull ? Theme.chartUp : Theme.chartDown
            let widthFactor: CGFloat = b.closed ? 0.68 : 0.58
            let halfW = max(spacing * widthFactor / 2, 0.5)

            // 影线
            var wick = Path()
            wick.move(to: CGPoint(x: cx, y: geo.yToScreen(b.high)))
            wick.addLine(to: CGPoint(x: cx, y: geo.yToScreen(b.low)))
            ctx.stroke(wick, with: .color(b.closed ? color : color.opacity(0.6)), lineWidth: 1)

            // 实体（最小高度 1px）
            let yO = geo.yToScreen(b.open)
            let yC = geo.yToScreen(b.close)
            let top = min(yO, yC)
            let h = max(abs(yO - yC), 1)
            let body = CGRect(x: cx - halfW, y: top, width: halfW * 2, height: h)
            if b.closed {
                ctx.fill(Path(body), with: .color(color))
            } else {
                // forming：半透明填充 + 虚线描边
                ctx.fill(Path(body), with: .color(color.opacity(0.28)))
                ctx.stroke(
                    Path(body),
                    with: .color(color.opacity(0.85)),
                    style: StrokeStyle(lineWidth: 1.5, dash: [3, 2])
                )
            }
        }
    }

    private func drawSeqLabels(_ ctx: inout GraphicsContext, geo: ChartGeometry, frame: KlineFrame) {
        guard geo.barPixelWidth > 7 else { return } // 太密时不画
        let n = frame.bars.count
        let fontPt = CGFloat(vm.settings.general.chartSeqLabelFontPt)
        let iLo = max(0, n - 1 - Int(geo.xMax.rounded(.up)))
        let iHi = min(n - 1, n - 1 - Int(geo.xMin.rounded(.down)))
        guard iLo <= iHi else { return }
        for i in iLo...iHi {
            let b = frame.bars[i]
            guard b.closed, b.seq > 0, b.seq % 2 == 1 else { continue } // 只画奇数序号，跳过 forming
            let cx = geo.xToScreen(Double(n - 1 - i))
            let y = geo.yToScreen(b.high) - fontPt * 0.75
            ctx.draw(
                Text("#\(b.seq)").font(Theme.mono(fontPt)).foregroundColor(Theme.seqLabel),
                at: CGPoint(x: cx, y: y)
            )
        }
    }

    private func drawEMA(_ ctx: inout GraphicsContext, geo: ChartGeometry, frame: KlineFrame) {
        let n = frame.bars.count
        let ema = frame.indicators.ema20
        guard ema.count == n else { return }
        let formingLatest = !(frame.bars.first?.closed ?? true)
        // 只画可见区间（两端各多取一根，让折线连到画面外）。
        // 不裁剪的话缩放到局部时仍会构建全量点集，n=2000+ 时每帧都要建几千个点的 Path。
        let iLo = max(0, n - 1 - Int(geo.xMax.rounded(.up)) - 1)
        let iHi = min(n - 1, n - 1 - Int(geo.xMin.rounded(.down)) + 1)
        guard iLo <= iHi else { return }
        var path = Path()
        var penDown = false
        for i in stride(from: iHi, through: iLo, by: -1) { // 从最老画到最新
            let v = ema[i]
            if !v.isFinite {
                penDown = false
                continue
            }
            let p = CGPoint(x: geo.xToScreen(Double(n - 1 - i)), y: geo.yToScreen(v))
            if penDown {
                path.addLine(to: p)
            } else {
                path.move(to: p)
                penDown = true
            }
        }
        let alpha = formingLatest ? 0.55 : 1.0
        ctx.stroke(path, with: .color(Theme.emaLine.opacity(alpha)), lineWidth: 1)
    }

    private func drawLevels(_ ctx: inout GraphicsContext, geo: ChartGeometry, levels: [StructureLevelUI]) {
        for level in levels {
            let color = level.kind == "support" ? Theme.supportLine : Theme.resistanceLine
            if level.isZone {
                let yTop = geo.yToScreen(level.high)
                let yBot = geo.yToScreen(level.low)
                let band = CGRect(
                    x: geo.plotRect.minX, y: min(yTop, yBot),
                    width: geo.plotRect.width, height: abs(yBot - yTop)
                )
                ctx.fill(Path(band), with: .color(color.opacity(0.16)))
            }
            let y = geo.yToScreen(level.price)
            var line = Path()
            line.move(to: CGPoint(x: geo.plotRect.minX, y: y))
            line.addLine(to: CGPoint(x: geo.plotRect.maxX, y: y))
            ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1, dash: [5, 3]))
            drawEdgeLabel(&ctx, geo: geo, text: "\(level.label): \(level.formatted)", y: y, color: color)
        }
    }

    private func drawDecisionOverlay(
        _ ctx: inout GraphicsContext,
        geo: ChartGeometry,
        frame: KlineFrame,
        display: AnalysisDisplay
    ) {
        let lines: [(String, Double?, Color)] = [
            ("入场", display.entry, Theme.entryLine),
            ("TP1", display.tp1, Theme.tp1Line),
            ("TP2", display.tp2, Theme.tp2Line),
            ("止损", display.sl, Theme.slLine),
        ]
        // 过期方案：点线 + 半透明 + 标签写"（已过期）"
        let suppressed = display.planLifecycle == .expired
        let dash: [CGFloat] = suppressed ? [2, 4] : [6, 3]
        let alpha = suppressed ? 0.45 : 1.0
        let suffix = suppressed ? "（已过期）" : ""
        for (name, price, color) in lines {
            guard let price else { continue }
            let y = geo.yToScreen(price)
            var line = Path()
            line.move(to: CGPoint(x: geo.plotRect.minX, y: y))
            line.addLine(to: CGPoint(x: geo.plotRect.maxX, y: y))
            ctx.stroke(line, with: .color(color.opacity(alpha)), style: StrokeStyle(lineWidth: 1, dash: dash))
            drawEdgeLabel(&ctx, geo: geo,
                          text: "\(name): \(formatPrice(price))\(suffix)",
                          y: y, color: color.opacity(alpha))
        }
        // 方向标注：最新棒 × 入场价
        if let entry = display.entry {
            let long = display.isLongDirection
            let x = geo.xToScreen(Double(frame.bars.count - 1))
            ctx.draw(
                Text(long ? "▲" : "▼")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(long ? SemanticColor.green : SemanticColor.red),
                at: CGPoint(x: x, y: geo.yToScreen(entry) + (long ? 14 : -14))
            )
        }
    }

    /// 左缘吸附标签
    private func drawEdgeLabel(
        _ ctx: inout GraphicsContext, geo: ChartGeometry,
        text: String, y: CGFloat, color: Color
    ) {
        guard y > geo.plotRect.minY - 8, y < geo.plotRect.maxY + 8 else { return }
        let resolved = ctx.resolve(Text(text).font(Theme.mono(10)).foregroundColor(color))
        let size = resolved.measure(in: CGSize(width: 300, height: 40))
        let rect = CGRect(
            x: geo.plotRect.minX + 4, y: y - size.height / 2 - 1,
            width: size.width + 8, height: size.height + 2
        )
        ctx.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(Theme.chartBG.opacity(0.82)))
        ctx.draw(resolved, at: CGPoint(x: rect.midX, y: rect.midY))
    }

    private func drawCrosshair(_ ctx: GraphicsContext, geo: ChartGeometry, frame: KlineFrame) {
        guard let p = hover, geo.plotRect.contains(p) else { return }
        var v = Path()
        v.move(to: CGPoint(x: p.x, y: geo.plotRect.minY))
        v.addLine(to: CGPoint(x: p.x, y: geo.plotRect.maxY))
        var h = Path()
        h.move(to: CGPoint(x: geo.plotRect.minX, y: p.y))
        h.addLine(to: CGPoint(x: geo.plotRect.maxX, y: p.y))
        let style = StrokeStyle(lineWidth: 0.5, dash: [3, 3])
        ctx.stroke(v, with: .color(Theme.fg2.opacity(0.55)), style: style)
        ctx.stroke(h, with: .color(Theme.fg2.opacity(0.55)), style: style)

        // 价格标签（右轴）
        let price = geo.screenToY(p.y)
        let priceText = ctx.resolve(
            Text(formatPrice(price, grouped: false)).font(Theme.mono(10)).foregroundColor(Theme.fg)
        )
        let ps = priceText.measure(in: CGSize(width: 120, height: 20))
        let priceRect = CGRect(
            x: geo.plotRect.maxX + 2, y: p.y - ps.height / 2 - 2,
            width: ChartGeometry.axisWidth - 4, height: ps.height + 4
        )
        ctx.fill(Path(roundedRect: priceRect, cornerRadius: 3), with: .color(Theme.surface3))
        ctx.draw(priceText, at: CGPoint(x: priceRect.midX, y: priceRect.midY))

        // 时间标签（底部）
        let n = frame.bars.count
        let xIdx = Int(geo.screenToX(p.x).rounded())
        let barIdx = n - 1 - xIdx
        if frame.bars.indices.contains(barIdx) {
            let bar = frame.bars[barIdx]
            let seqPart = bar.seq > 0 ? " · #\(bar.seq)" : " · forming"
            let t = ctx.resolve(
                Text(TimeFormat.chartHoverLabel(
                    bar.tsOpen,
                    ianaTimeZone: vm.chartTimeZoneID,
                    seqPart: seqPart
                ))
                .font(Theme.mono(10)).foregroundColor(Theme.fg)
            )
            let ts = t.measure(in: CGSize(width: 240, height: 20))
            let sx = min(max(p.x, geo.plotRect.minX + ts.width / 2), geo.plotRect.maxX - ts.width / 2)
            let rect = CGRect(
                x: sx - ts.width / 2 - 4, y: geo.plotRect.maxY - ts.height - 6,
                width: ts.width + 8, height: ts.height + 4
            )
            ctx.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(Theme.surface3))
            ctx.draw(t, at: CGPoint(x: rect.midX, y: rect.midY))
        }
    }
}

// MARK: - 滚轮事件捕获（SwiftUI 无原生 scrollWheel）

private struct ScrollWheelCatcher: NSViewRepresentable {
    var onScroll: (CGFloat, CGFloat, CGPoint) -> Void

    func makeNSView(context: Context) -> ScrollCatcherNSView {
        let v = ScrollCatcherNSView()
        v.onScroll = onScroll
        return v
    }

    func updateNSView(_ nsView: ScrollCatcherNSView, context: Context) {
        nsView.onScroll = onScroll
    }

    final class ScrollCatcherNSView: NSView {
        var onScroll: ((CGFloat, CGFloat, CGPoint) -> Void)?

        override func scrollWheel(with event: NSEvent) {
            let p = convert(event.locationInWindow, from: nil)
            // 翻转 y：SwiftUI 坐标原点在左上
            let location = CGPoint(x: p.x, y: bounds.height - p.y)
            onScroll?(event.scrollingDeltaX, event.scrollingDeltaY, location)
        }
    }
}
