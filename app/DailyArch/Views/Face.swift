import SwiftUI

// App 里唯一的形象：一个不规则的圆形色块，中间一张手绘的笑脸。
// 动效的节奏见设计文档 3.9 节：浮动 4.5 秒一个来回，变形 6 秒一轮，眨眼 4 秒一次。

/// 不规则的圆。`phase` 变化时轮廓缓慢起伏。
struct BlobShape: Shape {
    var phase: Double

    func path(in rect: CGRect) -> Path {
        let count = 8
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        let points: [CGPoint] = (0..<count).map { i in
            let angle = Double(i) / Double(count) * 2 * .pi
            // 固定的不规则 + 随时间起伏的一小部分，最大不超过 1，保证不出框。
            let r = radius * (0.90 + 0.06 * sin(Double(i) * 2.4 + 1) + 0.04 * sin(phase + Double(i) * 1.7))
            return CGPoint(x: center.x + CGFloat(cos(angle) * r), y: center.y + CGFloat(sin(angle) * r))
        }
        // 用 Catmull-Rom 样条把这些点连成一条光滑的闭合曲线。
        var path = Path()
        path.move(to: points[0])
        for i in 0..<count {
            let p0 = points[(i + count - 1) % count]
            let p1 = points[i]
            let p2 = points[(i + 1) % count]
            let p3 = points[(i + 2) % count]
            path.addCurve(
                to: p2,
                control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
        }
        path.closeSubpath()
        return path
    }
}

enum FaceMood {
    case idle     // 浅笑
    case talking  // 朗读时嘴一张一合
    case happy    // 学完了，眯眼大笑
}

/// 五官。坐标按 48×48 的画板写，再缩放到实际大小。
private struct FaceFeatures: View {
    let mood: FaceMood
    let eyeOpen: CGFloat   // 1 睁开，接近 0 闭上
    let mouthOpen: CGFloat // 只在 talking 时用

    var body: some View {
        Canvas { context, size in
            let s = size.width / 48
            let ink = GraphicsContext.Shading.color(Palette.ink)
            let stroke = StrokeStyle(lineWidth: 2.6 * s, lineCap: .round, lineJoin: .round)
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
            func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: (cx - rx) * s, y: (cy - ry) * s, width: 2 * rx * s, height: 2 * ry * s))
            }
            func curve(_ from: CGPoint, _ c1: CGPoint, _ c2: CGPoint, _ to: CGPoint) -> Path {
                var p = Path()
                p.move(to: from)
                p.addCurve(to: to, control1: c1, control2: c2)
                return p
            }

            switch mood {
            case .happy:
                context.stroke(curve(pt(14, 20), pt(16, 17), pt(19, 17), pt(21, 20)), with: ink, style: stroke)
                context.stroke(curve(pt(27, 20), pt(29, 17), pt(32, 17), pt(34, 20)), with: ink, style: stroke)
                context.stroke(curve(pt(14, 27), pt(17, 35), pt(31, 35), pt(34, 27)), with: ink, style: stroke)
            case .idle, .talking:
                context.fill(ellipse(18, 20, 1.6, 2.8 * max(eyeOpen, 0.12)), with: ink)
                context.fill(ellipse(30, 19, 1.6, 2.8 * max(eyeOpen, 0.12)), with: ink)
                if mood == .talking {
                    context.fill(ellipse(24, 30, 4.5, 4 * max(mouthOpen, 0.25)), with: ink)
                } else {
                    context.stroke(curve(pt(15, 28), pt(19, 34), pt(28, 34), pt(33, 27)), with: ink, style: stroke)
                }
            }
        }
    }
}

/// 会浮动的笑脸。
struct FaceView: View {
    var size: CGFloat
    var color: Color = Palette.clay
    var mood: FaceMood = .idle
    /// 小组件等不允许连续动画的地方传 false。
    var animated = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let still = reduceMotion || !animated
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: still)) { timeline in
            let t = still ? 0 : timeline.date.timeIntervalSinceReferenceDate
            let float = still ? 0 : sin(t * 2 * .pi / 4.5)
            let blink = t.truncatingRemainder(dividingBy: 4)
            let eyeOpen: CGFloat = (blink > 3.8 && !still) ? 0.1 : 1
            let mouthOpen = CGFloat(0.6 + 0.4 * sin(t * 2 * .pi / 0.38))
            ZStack {
                BlobShape(phase: t * 2 * .pi / 6).fill(color)
                FaceFeatures(mood: mood, eyeOpen: eyeOpen, mouthOpen: mouthOpen)
                    .padding(size * 0.1)
            }
            .frame(width: size, height: size)
            .rotationEffect(.degrees(float * 3))
            .offset(y: float * 5)
        }
        .frame(width: size, height: size + 10)
        .accessibilityHidden(true)
    }
}

/// 来源标记：对话流里每条内容前面的小色块。太小放不下五官，只是一个会变形的圆。
struct SourceDot: View {
    var color: Color = Palette.clay
    var size: CGFloat = 18

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: reduceMotion)) { timeline in
            let t = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            BlobShape(phase: t * 2 * .pi / 6).fill(color)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// 对话流里每条内容上方的一行：色块 + 来源说明。
struct SourceLabel: View {
    let text: String
    var color: Color = Palette.clay

    var body: some View {
        HStack(spacing: 8) {
            SourceDot(color: color)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Palette.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// 一卒卡片的底色：淡紫到蜜桃的渐变，极慢地横向流动，14 秒一轮。
struct FlowingGradient: View {
    var animated = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let still = reduceMotion || !animated
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: still)) { timeline in
            let t = still ? 0 : timeline.date.timeIntervalSinceReferenceDate
            let progress = CGFloat(t.truncatingRemainder(dividingBy: 14) / 14)
            GeometryReader { geo in
                // 渐变宽度是卡片的 4 倍、每 2 倍宽重复一次，所以平移 2 倍宽正好首尾相接。
                LinearGradient(
                    colors: [Palette.lavenderSoft, Palette.peach, Palette.lavenderSoft, Palette.peach, Palette.lavenderSoft],
                    startPoint: .leading, endPoint: .trailing)
                    .frame(width: geo.size.width * 4)
                    .offset(x: -progress * geo.size.width * 2)
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

/// 内容到达：新内容出现前，先是三个依次跳动的点，像对方正在输入。
struct ArrivalDots: View {
    var label: String?
    var color: Color = Palette.clay

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let label { SourceLabel(text: "\(label) · 刚到", color: color) }
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { index in
                        // 每个点比前一个晚 0.16 秒起跳
                        let phase = (t - Double(index) * 0.16).truncatingRemainder(dividingBy: 0.9) / 0.9
                        Circle()
                            .fill(Palette.secondary)
                            .frame(width: 7, height: 7)
                            .offset(y: phase < 0.4 ? -5 * sin(phase / 0.4 * .pi) : 0)
                    }
                }
                .padding(.horizontal, 16)
                .frame(height: 40)
                .background(Palette.bubble, in: Capsule())
            }
        }
        .transition(.opacity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("有新内容到了")
    }
}
