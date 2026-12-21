import SwiftUI
import Foundation
import LedgerCore

// MARK: - 预算执行（当前期）

/// 统计页预算执行：调用 `store.currentBudgetPeriodViews()` 的当前期视图；
/// 余额/超额可钻取账单，也可进入预算管理。与上方统计筛选范围独立（始终为当前期）。
struct StatisticsBudgetSection: View {
    @Environment(AppServices.self) private var services
    @Environment(AppRouter.self) private var router
    @Environment(LedgerStore.self) private var store

    let budgetViews: [BudgetPeriodView]
    let currencyCode: String
    let now: Date
    let loadError: String?
    let isLoading: Bool
    let onRetry: () -> Void

    var body: some View {
        let hidden = services.isAmountHidden
        InsightsCard("预算执行 · 当前期", systemImage: "target", footnote: "当前期预算来自预算引擎的物化快照与事实重算，与上方筛选的时间范围独立。总预算与分类预算分别展示、绝不相加；不同币种独立。已使用为期间内净支出（含手续费与本人分账份额，扣除退款），可为负。") {
            VStack(alignment: .leading, spacing: 12) {
                if isLoading {
                    InsightsLoadingView(message: "正在载入当前期预算…")
                } else if let loadError {
                    InsightsBanner(style: .error, message: "预算执行载入失败：\(loadError)", retryTitle: "重试", onRetry: onRetry, identifier: "statistics.budgets.error")
                } else if budgetViews.isEmpty {
                    InsightsEmptyState(
                        systemImage: "target",
                        title: "当前币种暂无进行中的预算",
                        message: "\(currencyCode) 当前没有生效的预算周期。可以在预算管理中创建月度总预算或分类预算。"
                    )
                    Button {
                        router.openBudgets()
                    } label: {
                        Label("管理预算", systemImage: "target")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("statistics.budget.openBudgets")
                } else {
                    ForEach(Array(budgetViews.enumerated()), id: \.element.id) { index, view in
                        if index > 0 { Divider() }
                        budgetRow(view, hidden: hidden)
                    }
                    Button {
                        router.openBudgets()
                    } label: {
                        Label("管理预算", systemImage: "target")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("statistics.budget.openBudgets")
                }
            }
        }
        .accessibilityIdentifier("statistics.budgets")
    }

    @ViewBuilder
    private func budgetRow(_ view: BudgetPeriodView, hidden: Bool) -> some View {
        let categoryName: String? = view.plan.categoryID.flatMap { id in
            store.categories.first(where: { $0.id == id })?.name
        }
        let scopeLabel = view.plan.categoryID == nil ? "总预算" : "分类预算 · \(categoryName ?? "未知分类")"
        let clamped = NSDecimalNumber(decimal: view.clampedProgressRatio).doubleValue
        let tint: Color = view.isOverspent ? .red : (view.isNegativeUsage ? .orange : .accentColor)

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(view.plan.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                InsightsBadge(text: scopeLabel, tint: .secondary)
                Spacer(minLength: 4)
                Text(InsightsFormat.dateRange(DateRange(start: view.period.startAt, end: view.period.endAt), calendar: store.calendar))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            InsightsProgressBar(clampedRatio: clamped, tint: tint, accessibilityLabel: "\(view.plan.name) 预算进度")

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("已使用")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                InsightsAmountText(
                    minor: view.usageMinor,
                    currencyCode: view.plan.currencyCode,
                    signed: true,
                    font: .subheadline.weight(.semibold),
                    color: view.isNegativeUsage ? .orange : (view.isOverspent ? .red : .primary)
                )
                Spacer(minLength: 6)
                if view.isOverspent {
                    InsightsBadge(text: "超额", systemImage: "exclamationmark.triangle.fill", tint: .red)
                } else if view.isNegativeUsage {
                    InsightsBadge(text: "负净支出", systemImage: "arrow.uturn.backward.circle.fill", tint: .orange)
                }
                Text("可用 \(InsightsFormat.amount(minor: view.availableMinor, currencyCode: view.plan.currencyCode, isHidden: hidden))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                if view.isOverspent {
                    HStack(spacing: 4) {
                        Text("超额")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        InsightsAmountText(minor: view.overageMinor, currencyCode: view.plan.currencyCode, font: .footnote.weight(.semibold), color: .red)
                    }
                } else {
                    HStack(spacing: 4) {
                        Text("剩余")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        InsightsAmountText(minor: view.remainingMinor, currencyCode: view.plan.currencyCode, font: .footnote.weight(.semibold), color: view.isNegativeUsage ? .orange : .primary)
                    }
                }
                Spacer(minLength: 4)
                if view.rolloverInMinor > 0 {
                    HStack(spacing: 4) {
                        Text("结转滚入")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        InsightsAmountText(minor: view.rolloverInMinor, currencyCode: view.plan.currencyCode, font: .caption.weight(.medium), color: .secondary)
                    }
                }
            }

            if view.isNegativeUsage {
                Text("负净支出：本期退款/冲回大于支出。进度条已裁剪为 0，不表示“没花钱”；金额如实展示。")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if view.isOverspent {
                Text("已超出可用额度 \(InsightsFormat.amount(minor: view.overageMinor, currencyCode: view.plan.currencyCode, isHidden: hidden))；进度条已裁剪至 100%。")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !view.reachedThresholds.isEmpty {
                HStack(spacing: 6) {
                    Text("已触达阈值")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(view.reachedThresholds, id: \.self) { bps in
                        if hidden {
                            InsightsBadge(text: "•••", tint: .orange)
                        } else {
                            InsightsBadge(text: InsightsFormat.basisPointsText(bps, isHidden: false), tint: .orange)
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    router.openBills(filter: BudgetDrilldown.filter(plan: view.plan, period: view.period))
                } label: {
                    Label("查看本期账单", systemImage: "list.bullet.rectangle")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("statistics.budget.drill.\(view.plan.id.uuidString)")

                Text("基础 \(InsightsFormat.amount(minor: view.period.baseMinorSnapshot, currencyCode: view.plan.currencyCode, isHidden: hidden))\(view.plan.rolloverEnabled ? " · 启用结转" : "")")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 0)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - 日历账单（当月轻量摘要）

/// 日历账单轻量摘要：始终展示当前自然月；每日净收入/净支出来自 `StatisticsEngine.calendarDays`。
/// 转账、校准与分账结算不计入收支，但单独计数，并可从账单入口查看全部记录。
struct StatisticsCalendarSection: View {
    @Environment(AppServices.self) private var services
    @Environment(AppRouter.self) private var router

    let report: CalendarDaysReport
    let calendar: ReportingCalendar
    let now: Date

    @State private var showAllActiveDays = false

    private var activeDays: [CalendarDayStatistic] {
        report.days.filter { day in
            day.transactionCount > 0 || day.transferCount > 0 || day.adjustmentCount > 0 || day.sharedSettlementCount > 0
                || day.grossIncomeMinor > 0 || day.grossExpenseMinor > 0 || day.refundMinor > 0 || day.incomeReversalMinor > 0
        }
    }

    private var visibleActiveDays: [CalendarDayStatistic] {
        if showAllActiveDays || activeDays.count <= 7 { return activeDays }
        return Array(activeDays.suffix(7))
    }

    private var monthRange: DateRange { report.range }

    private var transferCount: Int { report.days.reduce(0) { $0 + $1.transferCount } }
    private var adjustmentCount: Int { report.days.reduce(0) { $0 + $1.adjustmentCount } }
    private var settlementCount: Int { report.days.reduce(0) { $0 + $1.sharedSettlementCount } }

    var body: some View {
        let hidden = services.isAmountHidden
        InsightsCard("日历账单 · 本月", systemImage: "calendar", footnote: "每日净收入/净支出只来自 allocation；转账、余额校准与分账结算不计入收支，单独计数，也不进入预算。账单入口会展示当月该币种的全部记录（含转账/校准），便于核对。") {
            VStack(alignment: .leading, spacing: 12) {
                Text("\(InsightsFormat.dateRange(monthRange, calendar: calendar))（当前自然月，按报表时区 \(calendar.timeZoneID)）")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(alignment: .top, spacing: 10) {
                    miniStat(title: "本月净收入", minor: report.overview.netIncomeMinor, signed: true, color: .blue)
                    miniStat(title: "本月净支出", minor: report.overview.netExpenseMinor, signed: true, color: .orange)
                }

                Text("有收支或资金活动的天数 \(activeDays.count) 天 / 共 \(report.days.count) 天 · 转账 \(transferCount) 笔（不计收支）· 余额校准 \(adjustmentCount) 笔（不计收支）· 分账结算 \(settlementCount) 笔（不计收支）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("statistics.calendar.summary")

                if activeDays.isEmpty {
                    InsightsEmptyState(
                        systemImage: "calendar.badge.exclamationmark",
                        title: "本月尚无账单活动",
                        message: "\(report.currencyCode) 在当前自然月没有交易、转账或余额校准记录。"
                    )
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(visibleActiveDays.enumerated()), id: \.element.id) { index, day in
                            if index > 0 { Divider().padding(.vertical, 4) }
                            dayRow(day, hidden: hidden)
                        }
                    }
                    .accessibilityIdentifier("statistics.calendar.days")

                    if activeDays.count > 7 {
                        Button {
                            showAllActiveDays.toggle()
                        } label: {
                            Label(showAllActiveDays ? "仅显示最近 7 天" : "显示全部 \(activeDays.count) 个活动日", systemImage: showAllActiveDays ? "chevron.up" : "chevron.down")
                                .font(.subheadline)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("statistics.calendar.toggleAll")
                    }
                }

                Button {
                    router.openBills(filter: StatisticsDrilldown.allKindsFilter(range: monthRange, currencyCode: report.currencyCode))
                } label: {
                    Label("查看本月账单（含转账 / 校准）", systemImage: "calendar")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("statistics.calendar.openBills")
            }
        }
        .accessibilityIdentifier("statistics.calendar")
    }

    private func miniStat(title: String, minor: Int64, signed: Bool, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            InsightsAmountText(minor: minor, currencyCode: report.currencyCode, signed: signed, font: .subheadline.weight(.semibold), color: color)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func dayRow(_ day: CalendarDayStatistic, hidden: Bool) -> some View {
        Button {
            router.openBills(filter: StatisticsDrilldown.allKindsFilter(range: day.range, currencyCode: report.currencyCode))
        } label: {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(calendar.dayTitle(day.date))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("\(day.transactionCount) 笔交易\(day.transferCount > 0 ? " · 转账 \(day.transferCount)" : "")\(day.adjustmentCount > 0 ? " · 校准 \(day.adjustmentCount)" : "")\(day.sharedSettlementCount > 0 ? " · 结算 \(day.sharedSettlementCount)" : "")")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 2) {
                    HStack(spacing: 4) {
                        Text("净收入")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        InsightsAmountText(minor: day.netIncomeMinor, currencyCode: report.currencyCode, font: .caption.weight(.medium), color: .blue)
                    }
                    HStack(spacing: 4) {
                        Text("净支出")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        InsightsAmountText(minor: day.netExpenseMinor, currencyCode: report.currencyCode, font: .caption.weight(.medium), color: .orange)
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
        .accessibilityLabel("\(calendar.shortDateTitle(day.date))，净收入 \(InsightsFormat.amountAccessibilityLabel(minor: day.netIncomeMinor, currencyCode: report.currencyCode, isHidden: hidden))，净支出 \(InsightsFormat.amountAccessibilityLabel(minor: day.netExpenseMinor, currencyCode: report.currencyCode, isHidden: hidden))，\(day.transactionCount) 笔交易，转账 \(day.transferCount) 笔不计收支，校准 \(day.adjustmentCount) 笔不计收支，分账结算 \(day.sharedSettlementCount) 笔不计收支")
        .accessibilityHint("查看当日全部账单（含转账与校准）")
        .accessibilityIdentifier("statistics.calendar.day.\(day.dayKey)")
    }
}
