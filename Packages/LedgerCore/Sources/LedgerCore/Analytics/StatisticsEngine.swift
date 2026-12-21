import Foundation

/// Ledger 统计引擎：从有效交易事实的 `allocations` / `postings` 派生收支概览、分类、趋势、资产、账户、
/// 标签、商家、日历与同期对比。纯 Swift、无 UI / 持久化依赖，可独立单元测试。
///
/// 使用约定：
/// - `transactions` 应是投影层给出的“有效交易”（已通过结构审计）；引擎自身仍会排除
///   `deletedAt != nil` 的 tombstone。草稿、待解析 revision、非法交易不得传入（它们不是账务事实）。
/// - 每个方法都要求显式 `currency:`，只统计该币种自身的数据，绝不跨币种合计或折算。
/// - 所有区间均为左闭右开 `[start, end)`，按 `ReportingCalendar` 的报表时区与真实日/周/月/年边界处理
///   （不使用固定 86400 秒推算）；`start == end` 的空区间合法，结果为零/空。
/// - 金额全部为 `Int64` 最小货币单位，使用 `MoneyMath` 的溢出检查；任何百分比/条形图因子只在
///   结果类型中作为展示派生值出现，不回写账务。
/// - “有效”只看事实：收入/支出/退款/冲回/分账本人份额的金额统一从 `Allocation.direction` 与
///   `signedAmountMinor` 推导；转账本金、校准、分账结算、他人份额没有 allocation，因此不进入收支。
///   资产趋势与账户流向来自 `postings`（含转账、校准、分账内部账户），不依赖收支公式。
public struct StatisticsEngine: Sendable {
    /// 传入的原始交易列表（可能包含 tombstone；统计时会自动排除）。
    public let transactions: [TransactionAggregate]
    public let accounts: [Account]
    public let categories: [Category]
    public let tags: [Tag]
    public let counterparties: [Counterparty]
    public let calendar: ReportingCalendar

    /// 已排除 tombstone 的有效交易。
    private let activeTransactions: [TransactionAggregate]
    private let categoryByID: [UUID: Category]
    private let tagByID: [UUID: Tag]
    private let counterpartyByID: [UUID: Counterparty]

