import WidgetKit
import SwiftUI
import LedgerCore

struct LedgerWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
    let canShowAmounts: Bool
    let isStale: Bool
}

struct LedgerTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> LedgerWidgetEntry {
        LedgerWidgetEntry(date: Date(), snapshot: nil, canShowAmounts: false, isStale: false)
    }

    func getSnapshot(in context: Context, completion: @escaping (LedgerWidgetEntry) -> Void) {
        completion(makeEntry(at: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LedgerWidgetEntry>) -> Void) {
        let now = Date()
        let entry = makeEntry(at: now)
        let next = now.addingTimeInterval(30 * 60)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }

    private func makeEntry(at date: Date) -> LedgerWidgetEntry {
        let snapshot = WidgetSnapshotStore.load()
        let canShow = snapshot.map { WidgetSnapshotStore.canDisplaySensitive($0) } ?? false
        return LedgerWidgetEntry(
            date: date,
            snapshot: snapshot,
            canShowAmounts: canShow,
            isStale: snapshot?.isStale(at: date) ?? false
        )
    }
}

struct LedgerOverviewWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LedgerOverviewWidget", provider: LedgerTimelineProvider()) { entry in
            LedgerOverviewWidgetView(entry: entry)
        }
        .configurationDisplayName("Ledger 总览")
        .description("本月支出、预算与所选币种净资产；默认隐藏金额，可在设置中明确允许敏感展示。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct LedgerOverviewWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: LedgerWidgetEntry

    var body: some View {
        Group {
            if family == .systemMedium {
                mediumBody
            } else {
                smallBody
            }
        }
        .containerBackground(for: .widget) {
            LinearGradient(
                colors: [Color.accentColor.opacity(0.16), Color(.secondarySystemBackground)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .widgetURL(URL(string: "ledger://overview"))
    }

    private var smallBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            Spacer(minLength: 2)
            if entry.snapshot == nil {
                Text("打开 App\n开始记账")
                    .font(.headline)
                Text("尚无本地快照")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if entry.isStale {
                Text("快照已过期")
                    .font(.headline)
                Text("打开 Ledger 更新")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if entry.canShowAmounts, let snapshot = entry.snapshot {
                Text(snapshot.currencyCode)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(CurrencyCatalog.format(minor: snapshot.netWorthMinor ?? 0, currencyCode: snapshot.currencyCode))
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                Text("净资产")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if let expense = snapshot.monthlyExpenseMinor {
                    Text("本月支出 \(CurrencyCatalog.format(minor: expense, currencyCode: snapshot.currencyCode))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            } else {
                Image(systemName: "eye.slash.fill")
                    .font(.title2)
                Text("金额已隐藏")
                    .font(.headline)
                    .lineLimit(2)
                Text("打开 Ledger 查看")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var mediumBody: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                header
                Spacer(minLength: 2)
                if let snapshot = entry.snapshot, entry.canShowAmounts, !entry.isStale {
                    Text("\(snapshot.currencyCode) · 净资产")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(CurrencyCatalog.format(minor: snapshot.netWorthMinor ?? 0, currencyCode: snapshot.currencyCode))
                        .font(.system(.title2, design: .rounded, weight: .bold))
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                    Text("资产 \(CurrencyCatalog.format(minor: snapshot.assetMinor ?? 0, currencyCode: snapshot.currencyCode)) · 负债 \(CurrencyCatalog.format(minor: snapshot.liabilityMinor ?? 0, currencyCode: snapshot.currencyCode))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                } else if entry.snapshot == nil {
                    Text("打开 App 开始记账")
                        .font(.headline)
                } else if entry.isStale {
                    Text("快照已过期，打开 Ledger 更新")
                        .font(.subheadline.weight(.semibold))
                } else {
                    Label("金额已隐藏", systemImage: "eye.slash.fill")
                        .font(.headline)
                    Text("打开 Ledger 查看")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 8) {
                if let snapshot = entry.snapshot, entry.canShowAmounts, !entry.isStale {
                    if let expense = snapshot.monthlyExpenseMinor {
                        metric(title: "本月支出", value: CurrencyCatalog.format(minor: expense, currencyCode: snapshot.currencyCode))
                    }
                    if let budgetName = snapshot.budgetName, let available = snapshot.budgetAvailableMinor {
                        metric(title: budgetName, value: "剩余 \(CurrencyCatalog.format(minor: available, currencyCode: snapshot.currencyCode))")
                        if snapshot.budgetOverspent == true {
                            Text("已超额")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.orange)
                        }
                    }
                } else {
                    Image(systemName: "lock.shield.fill")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("默认不显示\n财务金额")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text("只读快照")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var header: some View {
        HStack(spacing: 5) {
            Image(systemName: "wallet.pass.fill")
                .foregroundStyle(.tint)
            Text("Ledger")
                .font(.caption.weight(.bold))
            Spacer(minLength: 0)
            if entry.snapshot != nil {
                Text(entry.date, style: .time)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func metric(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.caption.weight(.semibold))
                .minimumScaleFactor(0.65)
                .lineLimit(1)
        }
    }
}
