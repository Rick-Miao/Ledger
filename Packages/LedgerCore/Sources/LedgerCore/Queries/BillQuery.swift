import Foundation

public struct AmountRangeFilter: Codable, Equatable, Hashable, Sendable {
    public var minMinor: Int64?
    public var maxMinor: Int64?
    public var currencyCode: String

    public init(minMinor: Int64?, maxMinor: Int64?, currencyCode: String) {
        self.minMinor = minMinor
        self.maxMinor = maxMinor
        self.currencyCode = currencyCode.uppercased()
    }
}

/// 账单列表、搜索、筛选、日历与导出的统一过滤对象。
///
/// - 空集合/nil 均表示“不限”；多选标签/分类/商家为“任一命中”。
/// - 转账账户过滤命中任一端且不重复；金额区间必须显式币种。
/// - 与报表时区相关的日期范围由调用方用 ReportingCalendar 生成半开区间。
public struct TransactionFilter: Codable, Equatable, Hashable, Sendable {
    public var searchText: String?
    public var kinds: Set<TransactionKind>?
    public var accountIDs: Set<UUID>?
    public var currencyCode: String?
    public var categoryIDs: Set<UUID>?
    public var tagIDs: Set<UUID>?
    public var counterpartyIDs: Set<UUID>?
    public var amountRange: AmountRangeFilter?
    public var occurredAt: DateRange?

    public init(
        searchText: String? = nil,
        kinds: Set<TransactionKind>? = nil,
        accountIDs: Set<UUID>? = nil,
        currencyCode: String? = nil,
        categoryIDs: Set<UUID>? = nil,
        tagIDs: Set<UUID>? = nil,
        counterpartyIDs: Set<UUID>? = nil,
        amountRange: AmountRangeFilter? = nil,
        occurredAt: DateRange? = nil
    ) {
        self.searchText = searchText
        self.kinds = kinds
        self.accountIDs = accountIDs
        self.currencyCode = currencyCode
        self.categoryIDs = categoryIDs
        self.tagIDs = tagIDs
        self.counterpartyIDs = counterpartyIDs
        self.amountRange = amountRange
        self.occurredAt = occurredAt
    }

    public static let all = TransactionFilter()

    public var isEmpty: Bool {
        let searchEmpty = (searchText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let kindsEmpty = (kinds ?? []).isEmpty
        let accountsEmpty = (accountIDs ?? []).isEmpty
        let categoriesEmpty = (categoryIDs ?? []).isEmpty
        let tagsEmpty = (tagIDs ?? []).isEmpty
        let counterpartiesEmpty = (counterpartyIDs ?? []).isEmpty
        let currencyEmpty = (currencyCode ?? "").isEmpty
        return searchEmpty && kindsEmpty && accountsEmpty && categoriesEmpty && tagsEmpty && counterpartiesEmpty && currencyEmpty && amountRange == nil && occurredAt == nil
    }

    /// 过滤器涉及的显式币种（金额区间优先，其次币种选择）。
    public var effectiveCurrencyCode: String? {
        amountRange?.currencyCode ?? currencyCode?.uppercased()
    }
}

public struct CurrencyFlowSummary: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String { currencyCode }
    public var currencyCode: String
    public var grossIncomeMinor: Int64
    public var incomeReversalMinor: Int64
    public var netIncomeMinor: Int64
    public var grossExpenseMinor: Int64
    public var refundMinor: Int64
    public var netExpenseMinor: Int64
    public var balanceMinor: Int64

    public init(
        currencyCode: String,
        grossIncomeMinor: Int64,
        incomeReversalMinor: Int64,
        netIncomeMinor: Int64,
        grossExpenseMinor: Int64,
        refundMinor: Int64,
        netExpenseMinor: Int64,
        balanceMinor: Int64
    ) {
        self.currencyCode = currencyCode
        self.grossIncomeMinor = grossIncomeMinor
        self.incomeReversalMinor = incomeReversalMinor
        self.netIncomeMinor = netIncomeMinor
        self.grossExpenseMinor = grossExpenseMinor
        self.refundMinor = refundMinor
        self.netExpenseMinor = netExpenseMinor
        self.balanceMinor = balanceMinor
    }
}

public struct TransactionDayGroup: Identifiable, Equatable, Sendable {
    public var id: String { dayKey }
    public var dayKey: String
    public var dayStart: Date
    public var transactions: [TransactionAggregate]

    public init(dayKey: String, dayStart: Date, transactions: [TransactionAggregate]) {
        self.dayKey = dayKey
        self.dayStart = dayStart
        self.transactions = transactions
    }
}

