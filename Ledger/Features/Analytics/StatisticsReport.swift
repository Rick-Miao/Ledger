import Foundation
import LedgerCore

/// 统计页一次加载所需的全部输入快照（全部为 Sendable 值类型，可安全传入后台任务）。
/// 所有金额口径统一委托 `StatisticsEngine`，视图不自行计算收支/资产/账户/标签/商家/同期数据。
struct StatisticsReportInput: Sendable {
    let transactions: [TransactionAggregate]
    let accounts: [Account]
    let categories: [LedgerCore.Category]
    let tags: [LedgerCore.Tag]
    let counterparties: [Counterparty]
    let calendar: ReportingCalendar
    let currencyCode: String
    let range: DateRange
    let unit: DateBucketUnit
    let comparisonKind: PeriodComparisonKind
    let comparisonProgress: PeriodComparisonProgress
    let now: Date
    let currentMonthRange: DateRange
}

/// 一次统计计算的不可变结果；所有金额均为所选单一币种，绝不混币。
struct StatisticsReportSnapshot: Sendable {
    let currencyCode: String
    let range: DateRange
    let unit: DateBucketUnit
    let generatedAt: Date
    let overview: CashFlowOverview
    let expenseBreakdown: CategoryBreakdown
    let incomeBreakdown: CategoryBreakdown
    let cashFlowTrend: CashFlowTrend
    let assetTrend: AssetTrend
    let accountStatistics: AccountStatisticsReport
    let tagStatistics: TagStatisticsReport
    let merchantStatistics: MerchantStatisticsReport
    let calendarDays: CalendarDaysReport
    let comparison: PeriodComparison
}

/// 统计计算入口：在后台执行全部 `StatisticsEngine` 调用并汇总为一个结果。
enum StatisticsReportLoader {
    static func makeReport(_ input: StatisticsReportInput) -> Result<StatisticsReportSnapshot, InsightsInputError> {
        do {
            let engine = StatisticsEngine(
                transactions: input.transactions,
                accounts: input.accounts,
                categories: input.categories,
                tags: input.tags,
                counterparties: input.counterparties,
                calendar: input.calendar
            )
            let overview = try engine.overview(range: input.range, currency: input.currencyCode)
            let expenseBreakdown = try engine.categoryBreakdown(range: input.range, currency: input.currencyCode, direction: .expense)
            let incomeBreakdown = try engine.categoryBreakdown(range: input.range, currency: input.currencyCode, direction: .income)
            let cashFlowTrend = try engine.cashFlowTrend(range: input.range, currency: input.currencyCode, unit: input.unit)
            let assetTrend = try engine.assetTrend(range: input.range, currency: input.currencyCode, unit: input.unit)
            let accountStatistics = try engine.accountStatistics(range: input.range, currency: input.currencyCode)
            let tagStatistics = try engine.tagStatistics(range: input.range, currency: input.currencyCode)
            let merchantStatistics = try engine.merchantStatistics(range: input.range, currency: input.currencyCode)
            let calendarDays = try engine.calendarDays(range: input.currentMonthRange, currency: input.currencyCode)
            let comparison = try engine.periodComparison(
                kind: input.comparisonKind,
                progress: input.comparisonProgress,
                currency: input.currencyCode,
                now: input.now
            )
            return .success(StatisticsReportSnapshot(
                currencyCode: input.currencyCode,
                range: input.range,
                unit: input.unit,
                generatedAt: input.now,
                overview: overview,
                expenseBreakdown: expenseBreakdown,
                incomeBreakdown: incomeBreakdown,
                cashFlowTrend: cashFlowTrend,
                assetTrend: assetTrend,
                accountStatistics: accountStatistics,
                tagStatistics: tagStatistics,
                merchantStatistics: merchantStatistics,
                calendarDays: calendarDays,
                comparison: comparison
            ))
        } catch {
            return .failure(InsightsInputError(error.localizedDescription))
        }
    }
}

// MARK: - 钻取过滤器（统一走 router.openBills(filter:)）

enum StatisticsDrilldown {
    /// 参与个人收支口径的交易类型（含手续费所在的转账、分账本人份额、退款/冲回）。
    static let cashFlowKinds: Set<TransactionKind> = [.expense, .income, .refund, .sharedExpense, .transfer]

    static func cashFlowFilter(range: DateRange, currencyCode: String, categoryIDs: Set<UUID>? = nil) -> TransactionFilter {
        TransactionFilter(
            kinds: cashFlowKinds,
            currencyCode: currencyCode,
            categoryIDs: categoryIDs,
            occurredAt: range
        )
    }

    static func allKindsFilter(range: DateRange, currencyCode: String) -> TransactionFilter {
        TransactionFilter(currencyCode: currencyCode, occurredAt: range)
    }

    static func tagFilter(range: DateRange, currencyCode: String, tagID: UUID) -> TransactionFilter {
        TransactionFilter(
            kinds: cashFlowKinds,
            currencyCode: currencyCode,
            tagIDs: Set([tagID]),
            occurredAt: range
        )
    }

    static func merchantFilter(range: DateRange, currencyCode: String, counterpartyID: UUID?) -> TransactionFilter {
        TransactionFilter(
            kinds: cashFlowKinds,
            currencyCode: currencyCode,
            counterpartyIDs: counterpartyID.map { Set([$0]) },
            occurredAt: range
        )
    }

    static func accountFilter(range: DateRange, currencyCode: String, accountID: UUID) -> TransactionFilter {
        TransactionFilter(
            accountIDs: [accountID],
            currencyCode: currencyCode,
            occurredAt: range
        )
    }
}

// MARK: - 通用小工具

enum StatisticsMath {
    /// 图表渲染用的精确近似：先由 Int64 最小单位转换为 Double 仅用于绘制，绝不回写账务。
    static func chartMinor(_ minor: Int64) -> Double {
        Double(minor)
    }

    /// 把图表值（最小货币单位，Double）格式化回带币种符号的轴标签。
    static func axisLabel(_ value: Double, currencyCode: String) -> String {
        let rounded = value.rounded()
        guard rounded.isFinite, abs(rounded) <= Double(Int64.max) else { return "" }
        return CurrencyCatalog.format(minor: Int64(rounded), currencyCode: currencyCode, includeSymbol: true)
    }

    /// 便捷百分比数字（0.25 → 25.0）。
    static func percentPoints(_ ratio: Decimal?) -> Decimal? {
        guard let ratio else { return nil }
        return ratio * 100
    }
}
