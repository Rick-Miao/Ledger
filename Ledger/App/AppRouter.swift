import Foundation
import Observation
import LedgerCore

enum LedgerTab: Hashable, CaseIterable {
    case overview
    case bills
    case accounts
    case statistics

    var title: String {
        switch self {
        case .overview: return "总览"
        case .bills: return "账单"
        case .accounts: return "账户"
        case .statistics: return "统计"
        }
    }

    var systemImage: String {
        switch self {
        case .overview: return "house.fill"
        case .bills: return "list.bullet.rectangle.portrait"
        case .accounts: return "building.columns.fill"
        case .statistics: return "chart.xyaxis.line"
        }
    }
}

/// 跨 Tab / 全局动作的轻量路由。只描述意图，不持有业务数据。
@MainActor
@Observable
final class AppRouter {
    var selectedTab: LedgerTab = .overview
    var isQuickAddPresented = false
    var quickAddTemplateID: UUID?
    var quickAddKind: TransactionKind?
    var quickAddAccountID: UUID?
    // 跨功能入口统一由根视图持有 sheet/navigation，避免 Feature 间直接依赖彼此的具体 View 类型。
    var isSettingsPresented = false
    var isBudgetListPresented = false
    var isSavingsListPresented = false
    var isTemplatesPresented = false
    var isRecurringPresented = false
    var isSharedExpensesPresented = false
    var isExportPresented = false
    var exportInitialFilter: TransactionFilter?
    var presentedTransactionID: UUID?
    /// 统计/账户钻取请求：切到账单 Tab 后由 BillsView 消费并应用。
    var pendingBillFilter: TransactionFilter?

    /// 打开全局记账入口。模板仅预填草稿，仍由用户在表单中确认保存。
    func openQuickAdd(templateID: UUID? = nil, kind: TransactionKind? = nil, accountID: UUID? = nil) {
        quickAddTemplateID = templateID
        quickAddKind = kind ?? .expense
        quickAddAccountID = accountID
        isQuickAddPresented = true
    }

    func dismissQuickAdd() {
        isQuickAddPresented = false
        quickAddTemplateID = nil
        quickAddKind = nil
        quickAddAccountID = nil
    }

    func openSettings() { isSettingsPresented = true }
    func openBudgets() { isBudgetListPresented = true }
    func openSavings() { isSavingsListPresented = true }
    func openTemplates() { isTemplatesPresented = true }
    func openRecurring() { isRecurringPresented = true }
    func openSharedExpenses() { isSharedExpensesPresented = true }
    func openTransactionDetail(_ id: UUID) { presentedTransactionID = id }

    /// 从账单/统计导出入口打开导出配置；完整数据备份入口在设置中，不受账单筛选影响。
    func openExport(filter: TransactionFilter? = nil) {
        exportInitialFilter = filter ?? .all
        isExportPresented = true
    }

    /// 转到账单 Tab，并让 BillsView 应用来自统计/账户的筛选条件。
    func openBills(filter: TransactionFilter? = nil) {
        pendingBillFilter = filter
        selectedTab = .bills
    }
}
