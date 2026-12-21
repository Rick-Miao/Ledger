import SwiftUI
import Foundation
import LedgerCore

/// 同期对比：本月 vs 上月 / 本年 vs 上年；完整周期 / 截至相同进度。
/// 全部金额与变化率来自 `StatisticsEngine.periodComparison`；上期为 0 时变化率显示“不适用”。
struct StatisticsComparisonSection: View {
    @Environment(AppServices.self) private var services

    @Binding var kind: PeriodComparisonKind
    @Binding var progress: PeriodComparisonProgress
    let comparison: PeriodComparison
    let calendar: ReportingCalendar

    var body: some View {
        let hidden = services.isAmountHidden
        InsightsCard("同期对比", systemImage: "arrow.left.arrow.right.circle", footnote: "按当前时刻计算，独立于上方筛选范围。变化率 =（本期 − 上期）÷ |上期|；上期为 0 时显示“不适用”，不除零、不显示 ∞。") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("对比周期", selection: $kind) {
                    Text("本月 vs 上月").tag(PeriodComparisonKind.month)
                    Text("本年 vs 上年").tag(PeriodComparisonKind.year)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("statistics.comparison.kind")

                Picker("对比进度", selection: $progress) {
                    ForEach(PeriodComparisonProgress.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("statistics.comparison.progress")

                VStack(alignment: .leading, spacing: 6) {
                    rangeRow(title: "本期实际区间", value: InsightsFormat.dateRange(comparison.currentRange, calendar: calendar, includeTime: true))
                    rangeRow(title: "上期实际区间", value: InsightsFormat.dateRange(comparison.previousRange, calendar: calendar, includeTime: true))
                    Text("按报表时区 \(calendar.timeZoneID) 对齐；当前时刻 \(InsightsFormat.timestamp(comparison.now, calendar: calendar))。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                if comparison.previous.transactionCount == 0 && comparison.previous.balanceMinor == 0 {
                    InsightsBanner(style: .info, message: "上期没有参与统计的收支，相关变化率显示为“不适用”。")
                }

                VStack(spacing: 0) {
                    metricRow(title: "总收入", metric: comparison.metrics.grossIncome, currencyCode: comparison.currencyCode, hidden: hidden)
                    rowDivider
                    metricRow(title: "收入冲回", metric: comparison.metrics.incomeReversal, currencyCode: comparison.currencyCode, hidden: hidden)
                    rowDivider
                    metricRow(title: "净收入", metric: comparison.metrics.netIncome, currencyCode: comparison.currencyCode, hidden: hidden)
                    rowDivider
                    metricRow(title: "总支出", metric: comparison.metrics.grossExpense, currencyCode: comparison.currencyCode, hidden: hidden)
                    rowDivider
                    metricRow(title: "退款", metric: comparison.metrics.refund, currencyCode: comparison.currencyCode, hidden: hidden)
                    rowDivider
                    metricRow(title: "净支出", metric: comparison.metrics.netExpense, currencyCode: comparison.currencyCode, hidden: hidden)
                    rowDivider
                    metricRow(title: "结余", metric: comparison.metrics.balance, currencyCode: comparison.currencyCode, hidden: hidden)
                }

                Text("“截至相同进度”按报表时区的本地日期与钟面时间对齐；上期不存在该日时夹取到上期月末（如 3 月 31 日 → 2 月 28/29 日）。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityIdentifier("statistics.comparison")
    }

    private var rowDivider: some View {
        Divider().padding(.vertical, 8)
    }

    private func rangeRow(title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 84, alignment: .leading)
            Text(value)
                .font(.footnote)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func metricRow(title: String, metric: PeriodComparisonMetric, currencyCode: String, hidden: Bool) -> some View {
        let rateText = InsightsFormat.changeRateText(metric.changeRate, isHidden: hidden)
        let rateAccessibility: String
        if hidden {
            rateAccessibility = "变化率已隐藏"
        } else if metric.isNotApplicable {
            rateAccessibility = "变化率不适用，上期为 0"
        } else {
            rateAccessibility = "变化率 \(rateText)"
        }
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                if metric.isNotApplicable {
                    InsightsBadge(text: "不适用", systemImage: "minus.circle", tint: .secondary)
                } else if !hidden {
                    Image(systemName: changeDirectionIcon(metric.changeMinor))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(changeDirectionColor(metric.changeMinor))
                        .accessibilityHidden(true)
                    Text(rateText)
                        .font(.footnote.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(changeDirectionColor(metric.changeMinor))
                } else {
                    Text(InsightsFormat.maskedShort)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("本期")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                InsightsAmountText(
                    minor: metric.currentMinor,
                    currencyCode: currencyCode,
                    font: .subheadline.weight(.medium)
                )
                Spacer(minLength: 8)
                Text("上期")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                InsightsAmountText(
                    minor: metric.previousMinor,
                    currencyCode: currencyCode,
                    font: .subheadline
                )
            }
            if metric.isApplicable {
                HStack(spacing: 4) {
                    Text("变化额")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    InsightsAmountText(
                        minor: metric.changeMinor,
                        currencyCode: currencyCode,
                        signed: true,
                        font: .caption.weight(.medium),
                        color: .secondary
                    )
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title)，本期 \(InsightsFormat.amountAccessibilityLabel(minor: metric.currentMinor, currencyCode: currencyCode, isHidden: hidden))，上期 \(InsightsFormat.amountAccessibilityLabel(minor: metric.previousMinor, currencyCode: currencyCode, isHidden: hidden))，\(rateAccessibility)")
    }

    private func changeDirectionIcon(_ change: Int64) -> String {
        if change > 0 { return "arrow.up.right" }
        if change < 0 { return "arrow.down.right" }
        return "equal"
    }

    private func changeDirectionColor(_ change: Int64) -> Color {
        if change > 0 { return .primary }
        if change < 0 { return .primary }
        return .secondary
    }
}