public struct BillQueryResult: Equatable, Sendable {
    /// 按报表时区交易日倒序、同一时刻按 logicalID 升序的稳定顺序。
    public var transactions: [TransactionAggregate]
    /// 按同一排序分组的交易日。
    public var groups: [TransactionDayGroup]
    /// 仅按有效 allocation 汇总；每个币种独立，不混币种。
    public var currencySummaries: [CurrencyFlowSummary]
    public var totalCount: Int

    public init(
        transactions: [TransactionAggregate],
        groups: [TransactionDayGroup],
        currencySummaries: [CurrencyFlowSummary],
        totalCount: Int
    ) {
        self.transactions = transactions
        self.groups = groups
        self.currencySummaries = currencySummaries
        self.totalCount = totalCount
    }
}

public enum BillQueryError: Error, LocalizedError, Equatable, Sendable {
    case invalidAmountRange(String)
    case unsupportedCurrency(String)
    case invalidDateRange
    case overflow

    public var errorDescription: String? {
        switch self {
        case .invalidAmountRange(let detail): return "金额区间无效：\(detail)"
        case .unsupportedCurrency(let code): return "不支持的币种：\(code)"
        case .invalidDateRange: return "日期范围无效：起点必须早于终点"
        case .overflow: return "汇总金额超出可精确表示的范围"
        }
    }
}

/// 账单查询与搜索。只读有效交易投影；列表、日历、钻取与导出共用同一过滤器语义。
public struct BillQueryEngine: Sendable {
    public let transactions: [TransactionAggregate]
    public let accounts: [Account]
    public let categories: [Category]
    public let tags: [Tag]
    public let counterparties: [Counterparty]
    public let calendar: ReportingCalendar

    public init(
        transactions: [TransactionAggregate],
        accounts: [Account],
        categories: [Category],
        tags: [Tag],
        counterparties: [Counterparty],
        calendar: ReportingCalendar
    ) {
        self.transactions = transactions
        self.accounts = accounts
        self.categories = categories
        self.tags = tags
        self.counterparties = counterparties
        self.calendar = calendar
    }

    public func validate(_ filter: TransactionFilter) throws {
        let activeCurrency = filter.effectiveCurrencyCode
        if let code = activeCurrency, CurrencyCatalog.currency(for: code) == nil {
            throw BillQueryError.unsupportedCurrency(code)
        }
        if let range = filter.amountRange {
            guard CurrencyCatalog.currency(for: range.currencyCode) != nil else {
                throw BillQueryError.unsupportedCurrency(range.currencyCode)
            }
            if let min = range.minMinor, min < 0 { throw BillQueryError.invalidAmountRange("最小金额不能为负") }
            if let max = range.maxMinor, max < 0 { throw BillQueryError.invalidAmountRange("最大金额不能为负") }
            if let min = range.minMinor, let max = range.maxMinor, min > max {
                throw BillQueryError.invalidAmountRange("最小金额不能大于最大金额")
            }
            if let chosen = filter.currencyCode?.uppercased(), chosen != range.currencyCode {
                throw BillQueryError.invalidAmountRange("金额区间币种必须与账单币种筛选一致")
            }
        }
        if let range = filter.occurredAt, !range.isValid {
            throw BillQueryError.invalidDateRange
        }
    }

    /// 返回过滤后的有效交易，按交易日倒序、同一时刻 logicalID 升序。
    public func transactions(matching filter: TransactionFilter) throws -> [TransactionAggregate] {
        try validate(filter)
        let prepared = PreparedFilter(filter: filter, categories: categories, accounts: accounts, tags: tags, counterparties: counterparties)
        let filtered = transactions.filter { prepared.matches($0) }
        return filtered.sorted(by: LedgerProjection.transactionSort)
    }

    public func query(_ filter: TransactionFilter) throws -> BillQueryResult {
        let list = try transactions(matching: filter)
        let groups = groupByDay(list)
        let summaries = try summaries(for: list)
        return BillQueryResult(transactions: list, groups: groups, currencySummaries: summaries, totalCount: list.count)
    }

    public func groupByDay(_ list: [TransactionAggregate]) -> [TransactionDayGroup] {
        var byKey: [String: [TransactionAggregate]] = [:]
        var order: [String] = []
        for tx in list {
            let key = calendar.dayKey(for: tx.occurredAt)
            if byKey[key] == nil {
                order.append(key)
                byKey[key] = []
            }
            byKey[key]?.append(tx)
        }
        // 输入通常已按时间倒序；按日键显式倒序，保证稳定（yyyy-MM-dd 字典序即时间序）。
        return order.sorted(by: >).compactMap { key in
            guard let txs = byKey[key], let first = txs.first else { return nil }
            return TransactionDayGroup(dayKey: key, dayStart: calendar.startOfDay(first.occurredAt), transactions: txs)
        }
    }

