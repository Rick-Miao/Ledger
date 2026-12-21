import SwiftUI
import Foundation
import LedgerCore

// MARK: - 收支概览

/// 七项收支概览：总收入、收入冲回、净收入、总支出、退款、净支出、结余。
/// 负净收入 / 负净支出如实展示并明确标注；提供文字摘要与 VoiceOver 可读标签。
struct StatisticsOverviewSection: View {
    @Environment(AppServices.self) private var services

    let overview: CashFlowOverview
    let range: DateRange
    let calendar: ReportingCalendar

    var body: some View {
        let hidden = services.isAmountHidden
        let summary = summaryText(isHidden: hidden)

        InsightsCard("收支概览", systemImage: "chart.bar.xaxis", footnote: "口径：仅有效收支分配（allocations）。转账本金、余额校准、分账他人份额与结算不计入；手续费与本人分账份额计入。") {
            VStack(alignment: .leading, spacing: 14) {
                // 结余主指标
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("结余")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text("净收入 − 净支出")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    InsightsAmountText(
                        minor: overview.balanceMinor,
                        currencyCode: overview.currencyCode,
                        signed: true,
                        font: .largeTitle.weight(.bold),
                        color: overview.balanceMinor < 0 ? .orange : .primary
                    )
                    .accessibilityIdentifier("statistics.overview.balance")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityElement(children: .combine)

                HStack(alignment: .top, spacing: 10) {
                    netTile(title: "净收入", minor: overview.netIncomeMinor, isNegative: overview.hasNegativeNetIncome, icon: "arrow.down.left.circle.fill", tint: .blue)
                    netTile(title: "净支出", minor: overview.netExpenseMinor, isNegative: overview.hasNegativeNetExpense, icon: "arrow.up.right.circle.fill", tint: .orange)
                }

                VStack(spacing: 8) {
                    metricRow(title: "总收入", icon: "plus.circle", minor: overview.grossIncomeMinor)
                    metricRow(title: "收入冲回", icon: "arrow.uturn.backward.circle", minor: overview.incomeReversalMinor)
                    metricRow(title: "总支出", icon: "minus.circle", minor: overview.grossExpenseMinor)
                    metricRow(title: "退款", icon: "arrow.uturn.backward.circle", minor: overview.refundMinor)
                }

                if overview.hasNegativeNetExpense {
                    InsightsBanner(
                        style: .warning,
                        message: "净支出为负：本期退款大于支出，已按实际净额如实展示；负净额不使用饼图，分类改用带符号条形图与列表。"
                    )
                }
                if overview.hasNegativeNetIncome {
                    InsightsBanner(
                        style: .warning,
                        message: "净收入为负：本期收入冲回大于收入，已按实际净额如实展示。"
                    )
                }

                Text(summary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(hidden ? "收支摘要：金额已隐藏" : "收支摘要：\(summary)")
                    .accessibilityIdentifier("statistics.overview.summary")

                Text("参与统计：\(overview.transactionCount) 笔交易 · \(overview.incomeAllocationCount) 条收入分配 · \(overview.expenseAllocationCount) 条支出分配")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityIdentifier("statistics.overview")
    }

    private func netTile(title: String, minor: Int64, isNegative: Bool, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: isNegative ? "exclamationmark.circle.fill" : icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isNegative ? Color.orange : tint)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            InsightsAmountText(
                minor: minor,
                currencyCode: overview.currencyCode,
                signed: true,
                font: .title3.weight(.semibold),
                color: isNegative ? .orange : .primary
            )
            if isNegative {
                Text(title == "净收入" ? "收入冲回大于收入" : "退款大于支出")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func metricRow(title: String, icon: String, minor: Int64) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            InsightsAmountText(
                minor: minor,
                currencyCode: overview.currencyCode,
                font: .subheadline.weight(.medium)
            )
        }
        .accessibilityElement(children: .combine)
    }

    private func summaryText(isHidden: Bool) -> String {
        let totalIncome = InsightsFormat.amount(minor: overview.grossIncomeMinor, currencyCode: overview.currencyCode, isHidden: isHidden)
        let reversal = InsightsFormat.amount(minor: overview.incomeReversalMinor, currencyCode: overview.currencyCode, isHidden: isHidden)
        let netIncome = InsightsFormat.amount(minor: overview.netIncomeMinor, currencyCode: overview.currencyCode, isHidden: isHidden, signed: true)
        let totalExpense = InsightsFormat.amount(minor: overview.grossExpenseMinor, currencyCode: overview.currencyCode, isHidden: isHidden)
        let refund = InsightsFormat.amount(minor: overview.refundMinor, currencyCode: overview.currencyCode, isHidden: isHidden)
        let netExpense = InsightsFormat.amount(minor: overview.netExpenseMinor, currencyCode: overview.currencyCode, isHidden: isHidden, signed: true)
        let balance = InsightsFormat.amount(minor: overview.balanceMinor, currencyCode: overview.currencyCode, isHidden: isHidden, signed: true)
        let prefix = "本期（\(InsightsFormat.dateRange(range, calendar: calendar))）\(overview.currencyCode)："
        if isHidden {
            return "\(prefix)总收入、收入冲回、净收入、总支出、退款、净支出与结余金额均已隐藏。"
        }
        return "\(prefix)总收入 \(totalIncome)，收入冲回 \(reversal)，净收入 \(netIncome)；总支出 \(totalExpense)，退款 \(refund)，净支出 \(netExpense)；结余 \(balance)。"
    }
}
