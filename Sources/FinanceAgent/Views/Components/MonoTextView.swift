import AppKit
import SwiftUI

/// 只读等宽大文本视图（AppKit NSTextView 封装）。
///
/// 为什么不用 SwiftUI `Text`：本项目的 system/user prompt 动辄 4~5 万字符，
/// `Text` + `fixedSize(vertical:)` + `textSelection` 会在主线程做全量文本布局，
/// 直接把界面卡死。NSTextView 走非连续布局，同样内容毫秒级完成。
struct MonoTextView: NSViewRepresentable {
    var text: String
    var fontSize: CGFloat = 11
    /// 内容变化时自动滚到底部（用于流式输出）
    var autoScrollToBottom = false

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        guard let tv = scroll.documentView as? NSTextView else { return scroll }
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 6, height: 6)
        tv.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        tv.textColor = NSColor(Theme.fg2)
        // 非连续布局：大文本只排版可见区域
        tv.layoutManager?.allowsNonContiguousLayout = true
        tv.string = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        if tv.font?.pointSize != fontSize {
            tv.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        }
        guard tv.string != text else { return }
        let wasAtBottom = isScrolledToBottom(scroll)
        tv.string = text
        if autoScrollToBottom && wasAtBottom {
            tv.scrollToEndOfDocument(nil)
        }
    }

    private func isScrolledToBottom(_ scroll: NSScrollView) -> Bool {
        let visible = scroll.contentView.documentVisibleRect
        let total = scroll.documentView?.bounds.height ?? 0
        return visible.maxY >= total - 24
    }
}

/// 分段着色的只读大文本视图（用于流式输出：思考灰、正文白、提示黄）。
/// 同样出于性能原因走 NSTextView——流式每来一个 token 都会更新，
/// SwiftUI `Text` 在文本涨到上万字符后每次重排都会明显掉帧。
struct MonoRichTextView: NSViewRepresentable {
    struct Segment: Equatable {
        var text: String
        var color: Color
        var bold: Bool = false
    }

    var segments: [Segment]
    var fontSize: CGFloat = 11
    var autoScrollToBottom = true
    /// 每次 reset 递增，用于识别"内容被清空重来"——此时必须整体重建而非追加
    var generation: Int = 0

    /// 记录已渲染进度，使流式更新只追加尾部。
    /// 不这样做的话每个 token 都要重建整份 NSAttributedString 并整体替换 textStorage，
    /// 全文 4 万字符时是 O(n²)，主线程会被打爆，且每次替换都会清掉用户的选区。
    final class Coordinator {
        var renderedLengths: [Int] = [] // 每段已渲染的 UTF-16 长度
        var renderedFontSize: CGFloat = 0
        var renderedGeneration: Int = -1
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        if let tv = scroll.documentView as? NSTextView {
            tv.isEditable = false
            tv.isSelectable = true
            tv.drawsBackground = false
            tv.textContainerInset = NSSize(width: 10, height: 8)
            tv.layoutManager?.allowsNonContiguousLayout = true
            tv.usesFindBar = true
            tv.isIncrementalSearchingEnabled = true
            rebuildAll(tv, context.coordinator)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        let co = context.coordinator
        let wasAtBottom = isScrolledToBottom(scroll)

        // 需要整体重建的情况：内容被清空重来、字号改变、段数减少（防御）
        if co.renderedGeneration != generation
            || co.renderedFontSize != fontSize
            || segments.count < co.renderedLengths.count {
            rebuildAll(tv, co)
            if autoScrollToBottom && wasAtBottom { tv.scrollToEndOfDocument(nil) }
            return
        }

        // 常规路径：只把每段新增的尾部追加进去
        let delta = NSMutableAttributedString()
        var newLengths: [Int] = []
        newLengths.reserveCapacity(segments.count)
        for (i, seg) in segments.enumerated() {
            let already = i < co.renderedLengths.count ? co.renderedLengths[i] : 0
            let total = seg.text.utf16.count
            if total < already { // 同一段变短 = 内容被改写，退回整体重建
                rebuildAll(tv, co)
                if autoScrollToBottom && wasAtBottom { tv.scrollToEndOfDocument(nil) }
                return
            }
            if total > already {
                let tail = String(decoding: Array(seg.text.utf16.dropFirst(already)), as: UTF16.self)
                delta.append(NSAttributedString(string: tail, attributes: attrs(for: seg)))
            }
            newLengths.append(total)
        }
        guard delta.length > 0 else { return }

        tv.textStorage?.beginEditing()
        tv.textStorage?.append(delta)
        tv.textStorage?.endEditing()
        co.renderedLengths = newLengths
        if autoScrollToBottom && wasAtBottom { tv.scrollToEndOfDocument(nil) }
    }

    private func rebuildAll(_ tv: NSTextView, _ co: Coordinator) {
        let out = NSMutableAttributedString()
        var lengths: [Int] = []
        lengths.reserveCapacity(segments.count)
        for seg in segments {
            out.append(NSAttributedString(string: seg.text, attributes: attrs(for: seg)))
            lengths.append(seg.text.utf16.count)
        }
        tv.textStorage?.setAttributedString(out)
        co.renderedLengths = lengths
        co.renderedFontSize = fontSize
        co.renderedGeneration = generation
    }

    private func attrs(for seg: Segment) -> [NSAttributedString.Key: Any] {
        [
            .font: NSFont.monospacedSystemFont(
                ofSize: seg.bold ? fontSize - 1 : fontSize,
                weight: seg.bold ? .semibold : .regular
            ),
            .foregroundColor: NSColor(seg.color),
        ]
    }

    private func isScrolledToBottom(_ scroll: NSScrollView) -> Bool {
        let visible = scroll.contentView.documentVisibleRect
        let total = scroll.documentView?.bounds.height ?? 0
        return visible.maxY >= total - 24
    }
}
