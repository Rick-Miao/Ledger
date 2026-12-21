import SwiftUI
import Foundation
import Charts
import LedgerCore

// MARK: - 标签统计（非互斥）

/// 标签统计：净收支与数量；标签非互斥，合计可能超过总支出，不用于可直接求和的饼图。
struct StatisticsTagSection: View {
    @Environment(AppServices.self) private var services
    @Environment(AppRouter.self) private var router

    let report: TagStatisticsReport
    let range: DateRange
    let calendar: ReportingCalendar

    @State private var showAllTags = false

    private var visibleTags: [TagStatistic] {
        if showAllTags || report.tags.count <= 10 { return report.tags }
        return Array(report.tags.prefix(10))
    }

    private var chartTags: [TagStatistic] {
        Array(report.tags.sorted {
            if abs($0.netMinor) != abs($1.netMinor) { return abs($0.netMinor) > abs($1.netMinor) }
            return $0.name < $1.name
        }.prefix(8))
    }

    private var chartHeight: CGFloat {
        max(130, min(CGFloat(chartTags.count) * 34 + 28, 340))
    }

    var body: some View {
        let hidden = services.isAmountHidden
        InsightsCard("标签统计", systemImage: "tag", footnote: "标签统计非互斥：同一笔交易会分别完整计入它的每个标签，因此各标签金额合计可能超过总消费/总收入，不能相加当作总计。净收支 = 净收入 − 净支出；正数为净收入、负数为净支出。图表为带符号条形图，不使用可求和饼图。") {
            VStack(alignment: .leading, spacing: 12) {
                InsightsBanner(style: .info, message: TagStatisticsReport.nonExclusiveDisclaimer, identifier: "statistics.tags.disclaimer")

                if report.hasOverlappingTags {
                    InsightsBanner(
                        style: .warning,
                        message: "本期有 \(report.transactionsWithMultipleTagsCount) 笔交易带有 ≥2 个标签：这些交易被重复计入多个标签。各标签净支出直接相加为 \(hidden ? InsightsFormat.hiddenAmount(currencyCode: report.currencyCode) : InsightsFormat.amount(minor: report.sumOfTagNetExpenseMinor, currencyCode: report.currencyCode, isHidden: false))，可能大于概览净支出；不可当作总消费。"
                    )
                }

                if report.tags.isEmpty {
                    InsightsEmptyState(
                        systemImage: "tag.slash",
                        title: "该区间没有带标签的收支",
                        message: "所选时间范围内没有带标签的 \(report.currencyCode) 收支分配。标签只统计带标签的交易，不带标签的支出不会出现在这里（仍计入总支出）。"
                    )
                } else {
                    HStack(spacing: 14) {
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 1.5).fill(Color.blue).frame(width: 9, height: 9)
                            Text("净收入").font(.caption).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 1.5).fill(Color.orange).frame(width: 9, height: 9)
                            Text("净支出").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("图例：蓝色为净收入，橙色为净支出")

                    if hidden {
                        InsightsChartPlaceholder(height: chartHeight)
                    } else {
                        tagChart
                    }

                    Text(hidden ? "图表摘要：金额已隐藏。" : tagSummaryText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(hidden ? "标签统计摘要：金额已隐藏" : "标签统计摘要：\(tagSummaryText)")

                    VStack(spacing: 0) {
                        ForEach(Array(visibleTags.enumerated()), id: \.element.id) { index, tag in
                            if index > 0 { Divider().padding(.vertical, 4) }
                            tagRow(tag, hidden: hidden)
                        }
                    }
                    .accessibilityIdentifier("statistics.tags.list")

                    if report.tags.count > 10 {
                        Button {
                            showAllTags.toggle()
                        } label: {
                            Label(showAllTags ? "收起标签列表" : "显示全部 \(report.tags.count) 个标签", systemImage: showAllTags ? "chevron.up" : "chevron.down")
                                .font(.subheadline)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("statistics.tags.toggleAll")
                    }
                }
            }
        }
        .accessibilityIdentifier("statistics.tags")
    }

    private var tagChart: some View {
        let rows = chartTags
        return Chart(rows) { tag in
            BarMark(
                x: .value("净收支", StatisticsMath.chartMinor(tag.netMinor)),
                y: .value("标签", tag.name)
            )
            .foregroundStyle(tag.netMinor < 0 ? Color.orange : Color.blue)
            .cornerRadius(4)
            .accessibilityLabel(tag.name)
            .accessibilityValue("净收支 \(InsightsFormat.amountAccessibilityLabel(minor: tag.netMinor, currencyCode: report.currencyCode, isHidden: false, signed: true))")
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisGridLine()
                AxisTick()
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(StatisticsMath.axisLabel(number, currencyCode: report.currencyCode))
                            .font(.caption2)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisValueLabel {
                    if let name = value.as(String.self) {
                        Text(name)
                            .font(.caption2)
                            .lineLimit(1)
                    }
                }
            }
        }
        .frame(height: chartHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("标签净收支带符号条形图，非互斥，不可求和")
        .accessibilityValue(tagChartAccessibilitySummary(rows: rows))
        .accessibilityIdentifier("statistics.tags.chart")
    }

    private var tagSummaryText: String {
        let parts = chartTags.map { tag in
            let value = InsightsFormat.amount(minor: tag.netMinor, currencyCode: report.currencyCode, isHidden: false, signed: true)
            return "\(tag.name) 净收支 \(value)"
        }
        return "带符号条形图显示净收支绝对值最大的 \(chartTags.count) 个标签（共 \(report.tags.count) 个）：\(parts.joined(separator: "；"))。标签非互斥，以上金额不可相加。"
    }

    private func tagChartAccessibilitySummary(rows: [TagStatistic]) -> String {
        if services.isAmountHidden { return "金额已隐藏，图表已遮盖" }
        let parts = rows.map { tag in
            "\(tag.name) 净收支 \(CurrencyCatalog.accessibilityText(minor: tag.netMinor, currencyCode: report.currencyCode, signed: true))"
        }
        return "标签净收支带符号条形图，非互斥，不可求和。\(parts.joined(separator: "；"))。"
    }

    private func tagRow(_ tag: TagStatistic, hidden: Bool) -> some View {
        let netIncomeText = InsightsFormat.amount(minor: tag.netIncomeMinor, currencyCode: report.currencyCode, isHidden: hidden)
        let netExpenseText = InsightsFormat.amount(minor: tag.netExpenseMinor, currencyCode: report.currencyCode, isHidden: hidden)
        return Button {
            router.openBills(filter: StatisticsDrilldown.tagFilter(range: range, currencyCode: report.currencyCode, tagID: tag.tagID))
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Circle()
                    .fill(Color.insightsColor(tag.colorHex))
                    .frame(width: 9, height: 9)
                    .padding(.top, 5)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(tag.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                        if tag.isArchived {
                            InsightsBadge(text: "已归档", tint: .secondary)
                        }
                        Spacer(minLength: 4)
                        VStack(alignment: .trailing, spacing: 1) {
                            InsightsAmountText(
                                minor: tag.netMinor,
                                currencyCode: report.currencyCode,
                                signed: true,
                                font: .subheadline.weight(.semibold),
                                color: tag.netMinor < 0 ? .orange : .blue
                            )
                            Text(tag.netMinor < 0 ? "净支出" : (tag.netMinor > 0 ? "净收入" : "净收支为零"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text("净收入 \(netIncomeText) · 净支出 \(netExpenseText)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("新消费/新收入 \(tag.transactionCount) 笔 · 退款/冲回 \(tag.refundTransactionCount) 笔 · 全部交易 \(tag.allTransactionCount) 笔 · \(tag.allocationCount) 条分配")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 4)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("标签 \(tag.name)，净收支 \(InsightsFormat.amountAccessibilityLabel(minor: tag.netMinor, currencyCode: report.currencyCode, isHidden: hidden, signed: true))，净收入 \(InsightsFormat.amountAccessibilityLabel(minor: tag.netIncomeMinor, currencyCode: report.currencyCode, isHidden: hidden))，净支出 \(InsightsFormat.amountAccessibilityLabel(minor: tag.netExpenseMinor, currencyCode: report.currencyCode, isHidden: hidden))，新消费或新收入 \(tag.transactionCount) 笔，退款或冲回 \(tag.refundTransactionCount) 笔。标签非互斥，金额不可相加")
        .accessibilityHint("查看该标签的筛选账单")
        .accessibilityIdentifier("statistics.tag.row.\(tag.tagID.uuidString)")
    }
}

// MARK: - 商家统计

/// 商家统计：净支出 / 净收入、数量；包含“未指定”；退款抵扣原商家金额但不计一次新消费。
struct StatisticsMerchantSection: View {
    @Environment(AppServices.self) private var services
    @Environment(AppRouter.self) private var router

    let report: MerchantStatisticsReport
    let range: DateRange
    let calendar: ReportingCalendar

    @State private var showAllMerchants = false

    private var visibleMerchants: [MerchantStatistic] {
        if showAllMerchants || report.merchants.count <= 10 { return report.merchants }
        return Array(report.merchants.prefix(10))
    }

    private var chartMerchants: [MerchantStatistic] {
        Array(report.merchants.sorted {
            if abs($0.netMinor) != abs($1.netMinor) { return abs($0.netMinor) > abs($1.netMinor) }
            if $0.isUnspecified != $1.isUnspecified { return !$0.isUnspecified }
            return $0.name < $1.name
        }.prefix(8))
    }

    private var chartHeight: CGFloat {
        max(130, min(CGFloat(chartMerchants.count) * 34 + 28, 340))
    }

    var body: some View {
        let hidden = services.isAmountHidden
        InsightsCard("商家统计", systemImage: "storefront", footnote: "按交易对象（商家/联系人/其他）汇总；包含“未指定”商家。退款/收入冲回抵扣对应商家的净额，但不计一次新消费/新收入；新消费笔数不含退款。不同币种独立，不混算。") {
            VStack(alignment: .leading, spacing: 12) {
                if report.merchants.isEmpty {
                    InsightsEmptyState(
                        systemImage: "storefront",
                        title: "该区间没有商家收支",
                        message: "所选时间范围内没有带商家（含未指定）的 \(report.currencyCode) 收支分配。"
                    )
                } else {
                    HStack(spacing: 14) {
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 1.5).fill(Color.blue).frame(width: 9, height: 9)
                            Text("净收入").font(.caption).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 1.5).fill(Color.orange).frame(width: 9, height: 9)
                            Text("净支出").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("图例：蓝色为净收入，橙色为净支出")

                    if hidden {
                        InsightsChartPlaceholder(height: chartHeight)
                    } else {
                        merchantChart
                    }

                    Text(hidden ? "图表摘要：金额已隐藏。" : merchantSummaryText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(hidden ? "商家统计摘要：金额已隐藏" : "商家统计摘要：\(merchantSummaryText)")

                    VStack(spacing: 0) {
                        ForEach(Array(visibleMerchants.enumerated()), id: \.element.id) { index, merchant in
                            if index > 0 { Divider().padding(.vertical, 4) }
                            merchantRow(merchant, hidden: hidden)
                        }
                    }
                    .accessibilityIdentifier("statistics.merchants.list")

                    if report.merchants.count > 10 {
                        Button {
                            showAllMerchants.toggle()
                        } label: {
                            Label(showAllMerchants ? "收起商家列表" : "显示全部 \(report.merchants.count) 个商家", systemImage: showAllMerchants ? "chevron.up" : "chevron.down")
                                .font(.subheadline)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("statistics.merchants.toggleAll")
                    }

                    if report.unspecifiedMerchant != nil {
                        Text("“未指定”商家无法在账单中单独筛选；点击该行会打开同期该币种的全部收支账单（包含已指定与未指定商家）。")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .accessibilityIdentifier("statistics.merchants")
    }

    private var merchantChart: some View {
        let rows = chartMerchants
        return Chart(rows) { merchant in
            BarMark(
                x: .value("净收支", StatisticsMath.chartMinor(merchant.netMinor)),
                y: .value("商家", merchant.isUnspecified ? "未指定" : merchant.name)
            )
            .foregroundStyle(merchant.netMinor < 0 ? Color.orange : Color.blue)
            .cornerRadius(4)
            .accessibilityLabel(merchant.isUnspecified ? "未指定商家" : merchant.name)
            .accessibilityValue("净收支 \(InsightsFormat.amountAccessibilityLabel(minor: merchant.netMinor, currencyCode: report.currencyCode, isHidden: false, signed: true))")
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisGridLine()
                AxisTick()
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(StatisticsMath.axisLabel(number, currencyCode: report.currencyCode))
                            .font(.caption2)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisValueLabel {
                    if let name = value.as(String.self) {
                        Text(name)
                            .font(.caption2)
                            .lineLimit(1)
                    }
                }
            }
        }
        .frame(height: chartHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("商家净收支带符号条形图")
        .accessibilityValue(merchantChartAccessibilitySummary(rows: rows))
        .accessibilityIdentifier("statistics.merchants.chart")
    }

    private var merchantSummaryText: String {
        let parts = chartMerchants.map { merchant in
            let name = merchant.isUnspecified ? "未指定" : merchant.name
            let value = InsightsFormat.amount(minor: merchant.netMinor, currencyCode: report.currencyCode, isHidden: false, signed: true)
            return "\(name) 净收支 \(value)（新消费/新收入 \(merchant.transactionCount) 笔，退款/冲回 \(merchant.refundTransactionCount) 笔）"
        }
        return "带符号条形图显示净收支绝对值最大的 \(chartMerchants.count) 个商家（共 \(report.merchants.count) 个）：\(parts.joined(separator: "；"))。"
    }

    private func merchantChartAccessibilitySummary(rows: [MerchantStatistic]) -> String {
        if services.isAmountHidden { return "金额已隐藏，图表已遮盖" }
        let parts = rows.map { merchant in
            let name = merchant.isUnspecified ? "未指定商家" : merchant.name
            return "\(name) 净收支 \(CurrencyCatalog.accessibilityText(minor: merchant.netMinor, currencyCode: report.currencyCode, signed: true))"
        }
        return "商家净收支带符号条形图。\(parts.joined(separator: "；"))。"
    }

    private func merchantRow(_ merchant: MerchantStatistic, hidden: Bool) -> some View {
        let displayName = merchant.isUnspecified ? "未指定" : merchant.name
        let netExpenseText = InsightsFormat.amount(minor: merchant.netExpenseMinor, currencyCode: report.currencyCode, isHidden: hidden)
        let netIncomeText = InsightsFormat.amount(minor: merchant.netIncomeMinor, currencyCode: report.currencyCode, isHidden: hidden)
        return Button {
            if merchant.counterpartyID == nil {
                router.openBills(filter: StatisticsDrilldown.cashFlowFilter(range: range, currencyCode: report.currencyCode))
            } else {
                router.openBills(filter: StatisticsDrilldown.merchantFilter(range: range, currencyCode: report.currencyCode, counterpartyID: merchant.counterpartyID))
            }
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: merchant.isUnspecified ? "questionmark.circle" : merchantIcon(merchant.kind))
                    .font(.subheadline)
                    .foregroundStyle(merchant.isUnspecified ? Color.secondary : Color.accentColor)
                    .frame(width: 20, height: 22)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(displayName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                        if merchant.isUnspecified {
                            InsightsBadge(text: "未指定", tint: .secondary)
                        } else if let kind = merchant.kind {
                            InsightsBadge(text: kind.title, tint: .secondary)
                        }
                        Spacer(minLength: 4)
                        VStack(alignment: .trailing, spacing: 1) {
                            InsightsAmountText(
                                minor: merchant.netMinor,
                                currencyCode: report.currencyCode,
                                signed: true,
                                font: .subheadline.weight(.semibold),
                                color: merchant.netMinor < 0 ? .orange : (merchant.netMinor > 0 ? .blue : .primary)
                            )
                            Text(merchant.netMinor < 0 ? "净支出" : (merchant.netMinor > 0 ? "净收入" : "净收支为零"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text("净支出 \(netExpenseText) · 净收入 \(netIncomeText)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("新消费/新收入 \(merchant.transactionCount) 笔 · 退款/冲回 \(merchant.refundTransactionCount) 笔 · 全部交易 \(merchant.allTransactionCount) 笔")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 4)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(displayName)，净收支 \(InsightsFormat.amountAccessibilityLabel(minor: merchant.netMinor, currencyCode: report.currencyCode, isHidden: hidden, signed: true))，净支出 \(InsightsFormat.amountAccessibilityLabel(minor: merchant.netExpenseMinor, currencyCode: report.currencyCode, isHidden: hidden))，净收入 \(InsightsFormat.amountAccessibilityLabel(minor: merchant.netIncomeMinor, currencyCode: report.currencyCode, isHidden: hidden))，新消费或新收入 \(merchant.transactionCount) 笔，退款或冲回 \(merchant.refundTransactionCount) 笔")
        .accessibilityHint(merchant.isUnspecified ? "打开同期该币种全部收支账单" : "查看该商家的筛选账单")
        .accessibilityIdentifier("statistics.merchant.row.\(merchant.id)")
    }

    private func merchantIcon(_ kind: CounterpartyKind?) -> String {
        switch kind {
        case .merchant: return "storefront"
        case .person: return "person"
        case .other: return "circle.grid.2x2"
        case nil: return "questionmark.circle"
        }
    }
}
