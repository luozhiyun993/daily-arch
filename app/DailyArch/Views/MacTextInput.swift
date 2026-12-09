#if os(macOS)
import AppKit
import SwiftUI

/// Mac 上的多行输入框：随内容长高，到了最多行数之后在里面滚动，右边有一条滚动条，滚轮和触控板都能滚。
///
/// SwiftUI 的竖排 TextField 在 Mac 上超出行数之后没有滚动条，也不能用滚轮滚，长一点的内容回头看很费劲，
/// 所以这里直接包系统的文本框。回车发送，Shift 或 Option 加回车换行，Esc 让出焦点。
struct MacTextInput: View {
    @Binding var text: String
    let prompt: String
    var font: NSFont = .systemFont(ofSize: 14)
    var lineSpacing: CGFloat = 0
    /// 最少和最多显示几行。
    var lines: ClosedRange<Int> = 1...4
    var focusOnAppear = false
    var identifier: String?
    var focusChanged: (Bool) -> Void = { _ in }
    let submit: () -> Void

    @State private var height: CGFloat = 0

    var body: some View {
        Field(parent: self, height: $height)
            .frame(height: max(height, 1))
    }

    private struct Field: NSViewRepresentable {
        let parent: MacTextInput
        @Binding var height: CGFloat

        func makeCoordinator() -> Coordinator { Coordinator(self) }

        func makeNSView(context: Context) -> NSScrollView {
            let textView = InputTextView(usingTextLayoutManager: false)
            textView.delegate = context.coordinator
            textView.isRichText = false
            textView.importsGraphics = false
            textView.allowsUndo = true
            textView.drawsBackground = false
            textView.textColor = NSColor(Palette.ink)
            textView.insertionPointColor = NSColor(Palette.ink)
            // 和原来的输入框一样：不替用户改字（「改我的回答」里写错的地方正是要 AI 指出来的）
            textView.isAutomaticSpellingCorrectionEnabled = false
            textView.isAutomaticQuoteSubstitutionEnabled = false
            textView.isAutomaticDashSubstitutionEnabled = false
            textView.isAutomaticTextReplacementEnabled = false
            textView.isContinuousSpellCheckingEnabled = false
            textView.isGrammarCheckingEnabled = false
            // 左右各 12：7 加上文本框自带的 5。上下只留一点：外面还有一圈边距，滚动时文字不会贴到外框上
            textView.textContainerInset = NSSize(width: 7, height: 3)
            textView.isVerticallyResizable = true
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            textView.minSize = .zero
            textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            textView.textContainer?.widthTracksTextView = true
            textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
            textView.onFocus = { [coordinator = context.coordinator] focused in coordinator.parent.parent.focusChanged(focused) }
            textView.postsFrameChangedNotifications = true
            context.coordinator.watch(textView)

            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.borderType = .noBorder
            scroll.hasHorizontalScroller = false
            scroll.hasVerticalScroller = true
            // 内容没超出的时候不显示滚动条
            scroll.autohidesScrollers = true
            scroll.verticalScroller = ThinScroller()
            scroll.scrollerStyle = .legacy
            scroll.verticalScrollElasticity = .none
            // 外框是圆角的，滚动条离上下两头远一点
            scroll.scrollerInsets = NSEdgeInsets(top: 2, left: 0, bottom: 2, right: 0)
            scroll.documentView = textView

            apply(to: textView, context: context)
            textView.string = parent.text
            context.coordinator.measure()

            if parent.focusOnAppear {
                // 卡片刚插进来时立刻要焦点，系统有时不认；晚一拍
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak textView] in
                    guard let textView, let window = textView.window else { return }
                    window.makeFirstResponder(textView)
                }
            }
            return scroll
        }

        func updateNSView(_ scroll: NSScrollView, context: Context) {
            context.coordinator.parent = self
            guard let textView = scroll.documentView as? InputTextView else { return }
            apply(to: textView, context: context)
            if textView.string != parent.text {
                textView.string = parent.text
                textView.needsDisplay = true
            }
            context.coordinator.measure()
        }

        /// 字体、行距、提示语：两档（提问 / 写英文回答）之间切换时会变。
        private func apply(to textView: InputTextView, context: Context) {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = parent.lineSpacing
            if textView.font != parent.font || textView.defaultParagraphStyle?.lineSpacing != parent.lineSpacing {
                textView.font = parent.font
                textView.defaultParagraphStyle = style
                textView.typingAttributes = [
                    .font: parent.font, .paragraphStyle: style, .foregroundColor: NSColor(Palette.ink),
                ]
                if let storage = textView.textStorage, storage.length > 0 {
                    storage.addAttributes(
                        [.font: parent.font, .paragraphStyle: style], range: NSRange(location: 0, length: storage.length))
                }
            }
            if textView.placeholder != parent.prompt { textView.placeholder = parent.prompt }
            textView.setAccessibilityLabel(parent.prompt)
            textView.setAccessibilityIdentifier(parent.identifier)
        }

        @MainActor
        final class Coordinator: NSObject, NSTextViewDelegate {
            var parent: Field
            private weak var textView: InputTextView?
            private var observer: NSObjectProtocol?

            init(_ parent: Field) { self.parent = parent }

            deinit {
                if let observer { NotificationCenter.default.removeObserver(observer) }
            }

            func watch(_ textView: InputTextView) {
                self.textView = textView
                // 宽度变了（窗口拉宽拉窄、滚动条出现）文字会重新折行，高度要重算
                observer = NotificationCenter.default.addObserver(
                    forName: NSView.frameDidChangeNotification, object: textView, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.measure() }
                }
            }

            /// 按现在的文字和宽度算出该有多高，夹在最少和最多行数之间。
            func measure() {
                guard let textView, let container = textView.textContainer, let manager = textView.layoutManager else { return }
                manager.ensureLayout(for: container)
                let font = parent.parent.font
                let line = manager.defaultLineHeight(for: font) + parent.parent.lineSpacing
                let used = manager.usedRect(for: container).height
                let lines = parent.parent.lines
                let content = min(max(used, line * CGFloat(lines.lowerBound)), line * CGFloat(lines.upperBound))
                let wanted = (content + textView.textContainerInset.height * 2).rounded(.up)
                guard abs(wanted - parent.height) > 0.5 else { return }
                // 这里可能正处在 SwiftUI 更新界面的过程中，不能当场改状态
                DispatchQueue.main.async { [weak self] in
                    guard let self, abs(wanted - self.parent.height) > 0.5 else { return }
                    self.parent.height = wanted
                }
            }

            func textDidChange(_ notification: Notification) {
                guard let textView else { return }
                if parent.parent.text != textView.string { parent.parent.text = textView.string }
                textView.needsDisplay = true
                measure()
            }

            func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
                // 输入法还没选完字：回车是确认候选、Esc 是取消，都交给系统
                if textView.hasMarkedText() { return false }
                // Esc：把焦点从输入框里拿出来（朗读的快捷键只在不打字的时候管用）
                if selector == #selector(NSResponder.cancelOperation(_:)) {
                    textView.window?.makeFirstResponder(nil)
                    return true
                }
                guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
                let flags = NSApp.currentEvent?.modifierFlags ?? []
                if flags.contains(.shift) || flags.contains(.option) {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                } else {
                    parent.parent.submit()
                }
                return true
            }
        }
    }
}

