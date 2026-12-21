import SwiftUI
import LedgerCore

/// 一次周期补算的结果：展示补算范围、创建/待确认/跳过/错误/剩余数量与消息。
struct RecurringRunSummaryView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let summaries: [RecurringRunSummary]

    var body: some View {
        NavigationStack {
            List {
                if summaries.isEmpty {
                    Section {
                        TxEmptyStateView(
                            systemImage: "repeat",
                            title: "本次没有可补算的规则",
                            message: "当前没有启用的周期规则，或没有到期实例。未到期的未来实例不会被提前入账。"
                        )
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("recurring.runSummary.empty")
                    }
                } else {
                    Section {
                        Text("补算只处理已到期实例（计划时间 ≤ 当前时间），绝不生成未来未到期的交易。仅提醒模式只产生“待确认”，确认后才入账。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(summaries, id: \.ruleID) { summary in
                        summarySection(summary)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("本次周期补算")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("recurring.runSummary.done")
                }
            }
        }
    }

    private func summarySection(_ summary: RecurringRunSummary) -> some View {
        return Section {
            VStack(alignment: .leading, spacing: 3) {
                Text(summary.ruleName)
                    .font(.headline)
                Text("补算时间：\(TxFormat.dateTime(summary.ranAt, calendar: store.calendar))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("recurring.runSummary.rule.\(summary.ruleID.uuidString)")

            HStack(alignment: .top, spacing: 8) {
                Text("补算范围")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    if let from = summary.processedFrom, let through = summary.processedThrough {
                        Text(TxFormat.dateTime(from, calendar: store.calendar))
                            .font(.caption)
                        Text("至 \(TxFormat.dateTime(through, calendar: store.calendar))")
                            .font(.caption)
                    } else {
                        Text("本次没有需要补算的到期实例")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("recurring.runSummary.range.\(summary.ruleID.uuidString)")

            countRow("已创建交易", summary.createdCount, ruleID: summary.ruleID, key: "created")
            countRow("待确认实例", summary.pendingCount, ruleID: summary.ruleID, key: "pending")
            countRow("已跳过", summary.skippedCount, ruleID: summary.ruleID, key: "skipped")
            countRow("错误", summary.errorCount, ruleID: summary.ruleID, key: "error")
            countRow("剩余未处理（超过单次上限）", summary.remainingCount, ruleID: summary.ruleID, key: "remaining")

            if summary.remainingCount > 0 {
                Text("本次单次补算已达上限，仍有 \(summary.remainingCount) 个到期实例未处理；请稍后再次补算（或回到前台/下次启动时继续）。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if !summary.messages.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("消息")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(Array(summary.messages.enumerated()), id: \.offset) { _, message in
                        Text("· \(message)")
                            .font(.caption)
                            .foregroundStyle(summary.errorCount > 0 ? Color.red : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityIdentifier("recurring.runSummary.messages.\(summary.ruleID.uuidString)")
            }
        } header: {
            Text("补算结果")
        }
    }

    private func countRow(_ title: String, _ value: Int, ruleID: UUID, key: String) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
            Spacer()
            Text("\(value)")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(value > 0 && key == "error" ? Color.red : Color.primary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title)：\(value)")
        .accessibilityIdentifier("recurring.runSummary.\(ruleID.uuidString).\(key)")
    }
}
