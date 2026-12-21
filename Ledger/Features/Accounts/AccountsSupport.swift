import Foundation
import SwiftUI
import LedgerCore

// MARK: - 编辑器目标

/// 账户编辑 sheet 的 `item` 承载类型；`accountID == nil` 表示新建。
struct AccountEditorTarget: Identifiable {
    let id = UUID()
    let accountID: UUID?
}

// MARK: - 分组展示模型

struct AccountGroupSection: Identifiable {
    let id: String
    let group: AccountGroup?
    let accounts: [Account]

    var title: String { group?.name ?? "未分组" }
    var isArchivedGroup: Bool { group?.archived ?? false }
}

// MARK: - 账户余额趋势点

struct AccountBalancePoint: Identifiable, Equatable {
    let date: Date
    let minor: Int64
    var id: Date { date }
}

struct AccountCreditSummary: Equatable {
    let limitMinor: Int64
    let usedMinor: Int64
    let availableMinor: Int64
    let isOverLimit: Bool
}

// MARK: - 账户 UI 支撑

/// 账户页的纯展示辅助：排序、分组、汇总全部复用 Core 的 `BalanceEngine` / `LedgerStore` 事实，
/// 不在 UI 中自行计算余额。所有方法都在主 actor（SwiftUI 视图）调用。
@MainActor
enum AccountUISupport {
    static func typeSort(_ lhs: AccountType, _ rhs: AccountType) -> Bool {
        if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
        return lhs.name.localizedCompare(rhs.name) == .orderedAscending
    }

    static func groupSort(_ lhs: AccountGroup, _ rhs: AccountGroup) -> Bool {
        if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
        return lhs.name.localizedCompare(rhs.name) == .orderedAscending
    }

    static func accountSort(_ lhs: Account, _ rhs: Account) -> Bool {
        if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
        return lhs.name.localizedCompare(rhs.name) == .orderedAscending
    }

    static func activeTypes(store: LedgerStore) -> [AccountType] {
        store.accountTypes.sorted(by: typeSort)
    }

    static func activeGroups(store: LedgerStore) -> [AccountGroup] {
        store.accountGroups.sorted(by: groupSort)
    }

    static func typeName(for account: Account, store: LedgerStore) -> String {
        store.accountTypes.first { $0.id == account.typeID }?.name ?? "未知类型"
    }

    static func accountType(for account: Account, store: LedgerStore) -> AccountType? {
        store.accountTypes.first { $0.id == account.typeID }
    }

    static func groupName(for account: Account, store: LedgerStore) -> String? {
        guard let groupID = account.groupID else { return nil }
        return store.accountGroups.first { $0.id == groupID }?.name
    }

    /// 列表行副标题，例如 “银行卡 · 日常账户 · CNY”；系统账户固定展示为系统往来。
    static func rowSubtitle(for account: Account, store: LedgerStore) -> String {
        if account.isSystem {
            return "系统分账往来 · \(account.currencyCode)"
        }
        let type = typeName(for: account, store: store)
        if let group = groupName(for: account, store: store) {
            return "\(type) · \(group) · \(account.currencyCode)"
        }
        return "\(type) · \(account.currencyCode)"
    }

    /// 负余额绝对值（避免 `Int64.min` 取反溢出）；仅展示用。
    static func magnitude(_ value: Int64) -> Int64 {
        value == Int64.min ? Int64.max : -value
    }

    /// 当前余额：直接复用 `LedgerStore.currentBalance(for:)`（内部由 BalanceEngine 从事实派生）。
    static func balance(for account: Account, store: LedgerStore) -> Int64 {
        store.currentBalance(for: account.id)
    }

    /// 同币种资产/负债/净资产汇总；直接调用 `BalanceEngine.netWorthByCurrency`，
    /// 正余额计资产、负余额计负债，绝不跨币种相加。隐藏/归档账户按传入清单照常计入。
    static func currencySummaries(for accounts: [Account], store: LedgerStore) -> [CurrencyNetWorth] {
        (try? BalanceEngine.netWorthByCurrency(
            accounts: accounts,
            transactions: store.transactions,
            at: store.now(),
            includeAtDate: true
        )) ?? []
    }