    public init(
        transactions: [TransactionAggregate],
        accounts: [Account] = [],
        categories: [Category] = [],
        tags: [Tag] = [],
        counterparties: [Counterparty] = [],
        calendar: ReportingCalendar
    ) {
        self.transactions = transactions
        self.accounts = accounts
        self.categories = categories
        self.tags = tags
        self.counterparties = counterparties
        self.calendar = calendar
        self.activeTransactions = transactions.filter { $0.deletedAt == nil }
        self.categoryByID = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.tagByID = Dictionary(tags.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.counterpartyByID = Dictionary(counterparties.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: - 1. 收支概览

    /// 区间内所选币种的收支概览（七项金额，负值如实）。
    ///
    /// - 总收入 = 正 income allocation 合计；收入冲回 = 负 income allocation 绝对值合计；净收入 = 总收入 − 收入冲回。
    /// - 总支出 = 正 expense allocation 合计；退款 = 负 expense allocation 绝对值合计；净支出 = 总支出 − 退款。退款大于支出时净支出为负。
    /// - 结余 = 净收入 − 净支出。
    /// - 金额只来自 allocation：转账、校准、分账结算、他人份额不计入；手续费计入支出；分账只计本人份额。
    public func overview(range: DateRange, currency: String) throws -> CashFlowOverview {
        let currencyCode = try normalizedCurrency(currency)
        let range = try validatedRange(range)
        var accumulator = StatisticsCashFlowAccumulator()
        for transaction in activeTransactions where range.contains(transaction.occurredAt) {
            for allocation in transaction.allocations where matchesCurrency(allocation.currencyCode, currencyCode) {
                try accumulator.add(allocation, transactionID: transaction.logicalID)
            }
        }
        return try accumulator.overview(range: range, currencyCode: currencyCode)
    }

    // MARK: - 2. 分类统计

    /// 一级分类汇总（含二级子级、不重复计入），按 `direction` 的净额/毛额/冲减/占比。
    ///
    /// - 只纳区间内该币种、该方向确实有 allocation 的分类；未出现分配的分类不出行。
    /// - 一级行的金额与笔数 = 直接记在一级分类上的分配 + 全部二级子行；子行只含自身分配，因此不会重复计入总计。
    /// - `share` 为占同方向本期净额（`totalNetMinor`）的比例；负净额、`totalNetMinor <= 0` 时一律 nil，不除零。
    ///   负净额行仍带 `netMinor < 0` 与 `signedBarFraction`（[-1, 1]），供带符号条形图/列表使用，不得画饼图。
    /// - 找不到对应 `Category` 的分配不会被丢弃：以名称“未知分类”、`sortOrder = Int.max` 的合成行出现，保证与概览金额对账。
    /// - 排序：一级按净额降序（同额按毛额降序、`sortOrder`、名称、ID）；二级在同父级内同理。
    public func categoryBreakdown(range: DateRange, currency: String, direction: CategoryDirection) throws -> CategoryBreakdown {
        let currencyCode = try normalizedCurrency(currency)
        let range = try validatedRange(range)

        var perCategory: [UUID: StatisticsCashFlowAccumulator] = [:]
        var total = StatisticsCashFlowAccumulator()

        for transaction in activeTransactions where range.contains(transaction.occurredAt) {
            for allocation in transaction.allocations
            where allocation.direction == direction && matchesCurrency(allocation.currencyCode, currencyCode) {
                try total.add(allocation, transactionID: transaction.logicalID)
                var accumulator = perCategory[allocation.categoryID] ?? StatisticsCashFlowAccumulator()
                try accumulator.add(allocation, transactionID: transaction.logicalID)
                perCategory[allocation.categoryID] = accumulator
            }
        }

        let totalGross: Int64
        let totalOffset: Int64
        let totalAllocationCount: Int
        switch direction {
        case .income:
            totalGross = total.grossIncome
            totalOffset = total.incomeReversal
            totalAllocationCount = total.incomeAllocationCount
        case .expense:
            totalGross = total.grossExpense
            totalOffset = total.refund
            totalAllocationCount = total.expenseAllocationCount
        }
        let totalNet = totalGross - totalOffset

        // 仅把“父分类存在、同方向、且父级自身为一级”的分配归入二级；其余作为一级行，避免孤儿/异常层级丢金额。
        var childrenByParent: [UUID: [UUID]] = [:]
        var topLevelIDs: [UUID] = []
        for categoryID in perCategory.keys {
            let category = categoryByID[categoryID]
            if let parentID = category?.parentID,
               let parent = categoryByID[parentID],
               parent.parentID == nil,
               parent.direction == direction,
               category?.direction == direction {
                childrenByParent[parentID, default: []].append(categoryID)
            } else {
                topLevelIDs.append(categoryID)
            }
        }
        for parentID in childrenByParent.keys where perCategory[parentID] == nil {
            topLevelIDs.append(parentID)
        }

        func makeCore(_ categoryID: UUID, _ accumulator: StatisticsCashFlowAccumulator) -> StatisticsCategoryCore {
            let category = categoryByID[categoryID]
            let gross: Int64
            let offset: Int64
            let allocationCount: Int
            switch direction {
            case .income:
                gross = accumulator.grossIncome
                offset = accumulator.incomeReversal
                allocationCount = accumulator.incomeAllocationCount
            case .expense:
                gross = accumulator.grossExpense
                offset = accumulator.refund
                allocationCount = accumulator.expenseAllocationCount
            }
            return StatisticsCategoryCore(
                categoryID: categoryID,
                name: category?.name ?? "未知分类",
                sortOrder: category?.sortOrder ?? Int.max,
                isArchived: category?.archived ?? false,
                gross: gross,
                offset: offset,
                net: gross - offset,
                allocationCount: allocationCount,
                transactionCount: accumulator.transactionIDs.count
            )
        }

        func makeRow(
            _ core: StatisticsCategoryCore,
            parentID: UUID?,
            siblingMaxAbs: Int64,
            children: [CategoryStatistic]
        ) -> CategoryStatistic {
            let share: Decimal?
            if totalNet > 0 && core.net >= 0 {
                share = Decimal(core.net) / Decimal(totalNet)
            } else {
                share = nil
            }
            let bar: Double?
            if siblingMaxAbs > 0 {
                bar = Double(core.net) / Double(siblingMaxAbs)
            } else {
                bar = nil
            }
            return CategoryStatistic(
                categoryID: core.categoryID,
                name: core.name,
                direction: direction,
                parentID: parentID,
                isArchived: core.isArchived,
                sortOrder: core.sortOrder,
                grossMinor: core.gross,
                offsetMinor: core.offset,
                netMinor: core.net,
                share: share,
                signedBarFraction: bar,
                allocationCount: core.allocationCount,
                transactionCount: core.transactionCount,
                children: children
            )
        }

        func sortRows(_ lhs: CategoryStatistic, _ rhs: CategoryStatistic) -> Bool {
            if lhs.netMinor != rhs.netMinor { return lhs.netMinor > rhs.netMinor }
            if lhs.grossMinor != rhs.grossMinor { return lhs.grossMinor > rhs.grossMinor }
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            return lhs.categoryID.uuidString < rhs.categoryID.uuidString
        }

        // 先算一级 core（合并全部子级累加器），同时准备子级 core，再统一计算占比/条形图归一。
        var bundles: [(core: StatisticsCategoryCore, children: [StatisticsCategoryCore])] = []
        bundles.reserveCapacity(topLevelIDs.count)
        for topID in topLevelIDs {
            var parentAccumulator = perCategory[topID] ?? StatisticsCashFlowAccumulator()
            var childCores: [StatisticsCategoryCore] = []
            for childID in childrenByParent[topID] ?? [] {
                let childAccumulator = perCategory[childID] ?? StatisticsCashFlowAccumulator()
                try parentAccumulator.merge(childAccumulator)
                childCores.append(makeCore(childID, childAccumulator))
            }
            bundles.append((core: makeCore(topID, parentAccumulator), children: childCores))
        }

        var pendingRows: [(core: StatisticsCategoryCore, children: [CategoryStatistic])] = []
        pendingRows.reserveCapacity(bundles.count)
        for bundle in bundles {
            let childMaxAbs = try bundle.children.map { try absoluteMinor($0.net) }.max() ?? 0
            let childRows = bundle.children
                .map { makeRow($0, parentID: bundle.core.categoryID, siblingMaxAbs: childMaxAbs, children: []) }
                .sorted(by: sortRows)
            pendingRows.append((core: bundle.core, children: childRows))
        }

        let topMaxAbs = try pendingRows.map { try absoluteMinor($0.core.net) }.max() ?? 0
        let rows = pendingRows
            .map { makeRow($0.core, parentID: nil, siblingMaxAbs: topMaxAbs, children: $0.children) }
            .sorted(by: sortRows)

        let hasNegativeNet = rows.contains { row in
            row.netMinor < 0 || row.children.contains { $0.netMinor < 0 }
        }

        return CategoryBreakdown(
            currencyCode: currencyCode,
            range: range,
            direction: direction,
            rows: rows,
            totalGrossMinor: totalGross,
            totalOffsetMinor: totalOffset,
            totalNetMinor: totalNet,
            maxAbsoluteNetMinor: topMaxAbs,
            hasNegativeNet: hasNegativeNet,
            transactionCount: total.transactionIDs.count,
            allocationCount: totalAllocationCount
        )
    }

    // MARK: - 3. 收支趋势

    /// 按报表日历真实日/周/月/年边界分桶的收支趋势。
    ///
    /// - 桶由 `ReportingCalendar.buckets` 生成：首尾桶按请求区间裁剪，桶间连续且不重叠；不按固定 86400 秒推算（DST 安全）。
    /// - 每个桶的金额口径与 `overview` 相同；`overview` 为整个请求区间合计，等于各桶逐项相加。
    /// - 空区间返回空桶（`buckets == []`）与零概览。
    public func cashFlowTrend(range: DateRange, currency: String, unit: DateBucketUnit) throws -> CashFlowTrend {
        let currencyCode = try normalizedCurrency(currency)
        let range = try validatedRange(range)

        let bucketRanges: [DateRange]
        if range.start == range.end {
            bucketRanges = []
        } else {
            bucketRanges = try calendar.buckets(in: range, unit: unit)
        }

        var accumulators = Array(repeating: StatisticsCashFlowAccumulator(), count: bucketRanges.count)
        var total = StatisticsCashFlowAccumulator()

        for transaction in activeTransactions where range.contains(transaction.occurredAt) {
            let allocations = transaction.allocations.filter { matchesCurrency($0.currencyCode, currencyCode) }
            guard !allocations.isEmpty else { continue }
            guard let index = bucketIndex(for: transaction.occurredAt, in: bucketRanges) else { continue }
            for allocation in allocations {
                try accumulators[index].add(allocation, transactionID: transaction.logicalID)
                try total.add(allocation, transactionID: transaction.logicalID)
            }
        }

        var buckets: [CashFlowTrendBucket] = []
        buckets.reserveCapacity(bucketRanges.count)
        for (index, bucketRange) in bucketRanges.enumerated() {
            let bucketOverview = try accumulators[index].overview(range: bucketRange, currencyCode: currencyCode)
            buckets.append(CashFlowTrendBucket(range: bucketRange, overview: bucketOverview))
        }

        return CashFlowTrend(
            currencyCode: currencyCode,
            range: range,
            unit: unit,
            overview: try total.overview(range: range, currencyCode: currencyCode),
            buckets: buckets
        )
    }

    // MARK: - 4. 资产趋势

    /// 区间起点期初余额 + 各桶终点的资产 / 负债 / 净资产。
    ///
    /// - 期初（`opening`）：`BalanceEngine.openingBalance(at: range.start)`——账户期初余额在 `openingDate <= start`
    ///   时计入，postings 只计严格早于 `range.start` 的部分。`opening.asOf == range.start`。
    /// - 桶终点（`points[i]`）：`BalanceEngine.balance(at: bucket.end, includeAtDate: false)`——`openingDate < bucket.end`
    ///   且 `occurredAt < bucket.end` 的期初余额与 postings。因此第 i 桶期间发生的资金变动正好是半开区间
    ///   `[bucket.start, bucket.end)`；恰好落在桶终点/下一桶起点的交易属于下一桶。
    /// - 含转账、余额校准、分账内部应收/应付账户、隐藏/归档账户及期初余额；按账户符号拆资产（≥0）与负债（<0，取绝对值）。
    /// - 只使用所选币种的账户（`account.currencyCode`），不同币种完全独立。空区间只有期初、无桶。
    public func assetTrend(range: DateRange, currency: String, unit: DateBucketUnit) throws -> AssetTrend {
        let currencyCode = try normalizedCurrency(currency)
        let range = try validatedRange(range)

        let currencyAccounts = accounts.filter { matchesCurrency($0.currencyCode, currencyCode) }
        let bucketRanges: [DateRange]
        if range.start == range.end {
            bucketRanges = []
        } else {
            bucketRanges = try calendar.buckets(in: range, unit: unit)
        }

        // 期初逐账户直接使用 BalanceEngine.openingBalance（`openingDate <= start` 的期初余额 + 严格早于 start 的 postings）。
        var balances: [Int64] = []
        balances.reserveCapacity(currencyAccounts.count)
        var indexByAccountID: [UUID: Int] = [:]
        indexByAccountID.reserveCapacity(currencyAccounts.count)
        for (index, account) in currencyAccounts.enumerated() {
            indexByAccountID[account.id] = index
            balances.append(try BalanceEngine.openingBalance(for: account, transactions: activeTransactions, at: range.start))
        }

        // 之后按时间顺序一次推进：区间内 postings（半开 [start, end)）+ 区间内新开户账户的期初余额生效。
        // 对每个桶终点只累计 `date < bucket.end` 的事件，与 BalanceEngine.balance(at: bucket.end, includeAtDate: false)
        // （`openingDate < bucket.end` 且 `occurredAt < bucket.end`）逐账户等价，但避免对每个桶重复全量扫描交易。
        var events: [(date: Date, accountIndex: Int, delta: Int64)] = []
        if !currencyAccounts.isEmpty {
            for transaction in activeTransactions where range.contains(transaction.occurredAt) {
                for posting in transaction.postings {
                    guard let index = indexByAccountID[posting.accountID] else { continue }
                    events.append((date: transaction.occurredAt, accountIndex: index, delta: posting.signedAmountMinor))
                }
            }
            for (index, account) in currencyAccounts.enumerated()
            where range.start < account.openingDate && account.openingDate < range.end && account.initialBalanceMinor != 0 {
                events.append((date: account.openingDate, accountIndex: index, delta: account.initialBalanceMinor))
            }
            events.sort { $0.date < $1.date }
        }

        func snapshot(asOf: Date) throws -> AssetSnapshot {
            var asset: Int64 = 0
            var liability: Int64 = 0
            for value in balances {
                if value >= 0 {
                    asset = try MoneyMath.add(asset, value)
                } else {
                    liability = try MoneyMath.add(liability, try MoneyMath.negate(value))
                }
            }
            // 资产与负债都非负且已各自 checked 相加，差值必在 Int64 范围内。
            return AssetSnapshot(
                currencyCode: currencyCode,
                asOf: asOf,
                assetMinor: asset,
                liabilityMinor: liability,
                netMinor: asset - liability,
                accountCount: currencyAccounts.count
            )
        }

        let opening = try snapshot(asOf: range.start)

        var points: [AssetTrendPoint] = []
        points.reserveCapacity(bucketRanges.count)
        var eventIndex = 0
        for bucket in bucketRanges {
            while eventIndex < events.count && events[eventIndex].date < bucket.end {
                let event = events[eventIndex]
                balances[event.accountIndex] = try MoneyMath.add(balances[event.accountIndex], event.delta)
                eventIndex += 1
            }
            points.append(AssetTrendPoint(range: bucket, snapshot: try snapshot(asOf: bucket.end)))
        }

        return AssetTrend(
            currencyCode: currencyCode,
            range: range,
            unit: unit,
            opening: opening,
            points: points
        )
    }

    // MARK: - 5. 账户统计

    /// 所选币种各账户在区间内的期初、流入、流出、净变动、期末、交易数与资金腿拆分。
    ///
    /// - 覆盖 `accounts` 中输入的全部同币种账户（含隐藏、归档与系统分账账户）；无活动的账户也以零值出现。
    /// - 期末 = 期初 + 流入 − 流出；期初由 `BalanceEngine.openingBalance(at: range.start)` 得出；
    ///   区间内新开户（`range.start < openingDate < range.end`）的期初余额以 `openingBalance` 资金腿计入流入/流出，
    ///   保证与 `BalanceEngine` 在 `range.end` 前一刻的余额一致。
    /// - 流入/流出包含所有 postings（转账两端、校准、分账内部往来与结算），**不是**收入/支出；
    ///   收入、支出、退款、冲回、转账本金、校准、分账往来各自拆在 `flows` 中，并可由 `transferInflowMinor` 等便捷属性读取。
    /// - 转账手续费：按 `TransferDetails.fee` 从手续费账户（可能与本金合并为同一条 posting）拆出，归入 `expense` 流出；
    ///   转账本金归入 `transfer`。我先付的分账付款账户流出拆为本人份额（`expense`）与代垫他人份额（`sharedInternal`）；
    ///   别人先付的应付账户变动、全部结算腿归入 `sharedInternal`。
    public func accountStatistics(range: DateRange, currency: String) throws -> AccountStatisticsReport {
        let currencyCode = try normalizedCurrency(currency)
        let range = try validatedRange(range)

        let currencyAccounts = accounts
            .filter { matchesCurrency($0.currencyCode, currencyCode) }
            .sorted(by: accountSort)

        var indexByID: [UUID: Int] = [:]
        indexByID.reserveCapacity(currencyAccounts.count)
        for (index, account) in currencyAccounts.enumerated() {
            indexByID[account.id] = index
        }

        var flowAccumulators = Array(repeating: [AccountFlowKind: StatisticsFlowAccumulator](), count: currencyAccounts.count)
        var accountTransactionIDs = Array(repeating: Set<UUID>(), count: currencyAccounts.count)
        var reportTransactionIDs = Set<UUID>()

        for transaction in activeTransactions where range.contains(transaction.occurredAt) {
            var touchedAccount = false
            for posting in transaction.postings {
                guard let index = indexByID[posting.accountID] else { continue }
                touchedAccount = true
                accountTransactionIDs[index].insert(transaction.logicalID)
                let parts = try accountFlowParts(for: posting, in: transaction)
                for part in parts {
                    var accumulator = flowAccumulators[index][part.kind] ?? StatisticsFlowAccumulator()
                    try accumulator.add(amount: part.amount, transactionID: transaction.logicalID)
                    flowAccumulators[index][part.kind] = accumulator
                }
            }
            if touchedAccount || transaction.allocations.contains(where: { matchesCurrency($0.currencyCode, currencyCode) }) {
                reportTransactionIDs.insert(transaction.logicalID)
            }
        }

        var rows: [AccountStatistic] = []
        rows.reserveCapacity(currencyAccounts.count)
        var totalOpening: Int64 = 0
        var totalInflow: Int64 = 0
        var totalOutflow: Int64 = 0
        var totalNetChange: Int64 = 0
        var totalClosing: Int64 = 0

        for (index, account) in currencyAccounts.enumerated() {
            let opening = try BalanceEngine.openingBalance(for: account, transactions: activeTransactions, at: range.start)

            // 区间内新开户：期初余额在区间内生效，作为资金腿“期初余额生效”计入，保证期初 + 净变动 = 期末。
            if range.start < account.openingDate && account.openingDate < range.end && account.initialBalanceMinor != 0 {
                var accumulator = flowAccumulators[index][.openingBalance] ?? StatisticsFlowAccumulator()
                try accumulator.add(amount: account.initialBalanceMinor, transactionID: nil)
                flowAccumulators[index][.openingBalance] = accumulator
            }

            var inflow: Int64 = 0
            var outflow: Int64 = 0
            var flows: [AccountFlowLine] = []
            for kind in AccountFlowKind.allCases {
                guard let accumulator = flowAccumulators[index][kind] else { continue }
                if accumulator.inflow == 0 && accumulator.outflow == 0 && accumulator.transactionIDs.isEmpty { continue }
                let net = accumulator.inflow - accumulator.outflow
                flows.append(AccountFlowLine(
                    kind: kind,
                    inflowMinor: accumulator.inflow,
                    outflowMinor: accumulator.outflow,
                    transactionCount: accumulator.transactionIDs.count,
                    netMinor: net
                ))
                inflow = try MoneyMath.add(inflow, accumulator.inflow)
                outflow = try MoneyMath.add(outflow, accumulator.outflow)
            }
            let netChange = inflow - outflow
            let closing = try MoneyMath.add(opening, netChange)

            rows.append(AccountStatistic(
                accountID: account.id,
                name: account.name,
                currencyCode: currencyCode,
                openingBalanceMinor: opening,
                inflowMinor: inflow,
                outflowMinor: outflow,
                netChangeMinor: netChange,
                closingBalanceMinor: closing,
                transactionCount: accountTransactionIDs[index].count,
                isSystem: account.isSystem,
                systemKind: account.systemKind,
                isArchived: account.isArchived,
                isHidden: account.isHidden,
                sortOrder: account.sortOrder,
                flows: flows
            ))

            totalOpening = try MoneyMath.add(totalOpening, opening)
            totalInflow = try MoneyMath.add(totalInflow, inflow)
            totalOutflow = try MoneyMath.add(totalOutflow, outflow)
            totalNetChange = try MoneyMath.add(totalNetChange, netChange)
            totalClosing = try MoneyMath.add(totalClosing, closing)
        }

        return AccountStatisticsReport(
            currencyCode: currencyCode,
            range: range,
            accounts: rows,
            totalOpeningNetMinor: totalOpening,
            totalInflowMinor: totalInflow,
            totalOutflowMinor: totalOutflow,
            totalNetChangeMinor: totalNetChange,
            totalClosingNetMinor: totalClosing,
            transactionCount: reportTransactionIDs.count
        )
    }

    // MARK: - 6. 标签统计（非互斥）

    /// 各标签的净收支与数量。标签**非互斥**：一笔交易带多个标签时，其全部该币种分配分别计入每个标签。
    ///
    /// - 只统计有 allocation 的交易（转账/校准/结算没有 allocation，即使带标签也不进入标签统计）。
    /// - `transactionCount` 为新消费/新收入笔数（不含退款/冲回）；退款/冲回只抵扣金额并计入 `refundTransactionCount`
    ///   与 `allTransactionCount`。
    /// - `overview` 为区间总体收支（用于对照）；`sumOfTag*` 是各标签行直接相加，可能超过总体。
    ///   `transactionsWithMultipleTagsCount > 0`（`hasOverlappingTags`）说明确实存在重复计入，UI 必须展示
    ///   `nonExclusiveDisclaimer`，不能把标签金额直接相加当总计，也不得使用可求和的饼图。
    /// - 排序：按净支出降序、净收入降序、名称、ID；未匹配到 `Tag` 的 ID 以“未知标签”行出现。
    public func tagStatistics(range: DateRange, currency: String) throws -> TagStatisticsReport {
        let currencyCode = try normalizedCurrency(currency)
        let range = try validatedRange(range)

        var perTag: [UUID: StatisticsCashFlowAccumulator] = [:]
        var total = StatisticsCashFlowAccumulator()
        var multipleTagTransactionIDs = Set<UUID>()

        for transaction in activeTransactions where range.contains(transaction.occurredAt) {
            let allocations = transaction.allocations.filter { matchesCurrency($0.currencyCode, currencyCode) }
            guard !allocations.isEmpty else { continue }

            var seenTags = Set<UUID>()
            var orderedTagIDs: [UUID] = []
            for tagID in transaction.tagIDs where seenTags.insert(tagID).inserted {
                orderedTagIDs.append(tagID)
            }
            if orderedTagIDs.count >= 2 {
                multipleTagTransactionIDs.insert(transaction.logicalID)
            }

            for allocation in allocations {
                try total.add(allocation, transactionID: transaction.logicalID)
            }
            for tagID in orderedTagIDs {
                var accumulator = perTag[tagID] ?? StatisticsCashFlowAccumulator()
                for allocation in allocations {
                    try accumulator.add(allocation, transactionID: transaction.logicalID)
                }
                perTag[tagID] = accumulator
            }
        }

        var rows: [TagStatistic] = []
        rows.reserveCapacity(perTag.count)
        var sumNetExpense: Int64 = 0
        var sumNetIncome: Int64 = 0
        var sumGrossExpense: Int64 = 0

        for (tagID, accumulator) in perTag {
            let netIncome = try MoneyMath.subtract(accumulator.grossIncome, accumulator.incomeReversal)
            let netExpense = try MoneyMath.subtract(accumulator.grossExpense, accumulator.refund)
            let net = try MoneyMath.subtract(netIncome, netExpense)
            let positiveIDs = accumulator.positiveExpenseTransactionIDs.union(accumulator.positiveIncomeTransactionIDs)
            let tag = tagByID[tagID]
            rows.append(TagStatistic(
                tagID: tagID,
                name: tag?.name ?? "未知标签",
                colorHex: tag?.colorHex,
                isArchived: tag?.archived ?? false,
                grossIncomeMinor: accumulator.grossIncome,
                incomeReversalMinor: accumulator.incomeReversal,
                netIncomeMinor: netIncome,
                grossExpenseMinor: accumulator.grossExpense,
                refundMinor: accumulator.refund,
                netExpenseMinor: netExpense,
                netMinor: net,
                transactionCount: positiveIDs.count,
                expenseTransactionCount: accumulator.positiveExpenseTransactionIDs.count,
                incomeTransactionCount: accumulator.positiveIncomeTransactionIDs.count,
                refundTransactionCount: accumulator.refundTransactionIDs.count,
                allTransactionCount: accumulator.transactionIDs.count,
                allocationCount: accumulator.incomeAllocationCount + accumulator.expenseAllocationCount
            ))
            sumNetExpense = try MoneyMath.add(sumNetExpense, netExpense)
            sumNetIncome = try MoneyMath.add(sumNetIncome, netIncome)
            sumGrossExpense = try MoneyMath.add(sumGrossExpense, accumulator.grossExpense)
        }

        rows.sort(by: tagSort)

        return TagStatisticsReport(
            currencyCode: currencyCode,
            range: range,
            tags: rows,
            overview: try total.overview(range: range, currencyCode: currencyCode),
            sumOfTagNetExpenseMinor: sumNetExpense,
            sumOfTagNetIncomeMinor: sumNetIncome,
            sumOfTagGrossExpenseMinor: sumGrossExpense,
            transactionsWithMultipleTagsCount: multipleTagTransactionIDs.count,
            hasOverlappingTags: !multipleTagTransactionIDs.isEmpty
        )
    }

    // MARK: - 7. 商家统计

    /// 按交易对象（商家）汇总的净支出/净收入、交易数与未指定项。
    ///
    /// - 以每笔交易的 `counterpartyID` 分组（退款按退款交易自身保存的原商家快照）；`counterpartyID == nil`
    ///   统一归入“未指定”行（`counterpartyID == nil`、`isUnspecified == true`、名称为“未指定”），并排在最后。
    /// - 退款/冲回抵扣金额，但**不计入**新消费/新收入笔数：`transactionCount` 只数正向金额交易，
    ///   退款/冲回只在 `refundTransactionCount` 与 `allTransactionCount` 中体现。纯退款商家依然成行（笔数为 0、金额为负）。
    /// - 同时有支出与收入的商家分别给出 `grossExpenseMinor`/`netExpenseMinor` 与 `grossIncomeMinor`/`netIncomeMinor`。
    /// - 排序：已指定商家按净支出降序、净收入降序、名称、ID；“未指定”固定排最后。
    public func merchantStatistics(range: DateRange, currency: String) throws -> MerchantStatisticsReport {
        let currencyCode = try normalizedCurrency(currency)
        let range = try validatedRange(range)

        var specified: [UUID: StatisticsCashFlowAccumulator] = [:]
        var unspecified: StatisticsCashFlowAccumulator?
        var total = StatisticsCashFlowAccumulator()

        for transaction in activeTransactions where range.contains(transaction.occurredAt) {
            let allocations = transaction.allocations.filter { matchesCurrency($0.currencyCode, currencyCode) }
            guard !allocations.isEmpty else { continue }

            for allocation in allocations {
                try total.add(allocation, transactionID: transaction.logicalID)
            }

            if let counterpartyID = transaction.counterpartyID {
                var accumulator = specified[counterpartyID] ?? StatisticsCashFlowAccumulator()
                for allocation in allocations {
                    try accumulator.add(allocation, transactionID: transaction.logicalID)
                }
                specified[counterpartyID] = accumulator
            } else {
                var accumulator = unspecified ?? StatisticsCashFlowAccumulator()
                for allocation in allocations {
                    try accumulator.add(allocation, transactionID: transaction.logicalID)
                }
                unspecified = accumulator
            }
        }

        var rows: [MerchantStatistic] = []
        rows.reserveCapacity(specified.count + 1)
        for (counterpartyID, accumulator) in specified {
            let counterparty = counterpartyByID[counterpartyID]
            rows.append(try makeMerchantStatistic(
                counterpartyID: counterpartyID,
                name: counterparty?.name ?? "未知商家",
                kind: counterparty?.kind,
                isUnspecified: false,
                accumulator: accumulator
            ))
        }
        rows.sort(by: merchantSort)

        var unspecifiedRow: MerchantStatistic?
        if let unspecified {
            let row = try makeMerchantStatistic(
                counterpartyID: nil,
                name: "未指定",
                kind: nil,
                isUnspecified: true,
                accumulator: unspecified
            )
            unspecifiedRow = row
            rows.append(row)
        }

        return MerchantStatisticsReport(
            currencyCode: currencyCode,
            range: range,
            merchants: rows,
            unspecifiedMerchant: unspecifiedRow,
            overview: try total.overview(range: range, currencyCode: currencyCode)
        )
    }

    // MARK: - 8. 日历账单

    /// 按报表时区本地日展示每日净收入/净支出，并单独计数转账、余额校准与分账结算。
    ///
    /// - `days` 覆盖请求区间内每一个本地日（无交易的日子也返回零值，方便日历网格直接按 `dayKey` 取值）。
    ///   每天的 `range` 是该本地日与请求区间的交集（半开）；`days[i].overview` 只统计交集内的交易，各天之和等于 `overview`。
    /// - 每日的日边界用 `Calendar.date(byAdding: .day)` 按真实本地日历推进，DST 的 23/25 小时日不会错位。
    /// - 转账/校准/分账结算不进入收支金额；`transferCount`、`adjustmentCount`、`sharedSettlementCount` 单独计数；
    ///   `transactionCount` 为当日该币种涉及的全部交易数（含这些非收支类型）。跨币种转账会在两个币种各自的日历日计数。
    /// - 若请求区间起点落在某本地日中间，首日以 `range.start` 为起点裁剪，且该日 `date` 仍为本地日零点。
    public func calendarDays(range: DateRange, currency: String) throws -> CalendarDaysReport {
        let currencyCode = try normalizedCurrency(currency)
        let range = try validatedRange(range)

        let timeCalendar = calendar.calendar

        var dayDates: [Date] = []
        var dayRanges: [DateRange] = []
        if range.start < range.end {
            var cursor = timeCalendar.startOfDay(for: range.start)
            while cursor < range.end {
                guard let next = timeCalendar.date(byAdding: .day, value: 1, to: cursor), next > cursor else {
                    throw StatisticsError.dateComputationFailed
                }
                let lower = max(cursor, range.start)
                let upper = min(next, range.end)
                if lower < upper {
                    dayDates.append(cursor)
                    dayRanges.append(DateRange(start: lower, end: upper))
                }
                cursor = next
            }
        }

        var accumulators = Array(repeating: StatisticsCashFlowAccumulator(), count: dayRanges.count)
        var total = StatisticsCashFlowAccumulator()
        var transactionCounts = Array(repeating: 0, count: dayRanges.count)
        var transferCounts = Array(repeating: 0, count: dayRanges.count)
        var adjustmentCounts = Array(repeating: 0, count: dayRanges.count)
        var settlementCounts = Array(repeating: 0, count: dayRanges.count)

        for transaction in activeTransactions where range.contains(transaction.occurredAt) {
            let allocations = transaction.allocations.filter { matchesCurrency($0.currencyCode, currencyCode) }
            let involvesCurrency = !allocations.isEmpty
                || transaction.postings.contains { matchesCurrency($0.currencyCode, currencyCode) }
            guard involvesCurrency else { continue }
            guard let index = bucketIndex(for: transaction.occurredAt, in: dayRanges) else { continue }

            transactionCounts[index] += 1
            switch transaction.kind {
            case .transfer: transferCounts[index] += 1
            case .adjustment: adjustmentCounts[index] += 1
            case .sharedSettlement: settlementCounts[index] += 1
            default: break
            }

            for allocation in allocations {
                try accumulators[index].add(allocation, transactionID: transaction.logicalID)
                try total.add(allocation, transactionID: transaction.logicalID)
            }
        }

        var days: [CalendarDayStatistic] = []
        days.reserveCapacity(dayRanges.count)
        for index in dayRanges.indices {
            let dayRange = dayRanges[index]
            let overview = try accumulators[index].overview(range: dayRange, currencyCode: currencyCode)
            days.append(CalendarDayStatistic(
                date: dayDates[index],
                dayKey: calendar.dayKey(for: dayDates[index]),
                range: dayRange,
                overview: overview,
                transactionCount: transactionCounts[index],
                transferCount: transferCounts[index],
                adjustmentCount: adjustmentCounts[index],
                sharedSettlementCount: settlementCounts[index]
            ))
        }

        return CalendarDaysReport(
            currencyCode: currencyCode,
            range: range,
            days: days,
            overview: try total.overview(range: range, currencyCode: currencyCode)
        )
    }

    // MARK: - 9. 同期对比

    /// 当前月 vs 上月 / 当前年 vs 上一年，可选完整周期或截至相同进度。
    ///
    /// - `now` 所在自然月/自然年（报表时区）为“当前”；`full` 的当前区间为完整自然月/年（`[本期起点, 下期起点)`），
    ///   上期为上一个完整自然月/年（`[上期起点, 本期起点)`）；未来日期没有有效交易，因此不会多算。
    /// - `sameProgress` 的当前区间为 `[本期起点, now)`；上期区间为 `[上期起点, 对齐时刻)`，
    ///   对齐时刻使用与 `now` 相同的报表时区本地时/分/秒/纳秒和同序号日；上月没有该日则取上月月末
    ///   （如 3 月 31 日 → 2 月 28/29 日同钟面时间）；年对比取上年同月同日并按目标月天数夹取（2 月 29 日 → 上年 2 月 28 日）。
    ///   区间终点排他：恰好等于 `now` 或上期对齐时刻的交易不计入对应区间。
    /// - 返回双方实际区间、双方完整 `CashFlowOverview` 与七项指标的 `changeRate`；上期金额为 0 时
    ///   `changeRate == nil`（`rateText == "不适用"`），绝不除零或给出无穷大。
    /// - `changeRate = (current − previous) / |previous|`（0.5 = +50%）；负的上期值以其绝对值作分母。
    public func periodComparison(
        kind: PeriodComparisonKind,
        progress: PeriodComparisonProgress,
        currency: String,
        now: Date
    ) throws -> PeriodComparison {
        let currencyCode = try normalizedCurrency(currency)
        let timeCalendar = calendar.calendar

        let currentStart: Date
        let currentFullEnd: Date
        switch kind {
        case .month:
            currentStart = calendar.startOfMonth(containing: now)
            guard let end = timeCalendar.date(byAdding: .month, value: 1, to: currentStart) else {
                throw StatisticsError.dateComputationFailed
            }
            currentFullEnd = end
        case .year:
            currentStart = calendar.startOfYear(containing: now)
            guard let end = timeCalendar.date(byAdding: .year, value: 1, to: currentStart) else {
                throw StatisticsError.dateComputationFailed
            }
            currentFullEnd = end
        }

        let previousStart: Date
        switch kind {
        case .month:
            guard let start = timeCalendar.date(byAdding: .month, value: -1, to: currentStart) else {
                throw StatisticsError.dateComputationFailed
            }
            previousStart = start
        case .year:
            guard let start = timeCalendar.date(byAdding: .year, value: -1, to: currentStart) else {
                throw StatisticsError.dateComputationFailed
            }
            previousStart = start
        }

        let currentRange: DateRange
        let previousRange: DateRange
        switch progress {
        case .full:
            currentRange = DateRange(start: currentStart, end: currentFullEnd)
            previousRange = DateRange(start: previousStart, end: currentStart)
        case .sameProgress:
            currentRange = DateRange(start: currentStart, end: max(currentStart, now))
            let alignedEnd = try alignedSameProgressEnd(kind: kind, now: now, previousStart: previousStart)
            previousRange = DateRange(start: previousStart, end: max(previousStart, alignedEnd))
        }

        let currentOverview = try overview(range: currentRange, currency: currencyCode)
        let previousOverview = try overview(range: previousRange, currency: currencyCode)

        let metrics = PeriodComparisonOverview(
            grossIncome: try comparisonMetric(current: currentOverview.grossIncomeMinor, previous: previousOverview.grossIncomeMinor),
            incomeReversal: try comparisonMetric(current: currentOverview.incomeReversalMinor, previous: previousOverview.incomeReversalMinor),
            netIncome: try comparisonMetric(current: currentOverview.netIncomeMinor, previous: previousOverview.netIncomeMinor),
            grossExpense: try comparisonMetric(current: currentOverview.grossExpenseMinor, previous: previousOverview.grossExpenseMinor),
            refund: try comparisonMetric(current: currentOverview.refundMinor, previous: previousOverview.refundMinor),
            netExpense: try comparisonMetric(current: currentOverview.netExpenseMinor, previous: previousOverview.netExpenseMinor),
            balance: try comparisonMetric(current: currentOverview.balanceMinor, previous: previousOverview.balanceMinor)
        )

        return PeriodComparison(
            kind: kind,
            progress: progress,
            currencyCode: currencyCode,
            now: now,
            currentRange: currentRange,
            previousRange: previousRange,
            current: currentOverview,
            previous: previousOverview,
            metrics: metrics
        )
    }

    // MARK: - Internal helpers

    private func normalizedCurrency(_ currency: String) throws -> String {
        let code = Self.normalizedCode(currency)
        guard !code.isEmpty, CurrencyCatalog.currency(for: code) != nil else {
            throw StatisticsError.invalidCurrency(currency)
        }
        return code
    }

    private static func normalizedCode(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    private func matchesCurrency(_ raw: String, _ normalized: String) -> Bool {
        Self.normalizedCode(raw) == normalized
    }

    /// 起点晚于终点才报错；起止相等视为合法空区间。
    private func validatedRange(_ range: DateRange) throws -> DateRange {
        guard range.start <= range.end else { throw StatisticsError.invalidRange }
        return range
    }

    private func absoluteMinor(_ value: Int64) throws -> Int64 {
        value >= 0 ? value : try MoneyMath.negate(value)
    }

    /// 在连续、不重叠且按起点升序的桶中定位时刻。`range.contains` 的同一套半开语义。
    private func bucketIndex(for date: Date, in buckets: [DateRange]) -> Int? {
        guard !buckets.isEmpty else { return nil }
        var low = 0
        var high = buckets.count - 1
        while low <= high {
            let mid = low + (high - low) / 2
            let bucket = buckets[mid]
            if date < bucket.start {
                high = mid - 1
            } else if date >= bucket.end {
                low = mid + 1
            } else {
                return mid
            }
        }
        return nil
    }

    private func accountSort(_ lhs: Account, _ rhs: Account) -> Bool {
        if lhs.isSystem != rhs.isSystem { return !lhs.isSystem }
        if lhs.isSystem {
            let leftKind = lhs.systemKind?.rawValue ?? ""
            let rightKind = rhs.systemKind?.rawValue ?? ""
            if leftKind != rightKind { return leftKind < rightKind }
        }
        if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
        if lhs.name != rhs.name { return lhs.name < rhs.name }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    private func tagSort(_ lhs: TagStatistic, _ rhs: TagStatistic) -> Bool {
        if lhs.netExpenseMinor != rhs.netExpenseMinor { return lhs.netExpenseMinor > rhs.netExpenseMinor }
        if lhs.netIncomeMinor != rhs.netIncomeMinor { return lhs.netIncomeMinor > rhs.netIncomeMinor }
        if lhs.name != rhs.name { return lhs.name < rhs.name }
        return lhs.tagID.uuidString < rhs.tagID.uuidString
    }

    private func merchantSort(_ lhs: MerchantStatistic, _ rhs: MerchantStatistic) -> Bool {
        if lhs.isUnspecified != rhs.isUnspecified { return !lhs.isUnspecified }
        if lhs.netExpenseMinor != rhs.netExpenseMinor { return lhs.netExpenseMinor > rhs.netExpenseMinor }
        if lhs.netIncomeMinor != rhs.netIncomeMinor { return lhs.netIncomeMinor > rhs.netIncomeMinor }
        if lhs.name != rhs.name { return lhs.name < rhs.name }
        return (lhs.counterpartyID?.uuidString ?? "") < (rhs.counterpartyID?.uuidString ?? "")
    }

    private func makeMerchantStatistic(
        counterpartyID: UUID?,
        name: String,
        kind: CounterpartyKind?,
        isUnspecified: Bool,
        accumulator: StatisticsCashFlowAccumulator
    ) throws -> MerchantStatistic {
        let netIncome = try MoneyMath.subtract(accumulator.grossIncome, accumulator.incomeReversal)
        let netExpense = try MoneyMath.subtract(accumulator.grossExpense, accumulator.refund)
        let net = try MoneyMath.subtract(netIncome, netExpense)
        let positiveIDs = accumulator.positiveExpenseTransactionIDs.union(accumulator.positiveIncomeTransactionIDs)
        return MerchantStatistic(
            counterpartyID: counterpartyID,
            name: name,
            kind: kind,
            isUnspecified: isUnspecified,
            grossIncomeMinor: accumulator.grossIncome,
            incomeReversalMinor: accumulator.incomeReversal,
            netIncomeMinor: netIncome,
            grossExpenseMinor: accumulator.grossExpense,
            refundMinor: accumulator.refund,
            netExpenseMinor: netExpense,
            netMinor: net,
            transactionCount: positiveIDs.count,
            expenseTransactionCount: accumulator.positiveExpenseTransactionIDs.count,
            incomeTransactionCount: accumulator.positiveIncomeTransactionIDs.count,
            refundTransactionCount: accumulator.refundTransactionIDs.count,
            allTransactionCount: accumulator.transactionIDs.count,
            allocationCount: accumulator.incomeAllocationCount + accumulator.expenseAllocationCount
        )
    }

    /// 把一条 posting 拆成账户资金腿分类。每条 posting 的拆分之和恒等于 `posting.signedAmountMinor`
    /// （手续费/本人份额与本金合并为一条 posting 时拆成多段），因此账户流入/流出不会漏掉任何资金腿。
    private func accountFlowParts(
        for posting: Posting,
        in transaction: TransactionAggregate
    ) throws -> [(kind: AccountFlowKind, amount: Int64)] {
        switch transaction.kind {
        case .income:
            return [(.income, posting.signedAmountMinor)]
        case .expense:
            return [(.expense, posting.signedAmountMinor)]
        case .adjustment:
            return [(.adjustment, posting.signedAmountMinor)]
        case .sharedSettlement:
            return [(.sharedInternal, posting.signedAmountMinor)]
        case .refund:
            let isExpenseRefund: Bool
            if let originalKind = transaction.refundDetails?.originalKind,
               originalKind == .expense || originalKind == .income {
                isExpenseRefund = originalKind == .expense
            } else if let negative = transaction.allocations.first(where: { $0.signedAmountMinor < 0 }) {
                isExpenseRefund = negative.direction == .expense
            } else {
                isExpenseRefund = posting.signedAmountMinor >= 0
            }
            return [(isExpenseRefund ? .expenseRefund : .incomeReversal, posting.signedAmountMinor)]
        case .transfer:
            return try transferFlowParts(for: posting, in: transaction)
        case .sharedExpense:
            return try sharedExpenseFlowParts(for: posting, in: transaction)
        }
    }

    /// 转账：本金按 `TransferDetails` 的源/目标金额拆为 `transfer`；手续费按 `TransferDetails.fee`
    /// （手续费账户）拆为 `expense`。校验器会把同一账户上的本金与手续费合并为一条 posting
    /// （如源账户 -505 = 本金 -500 + 手续费 -5），所以不能只看 `Posting.role` 或 posting 金额。
    /// 找不到 `transferDetails` 时退回：`role == .fee` 计手续费，其余按方向计转账。
    private func transferFlowParts(
        for posting: Posting,
        in transaction: TransactionAggregate
    ) throws -> [(kind: AccountFlowKind, amount: Int64)] {
        let amount = posting.signedAmountMinor
        guard let details = transaction.transferDetails else {
            return [(posting.role == .fee ? .expense : .transfer, amount)]
        }

        var parts: [(kind: AccountFlowKind, amount: Int64)] = []
        var accounted: Int64 = 0
        let fee = details.fee
        let isSource = posting.accountID == details.sourceAccountID
        let isTarget = posting.accountID == details.targetAccountID
        let isFeeAccount = fee?.accountID == posting.accountID

        if isSource {
            let principal = try MoneyMath.negate(details.sourceAmountMinor)
            parts.append((.transfer, principal))
            accounted = try MoneyMath.add(accounted, principal)
        } else if isTarget {
            let principal = details.targetAmountMinor
            parts.append((.transfer, principal))
            accounted = try MoneyMath.add(accounted, principal)
        }
        if isFeeAccount, let fee {
            let feePart = try MoneyMath.negate(fee.amountMinor)
            parts.append((.expense, feePart))
            accounted = try MoneyMath.add(accounted, feePart)
        }

        // details 未覆盖的剩余金额（异常/旧数据/额外 posting）按方向归入转账（role == .fee 时归入支出），保证不漏资金腿。
        let residual = try MoneyMath.subtract(amount, accounted)
        if residual != 0 {
            if !isSource && !isTarget && !isFeeAccount && posting.role == .fee {
                parts.append((.expense, residual))
            } else {
                parts.append((.transfer, residual))
            }
        }
        return parts.filter { $0.amount != 0 }
    }

    /// 个人分账：
    /// - 我先付：付款账户流出按 `ownMinor` 拆为本人支出（`expense`）+ 代垫他人份额（`sharedInternal`）；
    ///   应收账户等其它腿全部为 `sharedInternal`。
    /// - 别人先付：应付账户变动等全部腿为 `sharedInternal`（本人支出由 allocation 体现，不产生现金账户腿）。
    private func sharedExpenseFlowParts(
        for posting: Posting,
        in transaction: TransactionAggregate
    ) throws -> [(kind: AccountFlowKind, amount: Int64)] {
        let amount = posting.signedAmountMinor
        let details = transaction.sharedExpenseDetails
        let payerKind = details?.payerKind ?? inferredSharedPayerKind(for: transaction)
        guard payerKind == .iPaid else {
            return [(.sharedInternal, amount)]
        }

        let payerAccountID = details?.payerAccountID
            ?? transaction.postings.first(where: { $0.role == .account })?.accountID
        guard posting.accountID == payerAccountID, amount < 0 else {
            return [(.sharedInternal, amount)]
        }

        let ownMinor: Int64
        if let details {
            ownMinor = max(0, details.ownMinor)
        } else {
            ownMinor = try MoneyMath.sum(
                transaction.allocations
                    .filter { $0.direction == .expense && $0.signedAmountMinor > 0 }
                    .map(\.signedAmountMinor)
            )
        }

        let magnitude = try MoneyMath.negate(amount)
        let expensePart = min(magnitude, ownMinor)
        let sharedPart = magnitude - expensePart
        var parts: [(kind: AccountFlowKind, amount: Int64)] = []
        if expensePart > 0 {
            parts.append((.expense, try MoneyMath.negate(expensePart)))
        }
        if sharedPart > 0 {
            parts.append((.sharedInternal, try MoneyMath.negate(sharedPart)))
        }
        if parts.isEmpty {
            return [(.sharedInternal, amount)]
        }
        return parts
    }

    private func inferredSharedPayerKind(for transaction: TransactionAggregate) -> SharePayerKind {
        transaction.postings.contains(where: { $0.role == .payable }) ? .otherPaid : .iPaid
    }

    private func comparisonMetric(current: Int64, previous: Int64) throws -> PeriodComparisonMetric {
        let change = try MoneyMath.subtract(current, previous)
        let rate: Decimal?
        if previous == 0 {
            rate = nil
        } else {
            let denominator = previous >= 0 ? Decimal(previous) : -Decimal(previous)
            rate = Decimal(change) / denominator
        }
        return PeriodComparisonMetric(
            currentMinor: current,
            previousMinor: previous,
            changeMinor: change,
            changeRate: rate
        )
    }

    /// 计算上期“相同进度”的排他终点：报表时区本地日期（同序号日，月对比不存在取月末；年对比同月日闰日夹取）
    /// 与本地钟面时间（时/分/秒/纳秒）均与 `now` 对齐。DST 跳变导致目标钟面时间不存在时，`Calendar.date(from:)`
    /// 会顺延到下一个有效时刻；若返回 nil 则以目标日零点为基准查找下一个匹配时刻兜底。
    private func alignedSameProgressEnd(
        kind: PeriodComparisonKind,
        now: Date,
        previousStart: Date
    ) throws -> Date {
        let timeCalendar = calendar.calendar
        let nowComponents = timeCalendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second, .nanosecond],
            from: now
        )
        let previousStartComponents = timeCalendar.dateComponents([.year, .month], from: previousStart)
        guard let previousYear = previousStartComponents.year,
              let previousMonth = previousStartComponents.month,
              let nowDay = nowComponents.day else {
            throw StatisticsError.dateComputationFailed
        }

        let targetMonth: Int
        let targetDay: Int
        switch kind {
        case .month:
            guard let dayRange = timeCalendar.range(of: .day, in: .month, for: previousStart) else {
                throw StatisticsError.dateComputationFailed
            }
            targetMonth = previousMonth
            targetDay = min(nowDay, dayRange.count)
        case .year:
            guard let nowMonth = nowComponents.month,
                  let firstOfTargetMonth = timeCalendar.date(from: DateComponents(year: previousYear, month: nowMonth, day: 1)),
                  let dayRange = timeCalendar.range(of: .day, in: .month, for: firstOfTargetMonth) else {
                throw StatisticsError.dateComputationFailed
            }
            targetMonth = nowMonth
            targetDay = min(nowDay, dayRange.count)
        }

        var components = DateComponents()
        components.year = previousYear
        components.month = targetMonth
        components.day = targetDay
        components.hour = nowComponents.hour
        components.minute = nowComponents.minute
        components.second = nowComponents.second
        components.nanosecond = nowComponents.nanosecond
        if let aligned = timeCalendar.date(from: components) {
            return aligned
        }

        guard let dayStart = timeCalendar.date(from: DateComponents(year: previousYear, month: targetMonth, day: targetDay)) else {
            throw StatisticsError.dateComputationFailed
        }
        var timeComponents = DateComponents()
        timeComponents.hour = nowComponents.hour
        timeComponents.minute = nowComponents.minute
        timeComponents.second = nowComponents.second
        if let next = timeCalendar.nextDate(after: dayStart, matching: timeComponents, matchingPolicy: .nextTime) {
            return next
        }
        throw StatisticsError.dateComputationFailed
    }
}

// MARK: - Private accumulators / row cores

/// 收支七项金额 + 交易/分配计数的累加器。所有加法经 `MoneyMath` 检查溢出。
private struct StatisticsCashFlowAccumulator {
    var grossIncome: Int64 = 0
    var incomeReversal: Int64 = 0
    var grossExpense: Int64 = 0
    var refund: Int64 = 0
    var incomeAllocationCount: Int = 0
    var expenseAllocationCount: Int = 0
    var transactionIDs: Set<UUID> = []
    var positiveIncomeTransactionIDs: Set<UUID> = []
    var positiveExpenseTransactionIDs: Set<UUID> = []
    var refundTransactionIDs: Set<UUID> = []

    mutating func add(_ allocation: Allocation, transactionID: UUID) throws {
        transactionIDs.insert(transactionID)
        let amount = allocation.signedAmountMinor
        switch allocation.direction {
        case .income:
            incomeAllocationCount += 1
            if amount > 0 {
                grossIncome = try MoneyMath.add(grossIncome, amount)
                positiveIncomeTransactionIDs.insert(transactionID)
            } else if amount < 0 {
                incomeReversal = try MoneyMath.add(incomeReversal, try MoneyMath.negate(amount))
                refundTransactionIDs.insert(transactionID)
            }
        case .expense:
            expenseAllocationCount += 1
            if amount > 0 {
                grossExpense = try MoneyMath.add(grossExpense, amount)
                positiveExpenseTransactionIDs.insert(transactionID)
            } else if amount < 0 {
                refund = try MoneyMath.add(refund, try MoneyMath.negate(amount))
                refundTransactionIDs.insert(transactionID)
            }
        }
    }

    mutating func merge(_ other: StatisticsCashFlowAccumulator) throws {
        grossIncome = try MoneyMath.add(grossIncome, other.grossIncome)
        incomeReversal = try MoneyMath.add(incomeReversal, other.incomeReversal)
        grossExpense = try MoneyMath.add(grossExpense, other.grossExpense)
        refund = try MoneyMath.add(refund, other.refund)
        incomeAllocationCount += other.incomeAllocationCount
        expenseAllocationCount += other.expenseAllocationCount
        transactionIDs.formUnion(other.transactionIDs)
        positiveIncomeTransactionIDs.formUnion(other.positiveIncomeTransactionIDs)
        positiveExpenseTransactionIDs.formUnion(other.positiveExpenseTransactionIDs)
        refundTransactionIDs.formUnion(other.refundTransactionIDs)
    }

    func overview(range: DateRange, currencyCode: String) throws -> CashFlowOverview {
        // 正、负两侧各自都是非负 checked 和，差值不会溢出。
        let netIncome = grossIncome - incomeReversal
        let netExpense = grossExpense - refund
        let balance = try MoneyMath.subtract(netIncome, netExpense)
        return CashFlowOverview(
            currencyCode: currencyCode,
            range: range,
            grossIncomeMinor: grossIncome,
            incomeReversalMinor: incomeReversal,
            netIncomeMinor: netIncome,
            grossExpenseMinor: grossExpense,
            refundMinor: refund,
            netExpenseMinor: netExpense,
            balanceMinor: balance,
            transactionCount: transactionIDs.count,
            incomeAllocationCount: incomeAllocationCount,
            expenseAllocationCount: expenseAllocationCount
        )
    }
}

/// 账户资金腿累加器（流入/流出均非负）。
private struct StatisticsFlowAccumulator {
    var inflow: Int64 = 0
    var outflow: Int64 = 0
    var transactionIDs: Set<UUID> = []

    mutating func add(amount: Int64, transactionID: UUID?) throws {
        if amount > 0 {
            inflow = try MoneyMath.add(inflow, amount)
        } else if amount < 0 {
            outflow = try MoneyMath.add(outflow, try MoneyMath.negate(amount))
        }
        if let transactionID {
            transactionIDs.insert(transactionID)
        }
    }
}

/// 分类层级构建用的中间行核心（先合并子级、后统一计算 share / 条形图归一）。
private struct StatisticsCategoryCore {
    let categoryID: UUID
    let name: String
    let sortOrder: Int
    let isArchived: Bool
    let gross: Int64
    let offset: Int64
    let net: Int64
    let allocationCount: Int
    let transactionCount: Int
}
