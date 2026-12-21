import WidgetKit
import SwiftUI

struct LedgerLockScreenEntry: TimelineEntry {
    let date: Date
}

struct LedgerLockScreenProvider: TimelineProvider {
    func placeholder(in context: Context) -> LedgerLockScreenEntry {
        LedgerLockScreenEntry(date: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping (LedgerLockScreenEntry) -> Void) {
        completion(LedgerLockScreenEntry(date: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LedgerLockScreenEntry>) -> Void) {
        completion(Timeline(entries: [LedgerLockScreenEntry(date: Date())], policy: .never))
    }
}

/// 锁屏/待机快捷入口：只显示“记一笔”动作，绝不显示任何余额、预算或交易信息。
struct LedgerLockScreenWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LedgerLockScreenWidget", provider: LedgerLockScreenProvider()) { _ in
            LedgerLockScreenWidgetView()
        }
        .configurationDisplayName("Ledger 快速记账")
        .description("在锁屏快速打开 Ledger 记一笔草稿；不显示任何财务数据，保存需解锁并确认。")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct LedgerLockScreenWidgetView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: "plus")
                        .font(.title2.weight(.bold))
                }
                .accessibilityLabel("记一笔")
            case .accessoryRectangular:
                HStack(spacing: 8) {
                    Image(systemName: "plus.circle.fill")
                        .font(.title2)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Ledger")
                            .font(.headline)
                        Text("记一笔")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Ledger 记一笔")
            default:
                Label("Ledger 记一笔", systemImage: "plus.circle.fill")
            }
        }
        .containerBackground(for: .widget) { Color.clear }
        .widgetURL(URL(string: "ledger://quick-add?kind=expense"))
    }
}
