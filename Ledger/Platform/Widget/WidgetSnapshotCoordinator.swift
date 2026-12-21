import Foundation
import WidgetKit
import LedgerCore

/// 将投影派生为 Widget 只读快照。快照不是账本事实：任何展示都来自当前有效交易重算结果。
@MainActor
final class WidgetSnapshotCoordinator {
    static let shared = WidgetSnapshotCoordinator()
    private init() {}

    func refresh(store: LedgerStore, services: AppServices) async {
        let now = store.now()
        let settings = store.settings
        let currency = settings.widgetCurrencyCode ?? settings.defaultCurrencyCode
        let sensitiveAllowed = settings.widgetShowsSensitiveAmounts && !services.isAmountHidden && !services.isLocked

        var snapshot = WidgetSnapshot(
            generatedAt: now,
            currencyCode: currency,
            sensitiveDisplayAllowed: sensitiveAllowed,
            accountCount: store.accounts.count,
            hasAnyData: !store.accounts.isEmpty || !store.transactions.isEmpty
        )

        if sensitiveAllowed {
            let worth = store.netWorthByCurrency().first(where: { $0.currencyCode == currency })
            snapshot.netWorthMinor = worth?.netMinor
            snapshot.assetMinor = worth?.assetMinor
            snapshot.liabilityMinor = worth?.liabilityMinor

            if let month = try? store.calendar.dateRange(preset: .month, now: now) {
                let monthlyTransactions = store.transactions.filter { month.contains($0.occurredAt) }
                if let summaries = try? BillQueryEngine(
                    transactions: monthlyTransactions,
                    accounts: store.accounts,
                    categories: store.categories,
                    tags: store.tags,
                    counterparties: store.counterparties,
                    calendar: store.calendar
                ).summaries(for: monthlyTransactions) {
                    let summary = summaries.first(where: { $0.currencyCode == currency })
                    snapshot.monthlyExpenseMinor = summary?.netExpenseMinor
                    snapshot.monthlyIncomeMinor = summary?.netIncomeMinor
                }
            }

            if let views = try? store.currentBudgetPeriodViews() {
                let candidates = views.filter { $0.plan.currencyCode == currency }
                if let budget = candidates.first(where: { $0.plan.categoryID == nil }) ?? candidates.first {
                    snapshot.budgetName = budget.plan.name
                    snapshot.budgetUsageMinor = budget.usageMinor
                    snapshot.budgetAvailableMinor = budget.availableMinor
                    snapshot.budgetOverspent = budget.isOverspent
                }
            }
        }

        WidgetSnapshotStore.save(snapshot)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// 全量删除/清除数据时清空 Widget 只读快照并刷新时间线。
    func clear() {
        WidgetSnapshotStore.clear()
        WidgetCenter.shared.reloadAllTimelines()
    }
}
