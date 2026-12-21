import SwiftUI
import Foundation
import Charts
import LedgerCore

// MARK: - 收支趋势

/// 收支趋势：按日/周/月/年分桶，展示净收入 / 净支出（柱）与结余（线）。
/// 可点选图表中的桶或点击下方明细进入筛选后的账单。
struct StatisticsCashFlowTrendSection: View {
    @Environment(AppServices.self) private var services
    @Environment(AppRouter.self) private var router

    let trend: CashFlowTrend
    let calendar: ReportingCalendar

    @State private var selectedDate: Date?
    @State private var showAllBuckets = false

    private var buckets: [CashFlowTrendBucket] { trend.buckets }

    private var visibleBuckets: [CashFlowTrendBucket] {
        if showAllBuckets || buckets.count <= 20 { return buckets }
        return Array(buckets.suffix(12))
    }

    private var selectedBucket: CashFlowTrendBucket? {
        guard let selectedDate else { return nil }
        if let exact = buckets.first(where: { $0.range.contains(selectedDate) }) { return exact }
        return buckets.min { abs($0.start.timeIntervalSince(selectedDate)) < abs($1.start.timeIntervalSince(selectedDate)) }
    }

    var body: some View {
        let hidden = services.isAmountHidden
        InsightsCard("收支趋势", systemImage: "chart.bar.fill", footnote: "区间：\(InsightsFormat.dateRange(trend.range, calendar: calendar))（\(trend.currencyCode)）。桶边界由报表日历真实日/周/月/年端点生成，首尾桶按区间裁剪；各桶合计等于上方概览。结余 = 净收入 − 净支出，可为负。") {
            VStack(alignment: .leading, spacing: 12) {
                if buckets.isEmpty {
                    InsightsEmptyState(
                        systemImage: "calendar.badge.exclamationmark",
                        title: "所选区间为空",
                        message: "当前时间范围内没有可统计的桶，请调整时间范围。"
                    )
                } else if trend.overview.transactionCount == 0 && trend.overview.balanceMinor == 0 && trend.overview.grossIncomeMinor == 0 && trend.overview.grossExpenseMinor == 0 && trend.overview.refundMinor == 0 && trend.overview.incomeReversalMinor == 0 {
                    InsightsEmptyState(
                        systemImage: "chart.bar",
                        title: "该区间没有收支记录",
                        message: "\(trend.currencyCode) 在所选时间范围内没有收入或支出分配。可切换时间范围或币种后再查看。"
                    )
                    allBillsButton
                } else {
                    legend
                    if hidden {
                        InsightsChartPlaceholder(height: 230)
                    } else {
                        cashFlowChart
                    }
                    Text(hidden ? "图表摘要：金额已隐藏。" : chartSummaryText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(hidden ? "收支趋势摘要：金额已隐藏" : "收支趋势摘要：\(chartSummaryText)")
                        .accessibilityIdentifier("statistics.trend.summary")

                    if let selected = selectedBucket {
                        selectedBucketCard(selected, hidden: hidden)
                    } else {
                        Text("点按图表中的柱或下方明细，可查看该桶金额并进入筛选账单。")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }

                    VStack(spacing: 0) {
                        ForEach(Array(visibleBuckets.enumerated()), id: \.element.id) { index, bucket in
                            if index > 0 { Divider().padding(.vertical, 4) }
                            bucketRow(bucket, hidden: hidden)
                        }
                    }
                    .accessibilityIdentifier("statistics.trend.buckets")

                    if buckets.count > 20 {
                        Button {
                            showAllBuckets.toggle()
                        } label: {
                            Label(showAllBuckets ? "仅显示最近 12 个桶" : "显示全部 \(buckets.count) 个桶", systemImage: showAllBuckets ? "chevron.up" : "chevron.down")
                                .font(.subheadline)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("statistics.trend.toggleAll")
                        if !showAllBuckets {
                            Text("明细列表当前仅显示最近 12 个桶（共 \(buckets.count) 个）。")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }

                    allBillsButton
                }
            }
        }
        .onChange(of: trend.range) { _, _ in selectedDate = nil }
        .accessibilityIdentifier("statistics.trend")
    }

    private var allBillsButton: some View {
        Button {
            router.openBills(filter: StatisticsDrilldown.cashFlowFilter(range: trend.range, currencyCode: trend.currencyCode))
        } label: {
            Label("查看本期全部收支账单", systemImage: "list.bullet.rectangle")
                .font(.subheadline.weight(.medium))
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("statistics.trend.allBills")
    }

    private var legend: some View {
        HStack(spacing: 14) {
            legendItem(color: .blue, title: "净收入", dashed: false)
            legendItem(color: .orange, title: "净支出", dashed: false)
            legendItem(color: .purple, title: "结余", dashed: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("图例：蓝色柱为净收入，橙色柱为净支出，紫色线为结余")
    }

    private func legendItem(color: Color, title: String, dashed: Bool) -> some View {
        HStack(spacing: 4) {
            if dashed {
                Rectangle()
                    .fill(color)
                    .frame(width: 14, height: 2)
            } else {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(color)
                    .frame(width: 9, height: 9)
            }
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var cashFlowChart: some View {
        Chart {
            ForEach(buckets) { bucket in
                BarMark(
                    x: .value("区间", bucket.start),
                    y: .value("净收入", StatisticsMath.chartMinor(bucket.netIncomeMinor)),
                    width: .fixed(bucketWidth)
                )
                .foregroundStyle(Color.blue)
                .cornerRadius(2)
                .position(by: .value("系列", "净收入"))

                BarMark(
                    x: .value("区间", bucket.start),
                    y: .value("净支出", StatisticsMath.chartMinor(bucket.netExpenseMinor)),
                    width: .fixed(bucketWidth)
                )
                .foregroundStyle(Color.orange)
                .cornerRadius(2)
                .position(by: .value("系列", "净支出"))
            }
            ForEach(buckets) { bucket in
                LineMark(
                    x: .value("区间", bucket.start),
                    y: .value("结余", StatisticsMath.chartMinor(bucket.balanceMinor))
                )
                .foregroundStyle(Color.purple)
                .lineStyle(StrokeStyle(lineWidth: 2))
                .interpolationMethod(.monotone)
            }
            if buckets.count <= 40 {
                ForEach(buckets) { bucket in
                    PointMark(
                        x: .value("区间", bucket.start),
                        y: .value("结余", StatisticsMath.chartMinor(bucket.balanceMinor))
                    )
                    .foregroundStyle(Color.purple)
                    .symbolSize(18)
                }
            }
            RuleMark(y: .value("零", 0.0))
                .foregroundStyle(Color.secondary.opacity(0.35))
                .lineStyle(StrokeStyle(lineWidth: 0.5))
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { value in
                AxisGridLine()
                AxisTick()
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(axisLabel(date, unit: trend.unit, calendar: calendar))
                            .font(.caption2)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisGridLine()
                AxisTick()
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(StatisticsMath.axisLabel(number, currencyCode: trend.currencyCode))
                            .font(.caption2)
                    }
                }
            }
        }
        .chartXSelection(value: $selectedDate)
        .frame(height: 230)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("收支趋势图，按\(trend.unit.title)分桶")
        .accessibilityValue(chartAccessibilitySummary)
        .accessibilityIdentifier("statistics.trend.chart")
    }

    private var bucketWidth: CGFloat {
        if buckets.count <= 8 { return 14 }
        if buckets.count <= 20 { return 8 }
        if buckets.count <= 60 { return 4 }
        return 2
    }

    private var chartSummaryText: String {
        let overview = trend.overview
        let netIncome = InsightsFormat.amount(minor: overview.netIncomeMinor, currencyCode: trend.currencyCode, isHidden: false, signed: true)
        let netExpense = InsightsFormat.amount(minor: overview.netExpenseMinor, currencyCode: trend.currencyCode, isHidden: false, signed: true)
        let balance = InsightsFormat.amount(minor: overview.balanceMinor, currencyCode: trend.currencyCode, isHidden: false, signed: true)
        return "共 \(buckets.count) 个\(trend.unit.title)桶：净收入合计 \(netIncome)，净支出合计 \(netExpense)，结余合计 \(balance)。"
    }

    private var chartAccessibilitySummary: String {
        if services.isAmountHidden { return "金额已隐藏，图表已遮盖" }
        let extrema = bucketExtremes()
        return "按\(trend.unit.title)分桶共 \(buckets.count) 个桶。\(chartSummaryText)\(extrema)"
    }

    private func bucketExtremes() -> String {
        guard let maxIncome = buckets.max(by: { $0.netIncomeMinor < $1.netIncomeMinor }),
              let maxExpense = buckets.max(by: { $0.netExpenseMinor < $1.netExpenseMinor }),
              let minBalance = buckets.min(by: { $0.balanceMinor < $1.balanceMinor }) else { return "" }
        let a = InsightsFormat.amount(minor: maxIncome.netIncomeMinor, currencyCode: trend.currencyCode, isHidden: false)
        let b = InsightsFormat.amount(minor: maxExpense.netExpenseMinor, currencyCode: trend.currencyCode, isHidden: false)
        let c = InsightsFormat.amount(minor: minBalance.balanceMinor, currencyCode: trend.currencyCode, isHidden: false, signed: true)
        return "净收入最高的桶是 \(calendar.bucketTitle(maxIncome.range, unit: trend.unit))（\(a)）；净支出最高的桶是 \(calendar.bucketTitle(maxExpense.range, unit: trend.unit))（\(b)）；结余最低的桶是 \(calendar.bucketTitle(minBalance.range, unit: trend.unit))（\(c)）。"
    }

    private func selectedBucketCard(_ bucket: CashFlowTrendBucket, hidden: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("已选：\(calendar.bucketTitle(bucket.range, unit: trend.unit))")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 6)
                Text(InsightsFormat.dateRange(bucket.range, calendar: calendar))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                bucketValue(title: "净收入", minor: bucket.netIncomeMinor, color: .blue)
                bucketValue(title: "净支出", minor: bucket.netExpenseMinor, color: .orange)
                bucketValue(title: "结余", minor: bucket.balanceMinor, color: .purple)
            }
            Text("该桶 \(bucket.transactionCount) 笔交易；净支出/净收入按 allocation 口径，不含转账本金、校准与结算。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                openBucket(bucket)
            } label: {
                Label("查看该桶账单", systemImage: "list.bullet.rectangle")
                    .font(.footnote.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("statistics.trend.selectedBucketBills")
        }
        .padding(10)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("statistics.trend.selectedBucket")
    }

    private func bucketValue(title: String, minor: Int64, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            InsightsAmountText(
                minor: minor,
                currencyCode: trend.currencyCode,
                signed: true,
                font: .footnote.weight(.semibold),
                color: color
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func bucketRow(_ bucket: CashFlowTrendBucket, hidden: Bool) -> some View {
        Button {
            openBucket(bucket)
        } label: {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(calendar.bucketTitle(bucket.range, unit: trend.unit))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(InsightsFormat.dateRange(bucket.range, calendar: calendar))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 3) {
                    HStack(spacing: 4) {
                        Text("净收入")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        InsightsAmountText(minor: bucket.netIncomeMinor, currencyCode: trend.currencyCode, font: .caption.weight(.medium), color: .blue)
                    }
                    HStack(spacing: 4) {
                        Text("净支出")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        InsightsAmountText(minor: bucket.netExpenseMinor, currencyCode: trend.currencyCode, font: .caption.weight(.medium), color: .orange)
                    }
                    HStack(spacing: 4) {
                        Text("结余")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        InsightsAmountText(minor: bucket.balanceMinor, currencyCode: trend.currencyCode, signed: true, font: .caption.weight(.semibold), color: .purple)
                    }
                }
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(calendar.bucketTitle(bucket.range, unit: trend.unit))，区间 \(InsightsFormat.dateRange(bucket.range, calendar: calendar))，净收入 \(InsightsFormat.amountAccessibilityLabel(minor: bucket.netIncomeMinor, currencyCode: trend.currencyCode, isHidden: hidden))，净支出 \(InsightsFormat.amountAccessibilityLabel(minor: bucket.netExpenseMinor, currencyCode: trend.currencyCode, isHidden: hidden))，结余 \(InsightsFormat.amountAccessibilityLabel(minor: bucket.balanceMinor, currencyCode: trend.currencyCode, isHidden: hidden, signed: true))，\(bucket.transactionCount) 笔交易")
        .accessibilityHint("查看该桶的筛选账单")
        .accessibilityIdentifier("statistics.trend.bucket.\(Int(bucket.start.timeIntervalSince1970))")
    }

    private func openBucket(_ bucket: CashFlowTrendBucket) {
        router.openBills(filter: StatisticsDrilldown.cashFlowFilter(range: bucket.range, currencyCode: trend.currencyCode))
    }

    private func axisLabel(_ date: Date, unit: DateBucketUnit, calendar: ReportingCalendar) -> String {
        let c = calendar.calendar.dateComponents([.year, .month, .day], from: date)
        switch unit {
        case .day, .week:
            return String(format: "%02d/%02d", c.month ?? 0, c.day ?? 0)
        case .month:
            return "\(c.year ?? 0)/\(c.month ?? 0)"
        case .year:
            return "\(c.year ?? 0)年"
        }
    }
}

// MARK: - 资产趋势

/// 资产趋势：期初 + 各桶终点资产 / 负债 / 净资产；含转账、校准与期初余额，按账户余额符号拆分。
struct StatisticsAssetTrendSection: View {
    @Environment(AppServices.self) private var services
    @Environment(AppRouter.self) private var router

    let trend: AssetTrend
    let calendar: ReportingCalendar

    @State private var showAllPoints = false
    @State private var selectedDate: Date?

    private var points: [AssetTrendPoint] { trend.points }

    private var visiblePoints: [AssetTrendPoint] {
        if showAllPoints || points.count <= 12 { return points }
        return Array(points.suffix(12))
    }

    private var plotPoints: [AssetPlotPoint] {
        var result: [AssetPlotPoint] = [
            AssetPlotPoint(
                id: trend.range.start,
                date: trend.range.start,
                label: "期初",
                asset: StatisticsMath.chartMinor(trend.opening.assetMinor),
                liability: StatisticsMath.chartMinor(trend.opening.liabilityMinor),
                net: StatisticsMath.chartMinor(trend.opening.netMinor)
            )
        ]
        for point in points {
            result.append(AssetPlotPoint(
                id: point.range.end,
                date: point.range.end,
                label: calendar.bucketTitle(point.range, unit: trend.unit),
                asset: StatisticsMath.chartMinor(point.assetMinor),
                liability: StatisticsMath.chartMinor(point.liabilityMinor),
                net: StatisticsMath.chartMinor(point.netMinor)
            ))
        }
        return result
    }

    private var selectedPlot: (index: Int, point: AssetPlotPoint)? {
        guard let selectedDate, !plotPoints.isEmpty else { return nil }
        var bestIndex = 0
        var bestDistance = Double.greatestFiniteMagnitude
        for (index, item) in plotPoints.enumerated() {
            let distance = abs(item.date.timeIntervalSince(selectedDate))
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = index
            }
        }
        return (bestIndex, plotPoints[bestIndex])
    }

    var body: some View {
        let hidden = services.isAmountHidden
        InsightsCard("资产趋势", systemImage: "chart.line.uptrend.xyaxis", footnote: "区间：\(InsightsFormat.dateRange(trend.range, calendar: calendar))（\(trend.currencyCode)）。口径：区间起点期初余额 + 截至各桶终点的全部有效资金变动（含转账、余额校准、分账内部往来与期初余额），按账户余额符号拆分资产/负债。与收支公式无关，不跨币种合计；不使用收支推演资产。") {
            VStack(alignment: .leading, spacing: 12) {
                if trend.points.isEmpty {
                    InsightsEmptyState(
                        systemImage: "calendar.badge.exclamationmark",
                        title: "所选区间为空",
                        message: "当前时间范围内没有可展示的资产趋势时点，请调整时间范围。"
                    )
                } else if trend.opening.accountCount == 0 {
                    InsightsEmptyState(
                        systemImage: "building.columns",
                        title: "该币种暂无账户",
                        message: "\(trend.currencyCode) 没有可用于资产趋势的账户。请先创建账户或切换币种；不同币种不会合计。"
                    )
                } else {
                    if trend.opening.netMinor != 0 || trend.closing?.netMinor != 0 || points.contains(where: { $0.assetMinor != 0 || $0.liabilityMinor != 0 }) {
                        legend
                        if hidden {
                            InsightsChartPlaceholder(height: 230)
                        } else {
                            assetChart
                        }
                    }
                    Text(hidden ? "图表摘要：金额已隐藏。" : summaryText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(hidden ? "资产趋势摘要：金额已隐藏" : "资产趋势摘要：\(summaryText)")
                        .accessibilityIdentifier("statistics.asset.summary")

                    snapshotComparison(hidden: hidden)

                    if let selected = selectedPlot {
                        selectedPointCard(selected)
                    } else {
                        Text("点按图表中的时点或下方明细，可查看该时点资产 / 负债 / 净资产，并进入对应桶的账单。")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(spacing: 0) {
                        ForEach(Array(visiblePoints.enumerated()), id: \.element.id) { index, point in
                            if index > 0 { Divider().padding(.vertical, 4) }
                            pointRow(point, hidden: hidden)
                        }
                    }
                    .accessibilityIdentifier("statistics.asset.points")

                    if points.count > 12 {
                        Button {
                            showAllPoints.toggle()
                        } label: {
                            Label(showAllPoints ? "仅显示最近 12 个时点" : "显示全部 \(points.count) 个时点", systemImage: showAllPoints ? "chevron.up" : "chevron.down")
                                .font(.subheadline)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("statistics.asset.toggleAll")
                    }

                    Button {
                        router.openBills(filter: StatisticsDrilldown.allKindsFilter(range: trend.range, currencyCode: trend.currencyCode))
                    } label: {
                        Label("查看本期全部账单（含转账/校准）", systemImage: "list.bullet.rectangle")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("statistics.asset.allBills")
                }
            }
        }
        .onChange(of: trend.range) { _, _ in selectedDate = nil }
        .accessibilityIdentifier("statistics.asset")
    }

    private func selectedPointCard(_ selected: (index: Int, point: AssetPlotPoint)) -> some View {
        let point = selected.point
        let hasBucket = selected.index > 0 && selected.index - 1 < points.count
        let bucketRange: DateRange? = hasBucket ? points[selected.index - 1].range : nil
        let snapshot: AssetSnapshot = hasBucket ? points[selected.index - 1].snapshot : trend.opening
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("已选：\(point.label)")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 6)
                Text(InsightsFormat.dateRange(DateRange(start: trend.range.start, end: point.date), calendar: calendar))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                assetValue(title: "资产", minor: snapshot.assetMinor, color: .blue)
                assetValue(title: "负债", minor: snapshot.liabilityMinor, color: .orange)
                assetValue(title: "净资产", minor: snapshot.netMinor, signed: true, color: .purple)
            }
            Text(bucketRange == nil
                 ? "期初为区间起点前已生效的期初余额与 postings，不对应本区间内的账单。"
                 : "该时点为桶终点快照；包含转账、余额校准、分账内部往来与期初余额，不等于个人收支。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let bucketRange {
                Button {
                    router.openBills(filter: StatisticsDrilldown.allKindsFilter(range: bucketRange, currencyCode: trend.currencyCode))
                } label: {
                    Label("查看该桶账单（含转账 / 校准）", systemImage: "list.bullet.rectangle")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("statistics.asset.selectedBills")
            }
        }
        .padding(10)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("statistics.asset.selectedPoint")
    }

    private func assetValue(title: String, minor: Int64, signed: Bool = false, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            InsightsAmountText(
                minor: minor,
                currencyCode: trend.currencyCode,
                signed: signed,
                font: .footnote.weight(.semibold),
                color: color
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var legend: some View {
        HStack(spacing: 14) {
            legendItem(color: .blue, title: "资产", dashed: false)
            legendItem(color: .orange, title: "负债", dashed: true)
            legendItem(color: .purple, title: "净资产", dashed: false)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("图例：蓝色线为资产，橙色虚线为负债，紫色线为净资产")
    }

    private func legendItem(color: Color, title: String, dashed: Bool) -> some View {
        HStack(spacing: 4) {
            Rectangle()
                .fill(color)
                .frame(width: 14, height: 2)
                .opacity(dashed ? 0.75 : 1)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var assetChart: some View {
        let data = plotPoints
        return Chart {
            ForEach(data) { point in
                AreaMark(
                    x: .value("时点", point.date),
                    y: .value("净资产", point.net)
                )
                .foregroundStyle(Color.purple.opacity(0.12))
                .interpolationMethod(.monotone)
            }
            ForEach(data) { point in
                LineMark(x: .value("时点", point.date), y: .value("资产", point.asset))
                    .foregroundStyle(Color.blue)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                    .interpolationMethod(.monotone)
            }
            ForEach(data) { point in
                LineMark(x: .value("时点", point.date), y: .value("负债", point.liability))
                    .foregroundStyle(Color.orange)
                    .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 3]))
                    .interpolationMethod(.monotone)
            }
            ForEach(data) { point in
                LineMark(x: .value("时点", point.date), y: .value("净资产", point.net))
                    .foregroundStyle(Color.purple)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                    .interpolationMethod(.monotone)
            }
            if data.count <= 30 {
                ForEach(data) { point in
                    PointMark(x: .value("时点", point.date), y: .value("净资产", point.net))
                        .foregroundStyle(Color.purple)
                        .symbolSize(16)
                }
            }
            RuleMark(y: .value("零", 0.0))
                .foregroundStyle(Color.secondary.opacity(0.35))
                .lineStyle(StrokeStyle(lineWidth: 0.5))
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { value in
                AxisGridLine()
                AxisTick()
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(assetAxisLabel(date))
                            .font(.caption2)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisGridLine()
                AxisTick()
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(StatisticsMath.axisLabel(number, currencyCode: trend.currencyCode))
                            .font(.caption2)
                    }
                }
            }
        }
        .chartXSelection(value: $selectedDate)
        .frame(height: 230)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("资产趋势图，按\(trend.unit.title)展示资产、负债与净资产，可点选时点查看明细")
        .accessibilityValue(chartAccessibilitySummary)
        .accessibilityIdentifier("statistics.asset.chart")
    }

    private func assetAxisLabel(_ date: Date) -> String {
        let c = calendar.calendar.dateComponents([.year, .month, .day], from: date)
        switch trend.unit {
        case .day, .week:
            return String(format: "%02d/%02d", c.month ?? 0, c.day ?? 0)
        case .month:
            return "\(c.year ?? 0)/\(c.month ?? 0)"
        case .year:
            return "\(c.year ?? 0)年"
        }
    }

    private var summaryText: String {
        let opening = trend.opening
        let closing = trend.closing ?? opening
        let change = closing.netMinor - opening.netMinor
        let openText = InsightsFormat.amount(minor: opening.netMinor, currencyCode: trend.currencyCode, isHidden: false, signed: true)
        let closeText = InsightsFormat.amount(minor: closing.netMinor, currencyCode: trend.currencyCode, isHidden: false, signed: true)
        let changeText = InsightsFormat.amount(minor: change, currencyCode: trend.currencyCode, isHidden: false, signed: true)
        return "期初净资产 \(openText)；期末（\(InsightsFormat.dateRange(DateRange(start: points.first?.range.start ?? trend.range.start, end: trend.range.end), calendar: calendar))）资产 \(InsightsFormat.amount(minor: closing.assetMinor, currencyCode: trend.currencyCode, isHidden: false))、负债 \(InsightsFormat.amount(minor: closing.liabilityMinor, currencyCode: trend.currencyCode, isHidden: false))、净资产 \(closeText)；期间净资产变动 \(changeText)。"
    }

    private var chartAccessibilitySummary: String {
        if services.isAmountHidden { return "金额已隐藏，图表已遮盖" }
        return "\(summaryText) 共 \(trend.points.count) 个桶终点，含转账、校准与期初余额，按账户余额符号拆分资产与负债，不跨币种合计。"
    }

    private func snapshotComparison(hidden: Bool) -> some View {
        let opening = trend.opening
        let closing = trend.closing ?? opening
        let change = closing.netMinor - opening.netMinor
        return VStack(spacing: 8) {
            row(title: "期初", asset: opening.assetMinor, liability: opening.liabilityMinor, net: opening.netMinor)
            row(title: "期末", asset: closing.assetMinor, liability: closing.liabilityMinor, net: closing.netMinor)
            row(title: "净资产变动", asset: closing.assetMinor - opening.assetMinor, liability: closing.liabilityMinor - opening.liabilityMinor, net: change)
        }
        .padding(10)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func row(title: String, asset: Int64, liability: Int64, net: Int64) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                miniValue(title: "资产", minor: asset)
                miniValue(title: "负债", minor: liability)
                miniValue(title: "净资产", minor: net, signed: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func miniValue(title: String, minor: Int64, signed: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            InsightsAmountText(minor: minor, currencyCode: trend.currencyCode, signed: signed, font: .footnote.weight(.medium))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func pointRow(_ point: AssetTrendPoint, hidden: Bool) -> some View {
        Button {
            router.openBills(filter: StatisticsDrilldown.allKindsFilter(range: point.range, currencyCode: trend.currencyCode))
        } label: {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(calendar.bucketTitle(point.range, unit: trend.unit))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("截至 \(InsightsFormat.dateRange(point.range, calendar: calendar))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 2) {
                    HStack(spacing: 4) {
                        Text("资产")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        InsightsAmountText(minor: point.assetMinor, currencyCode: trend.currencyCode, font: .caption.weight(.medium), color: .blue)
                    }
                    HStack(spacing: 4) {
                        Text("负债")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        InsightsAmountText(minor: point.liabilityMinor, currencyCode: trend.currencyCode, font: .caption.weight(.medium), color: .orange)
                    }
                    HStack(spacing: 4) {
                        Text("净资产")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        InsightsAmountText(minor: point.netMinor, currencyCode: trend.currencyCode, signed: true, font: .caption.weight(.semibold), color: .purple)
                    }
                }
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(calendar.bucketTitle(point.range, unit: trend.unit))，截至 \(InsightsFormat.dateRange(point.range, calendar: calendar))，资产 \(InsightsFormat.amountAccessibilityLabel(minor: point.assetMinor, currencyCode: trend.currencyCode, isHidden: hidden))，负债 \(InsightsFormat.amountAccessibilityLabel(minor: point.liabilityMinor, currencyCode: trend.currencyCode, isHidden: hidden))，净资产 \(InsightsFormat.amountAccessibilityLabel(minor: point.netMinor, currencyCode: trend.currencyCode, isHidden: hidden, signed: true))，\(point.accountCount) 个账户")
        .accessibilityHint("查看该桶内的全部账单（含转账与校准）")
        .accessibilityIdentifier("statistics.asset.point.\(Int(point.start.timeIntervalSince1970))")
    }
}

/// 资产趋势绘图点（期初 + 各桶终点）；仅用于图表，Double 不回写账务。
private struct AssetPlotPoint: Identifiable {
    let id: Date
    let date: Date
    let label: String
    let asset: Double
    let liability: Double
    let net: Double
}
