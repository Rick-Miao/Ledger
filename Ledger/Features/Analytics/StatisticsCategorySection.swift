import SwiftUI
import Foundation
import Charts
import LedgerCore

/// 分类统计：一级汇总可展开二级；净额 / 毛额 / 冲减 / 占比；
/// 负净额或负占比不使用饼图，而是带符号条形图 + 列表，并单列退款 / 收入冲回。
struct StatisticsCategorySection: View {
    @Environment(AppServices.self) private var services
    @Environment(AppRouter.self) private var router

    let expense: CategoryBreakdown
    let income: CategoryBreakdown
    let range: DateRange
    let currencyCode: String

    @State private var direction: CategoryDirection = .expense
    @State private var expandedIDs: Set<UUID> = []

    private var breakdown: CategoryBreakdown {
        direction == .expense ? expense : income
    }

    private var chartRows: [CategoryStatistic] {
        Array(breakdown.rows.sorted {
            if abs($0.netMinor) != abs($1.netMinor) { return abs($0.netMinor) > abs($1.netMinor) }
            return $0.sortOrder < $1.sortOrder
        }.prefix(8))
    }

    private var chartHeight: CGFloat {
        max(130, min(CGFloat(chartRows.count) * 34 + 28, 340))
    }

    var body: some View {
        let hidden = services.isAmountHidden
        let data = breakdown
        InsightsCard("分类统计", systemImage: "square.grid.2x2", footnote: "金额按 allocation 行计；一级汇总包含其全部二级子类与直接记在一级分类上的分配，不重复计入。占比以同方向本期净额为分母；净额为负或分母非正时显示“不适用”，绝不用饼图表现负占比。") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("分类方向", selection: $direction) {
                    Text("支出分类").tag(CategoryDirection.expense)
                    Text("收入分类").tag(CategoryDirection.income)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("statistics.category.direction")

                categoryTotals(data: data, hidden: hidden)

                if data.rows.isEmpty {
                    InsightsEmptyState(
                        systemImage: "tray",
                        title: direction == .expense ? "该区间没有支出分类记录" : "该区间没有收入分类记录",
                        message: "所选时间范围内没有 \(data.currencyCode) 的\(direction.title)分配。可切换时间范围或币种后再查看。"
                    )
                } else {
                    if data.hasNegativeNet {
                        InsightsBanner(
                            style: .warning,
                            message: "本期存在负净额分类（退款或冲回大于同方向金额）。已改用带符号条形图与列表，占比显示“不适用”，不绘制饼图。"
                        )
                    }

                    if data.maxAbsoluteNetMinor != 0 {
                        if hidden {
                            InsightsChartPlaceholder(height: chartHeight)
                        } else {
                            chart(data: data, hidden: hidden)
                        }
                        if data.rows.count > chartRows.count {
                            Text("带符号条形图仅显示净额绝对值最大的 \(chartRows.count) 个一级分类；完整分类见下方列表。")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    VStack(spacing: 0) {
                        ForEach(Array(data.rows.enumerated()), id: \.element.id) { index, row in
                            if index > 0 { Divider().padding(.vertical, 4) }
                            CategoryRowView(
                                row: row,
                                direction: direction,
                                currencyCode: currencyCode,
                                isExpanded: expandedIDs.contains(row.categoryID),
                                isChild: false,
                                onToggle: { toggle(row.categoryID) },
                                onDrill: { drill(row.categoryID) }
                            )
                            if expandedIDs.contains(row.categoryID) {
                                ForEach(row.children) { child in
                                    Divider().padding(.vertical, 4)
                                    CategoryRowView(
                                        row: child,
                                        direction: direction,
                                        currencyCode: currencyCode,
                                        isExpanded: false,
                                        isChild: true,
                                        onToggle: {},
                                        onDrill: { drill(child.categoryID) }
                                    )
                                }
                            }
                        }
                    }
                    .accessibilityIdentifier("statistics.category.list")

                    Button {
                        let allIDs = Set(data.rows.map(\.categoryID))
                        router.openBills(filter: StatisticsDrilldown.cashFlowFilter(range: range, currencyCode: currencyCode, categoryIDs: allIDs))
                    } label: {
                        Label("查看本期全部\(direction.title)账单", systemImage: "list.bullet.rectangle")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("statistics.category.allBills")
                }
            }
        }
        .accessibilityIdentifier("statistics.category")
    }

    private func categoryTotals(data: CategoryBreakdown, hidden: Bool) -> some View {
        VStack(spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(direction == .expense ? "净支出" : "净收入")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                InsightsAmountText(
                    minor: data.totalNetMinor,
                    currencyCode: data.currencyCode,
                    signed: true,
                    font: .title3.weight(.semibold),
                    color: data.totalNetMinor < 0 ? .orange : .primary
                )
            }
            HStack(spacing: 8) {
                totalChip(title: direction == .expense ? "总支出（毛额）" : "总收入（毛额）", minor: data.totalGrossMinor, currencyCode: data.currencyCode)
                totalChip(title: direction == .expense ? "退款（冲减）" : "收入冲回（冲减）", minor: data.totalOffsetMinor, currencyCode: data.currencyCode)
            }
            Text("\(data.transactionCount) 笔交易 · \(data.allocationCount) 条分配 · 占比分母为本期同方向净额\(data.isShareApplicable ? "" : "（非正，占比不适用）")")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func totalChip(title: String, minor: Int64, currencyCode: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            InsightsAmountText(minor: minor, currencyCode: currencyCode, font: .subheadline.weight(.medium))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func chart(data: CategoryBreakdown, hidden: Bool) -> some View {
        let rows = chartRows
        Chart(rows) { row in
            BarMark(
                x: .value("净额", StatisticsMath.chartMinor(row.netMinor)),
                y: .value("分类", row.name)
            )
            .foregroundStyle(row.netMinor < 0 ? Color.orange : Color.accentColor)
            .cornerRadius(4)
            .accessibilityLabel(row.name)
            .accessibilityValue("\(direction == .expense ? "净支出" : "净收入") \(InsightsFormat.amountAccessibilityLabel(minor: row.netMinor, currencyCode: data.currencyCode, isHidden: hidden))")
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisGridLine()
                AxisTick()
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(StatisticsMath.axisLabel(number, currencyCode: data.currencyCode))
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
        .accessibilityLabel("分类\(direction.title)带符号条形图")
        .accessibilityValue(chartAccessibilitySummary(data: data, rows: rows, hidden: hidden))
        .accessibilityIdentifier("statistics.category.chart")
    }

    private func chartAccessibilitySummary(data: CategoryBreakdown, rows: [CategoryStatistic], hidden: Bool) -> String {
        if hidden { return "金额已隐藏，图表已遮盖" }
        let prefix = direction == .expense ? "净支出" : "净收入"
        let parts = rows.map { row in
            "\(row.name) \(prefix) \(CurrencyCatalog.accessibilityText(minor: row.netMinor, currencyCode: data.currencyCode, signed: true))"
        }
        return "共 \(data.rows.count) 个一级分类，\(data.hasNegativeNet ? "存在负净额，使用带符号条形图，未使用饼图" : "使用带符号条形图")。\(parts.joined(separator: "；"))"
    }

    private func toggle(_ id: UUID) {
        if expandedIDs.contains(id) {
            expandedIDs.remove(id)
        } else {
            expandedIDs.insert(id)
        }
    }

    private func drill(_ categoryID: UUID) {
        router.openBills(filter: StatisticsDrilldown.cashFlowFilter(range: range, currencyCode: currencyCode, categoryIDs: [categoryID]))
    }
}

/// 分类行：名称、净额、毛额、冲减、占比；带二级时提供展开按钮，主区域点击进入筛选账单。
private struct CategoryRowView: View {
    @Environment(AppServices.self) private var services

    let row: CategoryStatistic
    let direction: CategoryDirection
    let currencyCode: String
    let isExpanded: Bool
    let isChild: Bool
    let onToggle: () -> Void
    let onDrill: () -> Void

    var body: some View {
        let hidden = services.isAmountHidden
        HStack(alignment: .top, spacing: 6) {
            if isChild {
                Spacer().frame(width: isChild ? 18 : 0)
            }
            if row.hasChildren && !isChild {
                Button(action: onToggle) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 34, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "收起\(row.name)的二级分类" : "展开\(row.name)的二级分类")
                .accessibilityValue(isExpanded ? "已展开" : "已收起")
                .accessibilityIdentifier("statistics.category.expand.\(row.categoryID.uuidString)")
            } else if !isChild {
                Spacer().frame(width: 4)
            }

            Button(action: onDrill) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(row.name)
                            .font(isChild ? .subheadline : .subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                        if row.isArchived {
                            InsightsBadge(text: "已归档", tint: .secondary)
                        }
                        if row.hasNegativeNet {
                            InsightsBadge(text: "负净额", systemImage: "exclamationmark.triangle.fill", tint: .orange)
                        }
                        Spacer(minLength: 4)
                        VStack(alignment: .trailing, spacing: 1) {
                            InsightsAmountText(
                                minor: row.netMinor,
                                currencyCode: currencyCode,
                                signed: true,
                                font: isChild ? .subheadline.weight(.medium) : .subheadline.weight(.semibold),
                                color: row.netMinor < 0 ? .orange : .primary
                            )
                            HStack(spacing: 2) {
                                Text("占比")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                InsightsPercentText(percent: row.sharePercent, font: .caption2, color: .secondary)
                            }
                        }
                    }
                    HStack(spacing: 10) {
                        Text("毛额 \(InsightsFormat.amount(minor: row.grossMinor, currencyCode: currencyCode, isHidden: hidden))")
                        Text("\(direction == .expense ? "退款" : "冲回") \(InsightsFormat.amount(minor: row.offsetMinor, currencyCode: currencyCode, isHidden: hidden))")
                        if row.share == nil && row.hasNegativeNet {
                            Text("负净额不参与占比")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(accessibilityDetail(hidden: hidden))
                    Text("\(row.transactionCount) 笔交易 · \(row.allocationCount) 条分配")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(rowAccessibilityLabel(hidden: hidden))
            .accessibilityHint("查看该分类下的筛选账单")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("statistics.category.row.\(row.categoryID.uuidString)")
        }
    }

    private func rowAccessibilityLabel(hidden: Bool) -> String {
        let net = InsightsFormat.amountAccessibilityLabel(minor: row.netMinor, currencyCode: currencyCode, isHidden: hidden, signed: true)
        let gross = InsightsFormat.amountAccessibilityLabel(minor: row.grossMinor, currencyCode: currencyCode, isHidden: hidden)
        let offset = InsightsFormat.amountAccessibilityLabel(minor: row.offsetMinor, currencyCode: currencyCode, isHidden: hidden)
        let share: String
        if hidden {
            share = "占比已隐藏"
        } else if let pct = row.sharePercent {
            share = "占比 \(InsightsFormat.percentageText(pct))"
        } else {
            share = "占比不适用"
        }
        return "\(row.name)，\(direction.title)净额 \(net)，毛额 \(gross)，\(direction == .expense ? "退款" : "冲回") \(offset)，\(share)，\(row.transactionCount) 笔交易"
    }

    private func accessibilityDetail(hidden: Bool) -> String {
        let gross = InsightsFormat.amount(minor: row.grossMinor, currencyCode: currencyCode, isHidden: hidden)
        let offset = InsightsFormat.amount(minor: row.offsetMinor, currencyCode: currencyCode, isHidden: hidden)
        return "毛额 \(gross)，\(direction == .expense ? "退款" : "冲回") \(offset)"
    }
}
