import SwiftUI
import WidgetKit

// 桌面小组件：今天的一卒。数据由 App 写进两边共用的存储（见 WidgetShare），小组件自己不联网。

struct BriefPayload: Codable {
    var day: String
    var text: String
    var zh: String?
    var mine: Bool

    static func load() -> BriefPayload? {
        guard let data = WidgetShare.read() else { return nil }
        return try? JSONDecoder().decode(BriefPayload.self, from: data)
    }

    static let sample = BriefPayload(
        day: "", text: "A pawn moves one square at a time, and still crosses the board.",
        zh: "卒子一次只走一格，却照样走到了对岸。", mine: false)
}

struct BriefEntry: TimelineEntry {
    let date: Date
    /// 今天的一卒。今天还没有（或者 App 还没打开过）时为空。
    let payload: BriefPayload?
}

struct BriefProvider: TimelineProvider {
    private static func today(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private func entry(at date: Date) -> BriefEntry {
        let payload = BriefPayload.load()
        return BriefEntry(date: date, payload: payload?.day == Self.today(date) ? payload : nil)
    }

    func placeholder(in context: Context) -> BriefEntry { BriefEntry(date: Date(), payload: .sample) }

    func getSnapshot(in context: Context, completion: @escaping (BriefEntry) -> Void) {
        completion(context.isPreview ? BriefEntry(date: Date(), payload: .sample) : entry(at: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BriefEntry>) -> Void) {
        let now = Date()
        // 过了零点，昨天的一卒就不再显示；App 拿到新内容时会主动让小组件刷新。
        let midnight = Calendar.current.startOfDay(for: now).addingTimeInterval(24 * 3600 + 60)
        completion(Timeline(entries: [entry(at: now), entry(at: midnight)], policy: .after(midnight.addingTimeInterval(3600))))
    }
}

struct BriefWidgetView: View {
    let entry: BriefEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryRectangular: lockScreen
        case .systemMedium: home(textSize: 15, showZh: true, face: 44)
        default: home(textSize: 13, showZh: false, face: 28)
        }
    }

    private func home(textSize: CGFloat, showZh: Bool, face: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                SourceDot(color: entry.payload?.mine == true ? Palette.lavender : Palette.clay, size: 10)
                Text("一卒").font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.onGradient)
                Spacer()
                FaceView(size: face, mood: entry.payload == nil ? .idle : .happy, animated: false)
                    .frame(width: face, height: face)
            }
            if let payload = entry.payload {
                Text(payload.text)
                    .font(.mono(textSize))
                    .lineSpacing(textSize * 0.3)
                    .foregroundStyle(Palette.ink)
                    .minimumScaleFactor(0.7)
                if showZh, let zh = payload.zh, !zh.isEmpty {
                    Text(zh).font(.system(size: 12)).foregroundStyle(Palette.onGradient).lineLimit(2)
                }
            } else {
                Text("今天的一卒还没到。")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.onGradient)
                Text("打开日拱看看。").font(.system(size: 12)).foregroundStyle(Palette.onGradient)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(for: .widget) {
            LinearGradient(colors: [Palette.lavenderSoft, Palette.peach], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    /// 锁屏上的小组件只有单色，只放文字。
    private var lockScreen: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("一卒").font(.system(size: 11, weight: .semibold)).widgetAccentable()
            Text(entry.payload?.text ?? "今天的一卒还没到。")
                .font(.mono(12))
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .containerBackground(for: .widget) { Color.clear }
    }
}

struct BriefWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "dev.dailyarch.brief", provider: BriefProvider()) { entry in
            BriefWidgetView(entry: entry)
        }
        .configurationDisplayName("一卒")
        .description("今天的一句英文。")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

@main
struct DailyArchWidgets: WidgetBundle {
    init() {
        Typeface.registerBundled()
    }

    var body: some Widget {
        BriefWidget()
    }
}