/// 文本框本身：空着的时候画提示语，拿到和失去焦点时通知外面。
private final class InputTextView: NSTextView {
    var placeholder = "" {
        didSet { needsDisplay = true }
    }

    var onFocus: (Bool) -> Void = { _ in }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty else { return }
        let origin = textContainerOrigin
        let padding = textContainer?.lineFragmentPadding ?? 0
        (placeholder as NSString).draw(
            at: NSPoint(x: origin.x + padding, y: origin.y),
            withAttributes: [
                .font: font ?? .systemFont(ofSize: 14),
                .foregroundColor: NSColor.placeholderTextColor,
            ])
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus(true) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onFocus(false) }
        return resigned
    }
}

/// 一条细的滚动条：只画滑块，不画底下的槽。内容超出时一直显示，不像系统默认的那样滚动时才出现。
private final class ThinScroller: NSScroller {
    override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat { 12 }

    // 不跟系统的「滚动时才显示」走：这样滚动条占自己的一条位置，不盖在文字上
    override class var isCompatibleWithOverlayScrollers: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        drawKnob()
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() {
        let knob = rect(for: .knob)
        guard knob.height > 0 else { return }
        let width: CGFloat = 5
        let bar = NSRect(x: knob.midX - width / 2, y: knob.minY + 1, width: width, height: max(knob.height - 2, width))
        NSColor(Palette.secondary).withAlphaComponent(0.45).setFill()
        NSBezierPath(roundedRect: bar, xRadius: width / 2, yRadius: width / 2).fill()
    }
}
#endif