    /// 给定交易集合，按币种汇总收支（只来自 allocation；转账/校准/结算本金不计）。
    public func summaries(for list: [TransactionAggregate]) throws -> [CurrencyFlowSummary] {
        struct Bucket {
            var grossIncome: Int64 = 0
            var incomeReversal: Int64 = 0
            var grossExpense: Int64 = 0
            var refund: Int64 = 0
        }
        var buckets: [String: Bucket] = [:]
        do {
            for tx in list {
                for allocation in tx.allocations {
                    let amount = allocation.signedAmountMinor
                    var bucket = buckets[allocation.currencyCode] ?? Bucket()
                    switch allocation.direction {
                    case .income:
                        if amount >= 0 {
                            bucket.grossIncome = try MoneyMath.add(bucket.grossIncome, amount)
                        } else {
                            bucket.incomeReversal = try MoneyMath.add(bucket.incomeReversal, try MoneyMath.negate(amount))
                        }
                    case .expense:
                        if amount >= 0 {
                            bucket.grossExpense = try MoneyMath.add(bucket.grossExpense, amount)
                        } else {
                            bucket.refund = try MoneyMath.add(bucket.refund, try MoneyMath.negate(amount))
                        }
                    }
                    buckets[allocation.currencyCode] = bucket
                }
            }
            return try buckets.keys.sorted().map { code in
                let b = buckets[code] ?? Bucket()
                let netIncome = try MoneyMath.subtract(b.grossIncome, b.incomeReversal)
                let netExpense = try MoneyMath.subtract(b.grossExpense, b.refund)
                let balance = try MoneyMath.subtract(netIncome, netExpense)
                return CurrencyFlowSummary(
                    currencyCode: code,
                    grossIncomeMinor: b.grossIncome,
                    incomeReversalMinor: b.incomeReversal,
                    netIncomeMinor: netIncome,
                    grossExpenseMinor: b.grossExpense,
                    refundMinor: b.refund,
                    netExpenseMinor: netExpense,
                    balanceMinor: balance
                )
            }
        } catch {
            throw BillQueryError.overflow
        }
    }
}

private struct PreparedFilter {
    let filter: TransactionFilter
    let searchTokens: [String]
    let selectedKinds: Set<TransactionKind>?
    let selectedAccounts: Set<UUID>?
    let selectedCategories: Set<UUID>
    let selectedTags: Set<UUID>
    let selectedCounterparties: Set<UUID>
    let activeCurrency: String?
    let accountsByID: [UUID: Account]
    let categoriesByID: [UUID: Category]
    let tagsByID: [UUID: Tag]
    let counterpartiesByID: [UUID: Counterparty]