    /// 按分组 sortOrder（进行中分组在前、已归档分组在后）和账户 sortOrder 构建分组展示。
    static func groupSections(store: LedgerStore) -> [AccountGroupSection] {
        let regular = store.regularAccounts
        let groups = store.accountGroups.sorted(by: groupSort)
        let knownGroupIDs = Set(groups.map(\.id))
        var sections: [AccountGroupSection] = []

        for archived in [false, true] {
            for group in groups where group.archived == archived {
                let items = regular
                    .filter { $0.groupID == group.id }
                    .sorted(by: accountSort)
                if !items.isEmpty {
                    sections.append(AccountGroupSection(id: "group-\(group.id.uuidString)", group: group, accounts: items))
                }
            }
        }

        let ungrouped = regular.filter { account in
            guard let groupID = account.groupID else { return true }
            return !knownGroupIDs.contains(groupID)
        }.sorted(by: accountSort)
        if !ungrouped.isEmpty {
            sections.append(AccountGroupSection(id: "ungrouped", group: nil, accounts: ungrouped))
        }
        return sections
    }

    /// 拖动排序页使用的顺序：先按分组顺序，再按账户 sortOrder。
    static func regularAccountsInDisplayOrder(store: LedgerStore) -> [Account] {
        let groupOrder = Dictionary(uniqueKeysWithValues: store.accountGroups.map { ($0.id, $0.sortOrder) })
        return store.regularAccounts.sorted { lhs, rhs in
            let leftGroup = lhs.groupID.flatMap { groupOrder[$0] } ?? Int.max
            let rightGroup = rhs.groupID.flatMap { groupOrder[$0] } ?? Int.max
            if leftGroup != rightGroup { return leftGroup < rightGroup }
            return accountSort(lhs, rhs)
        }
    }

    /// 账户某一端的带符号资金变动合计（来自该交易对该账户的 postings）。
    static func accountSideAmount(for transaction: TransactionAggregate, accountID: UUID) -> Int64 {
        let values = transaction.postings
            .filter { $0.accountID == accountID }
            .map(\.signedAmountMinor)
        return (try? MoneyMath.sum(values)) ?? 0
    }

    /// 该账户相关的有效交易（账户端流水），按发生时间倒序、同一时刻稳定排序。
    static func transactions(for account: Account, store: LedgerStore) -> [TransactionAggregate] {
        store.transactions
            .filter { transaction in
                transaction.postings.contains { $0.accountID == account.id }
            }
            .sorted(by: LedgerProjection.transactionSort)
    }

    /// 信用额度摘要：未配置额度返回 nil（UI 不伪造额度）。
    /// 已用 = 当前欠款（余额为负时的绝对值）；可用 = max(0, 额度 - 已用)。
    static func creditSummary(for account: Account, balance: Int64) -> AccountCreditSummary? {
        guard let limit = account.creditLimitMinor, limit > 0 else { return nil }
        let owed: Int64
        if balance < 0 {
            owed = balance == Int64.min ? Int64.max : -balance
        } else {
            owed = 0
        }
        let (difference, overflow) = limit.subtractingReportingOverflow(owed)
        let available = overflow ? 0 : max(0, difference)
        return AccountCreditSummary(
            limitMinor: limit,
            usedMinor: owed,
            availableMinor: available,
            isOverLimit: owed > limit
        )
    }
}

// MARK: - 余额趋势派生（调用 BalanceEngine）

/// 从事实派生账户每日余额趋势（最多 `days` 天，截止今天，按报表时区）。
/// 每个点取“该日结束时刻”的余额：`balance(at: 次日零点, includeAtDate: false)`，
/// 因此包含当天全部已发生 postings 与开户日 <= 当天的初始余额。
@MainActor
enum AccountTrendBuilder {
    static func points(for account: Account, store: LedgerStore, days: Int = 30) -> [AccountBalancePoint] {
        let calendar = store.calendar
        let now = store.now()
        let today = calendar.startOfDay(now)
        let openingDay = calendar.startOfDay(account.openingDate)
        let windowStart = calendar.addingDays(-(max(days, 1) - 1), to: today)
        let start = max(openingDay, windowStart)

        var points: [AccountBalancePoint] = []
        var cursor = start
        while cursor <= today {
            let nextDay = calendar.addingDays(1, to: cursor)
            let value = (try? BalanceEngine.balance(
                for: account,
                transactions: store.transactions,
                at: nextDay,
                includeAtDate: false
            )) ?? 0
            points.append(AccountBalancePoint(date: cursor, minor: value))
            if nextDay <= cursor { break }
            cursor = nextDay
        }
        if points.isEmpty {
            let value = (try? BalanceEngine.balance(
                for: account,
                transactions: store.transactions,
                at: now,
                includeAtDate: true
            )) ?? 0
            points.append(AccountBalancePoint(date: today, minor: value))
        }
        return points
    }
}