    init(filter: TransactionFilter, categories: [Category], accounts: [Account], tags: [Tag], counterparties: [Counterparty]) {
        self.filter = filter
        self.searchTokens = (filter.searchText ?? "")
            .split(whereSeparator: { $0.isWhitespace })
            .map { Self.normalize(String($0)) }
            .filter { !$0.isEmpty }
        let kinds = filter.kinds ?? []
        self.selectedKinds = kinds.isEmpty ? nil : kinds
        let accountIDs = filter.accountIDs ?? []
        self.selectedAccounts = accountIDs.isEmpty ? nil : accountIDs
        self.selectedTags = filter.tagIDs ?? []
        self.selectedCounterparties = filter.counterpartyIDs ?? []
        self.activeCurrency = filter.effectiveCurrencyCode
        self.accountsByID = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
        self.categoriesByID = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
        self.tagsByID = Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0) })
        self.counterpartiesByID = Dictionary(uniqueKeysWithValues: counterparties.map { ($0.id, $0) })

        let rawSelected = filter.categoryIDs ?? []
        if rawSelected.isEmpty {
            self.selectedCategories = []
        } else {
            var children: [UUID: [UUID]] = [:]
            for category in categories {
                if let parent = category.parentID { children[parent, default: []].append(category.id) }
            }
            var expanded = rawSelected
            var queue = Array(rawSelected)
            while let current = queue.popLast() {
                for child in children[current] ?? [] where expanded.insert(child).inserted {
                    queue.append(child)
                }
            }
            self.selectedCategories = expanded
        }
    }

    static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "zh_CN"))
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func matches(_ tx: TransactionAggregate) -> Bool {
        if let selectedKinds, !selectedKinds.contains(tx.kind) { return false }
        if let selectedAccounts {
            guard tx.postings.contains(where: { selectedAccounts.contains($0.accountID) }) else { return false }
        }
        if let activeCurrency {
            guard tx.currencyCodes.contains(activeCurrency) else { return false }
        }
        if !selectedCategories.isEmpty {
            guard tx.allocations.contains(where: { selectedCategories.contains($0.categoryID) }) else { return false }
        }
        if !selectedTags.isEmpty {
            guard tx.tagIDs.contains(where: { selectedTags.contains($0) }) else { return false }
        }
        if !selectedCounterparties.isEmpty {
            guard let cp = tx.counterpartyID, selectedCounterparties.contains(cp) else { return false }
        }
        if let range = filter.occurredAt, !range.contains(tx.occurredAt) { return false }
        if let amountRange = filter.amountRange {
            let amounts = amountsForFilter(tx, currency: amountRange.currencyCode)
            guard amounts.contains(where: { amount in
                let minOK = amountRange.minMinor.map { amount >= $0 } ?? true
                let maxOK = amountRange.maxMinor.map { amount <= $0 } ?? true
                return minOK && maxOK
            }) else { return false }
        }
        if !searchTokens.isEmpty {
            let haystack = searchHaystack(tx)
            for token in searchTokens where !haystack.contains(token) { return false }
        }
        return true
    }

    /// 金额区间针对显式币种的实际交易金额。若限定账户，则按该账户在所选币种的资金腿；
    /// 否则按交易主金额（转账两端/手续费、校准差额、分账总额/结算额）。
    private func amountsForFilter(_ tx: TransactionAggregate, currency: String) -> [Int64] {
        if let selectedAccounts {
            return tx.postings
                .filter { selectedAccounts.contains($0.accountID) && $0.currencyCode == currency }
                .compactMap { Self.magnitude($0.signedAmountMinor) }
        }
        switch tx.kind {
        case .expense, .income, .refund:
            let net = tx.allocations.filter { $0.currencyCode == currency }.reduce(Int64(0)) { $0 + $1.signedAmountMinor }
            if let m = Self.magnitude(net) { return [m] }
            return []
        case .sharedExpense:
            let net = tx.allocations.filter { $0.currencyCode == currency }.reduce(Int64(0)) { $0 + $1.signedAmountMinor }
            if let m = Self.magnitude(net) { return [m] }
            return []
        case .transfer:
            guard let d = tx.transferDetails else { return [] }
            var values: [Int64] = []
            if d.sourceCurrencyCode == currency && d.sourceAmountMinor > 0 { values.append(d.sourceAmountMinor) }
            if d.targetCurrencyCode == currency && d.targetAmountMinor > 0 { values.append(d.targetAmountMinor) }
            if let fee = d.fee, fee.currencyCode == currency, fee.amountMinor > 0 {
                // 手续费与本金同币种时，不重复作为主金额；仅当没有本金命中该币种时补入。
                if values.isEmpty { values.append(fee.amountMinor) }
            }
            return values
        case .adjustment:
            guard let d = tx.adjustmentDetails, let posting = tx.postings.first, posting.currencyCode == currency,
                  let magnitude = Self.magnitude(d.differenceMinor) else { return [] }
            return [magnitude]
        case .sharedSettlement:
            guard let d = tx.settlementDetails, d.currencyCode == currency, d.amountMinor > 0 else { return [] }
            return [d.amountMinor]
        }
    }

    static func magnitude(_ value: Int64) -> Int64? {
        value == Int64.min ? nil : Swift.abs(value)
    }

    private func searchHaystack(_ tx: TransactionAggregate) -> String {
        var parts: [String] = []
        if let note = tx.note { parts.append(note) }
        if let cp = tx.counterpartyID, let name = counterpartiesByID[cp]?.name { parts.append(name) }
        for posting in tx.postings {
            if let name = accountsByID[posting.accountID]?.name { parts.append(name) }
        }
        for allocation in tx.allocations {
            if let category = categoriesByID[allocation.categoryID] {
                parts.append(category.name)
                if let parent = category.parentID, let parentName = categoriesByID[parent]?.name {
                    parts.append(parentName)
                }
            }
            if let note = allocation.note { parts.append(note) }
        }
        for tagID in tx.tagIDs {
            if let name = tagsByID[tagID]?.name { parts.append(name) }
        }
        if let shared = tx.sharedExpenseDetails {
            if let payer = shared.payerCounterpartyID, let name = counterpartiesByID[payer]?.name { parts.append(name) }
            for participant in shared.participants {
                if let name = counterpartiesByID[participant.counterpartyID]?.name { parts.append(name) }
            }
        }
        if let settlement = tx.settlementDetails, let name = counterpartiesByID[settlement.counterpartyID]?.name {
            parts.append(name)
        }
        return Self.normalize(parts.joined(separator: " "))
    }
}
