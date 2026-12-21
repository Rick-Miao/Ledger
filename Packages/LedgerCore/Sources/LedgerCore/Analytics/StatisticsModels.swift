import Foundation

// MARK: - Errors

/// 统计引擎的输入/口径错误。金额溢出沿用 `MoneyMath` 抛出的 `MoneyError.overflow`。
public enum StatisticsError: Error, LocalizedError, Equatable, Sendable {
    /// 币种为空或不在 `CurrencyCatalog` 的受支持清单中。
    case invalidCurrency(String)
    /// 起点晚于终点。起止相等的空区间是合法的（结果为零/空）。
    case invalidRange
    /// 报表日历无法完成日期运算（理论上的兜底，正常不会出现）。
    case dateComputationFailed

    public var errorDescription: String? {
        switch self {
        case .invalidCurrency(let code):
            return "统计需要明确的受支持币种，收到：\(code)"
        case .invalidRange:
            return "时间区间无效：起点不能晚于终点"
        case .dateComputationFailed:
            return "报表时区下无法计算对应日期"
        }
    }
}

// MARK: - 收支概览

/// 单一币种、单一区间内的收支概览（全部为最小货币单位，币种由 `currencyCode` 明确）。
///
/// 口径来自 `Allocation.direction` 与 `Allocation.signedAmountMinor`，与交易类型无关：
/// - 总收入 = 正 income allocation 之和；收入冲回 = 负 income allocation 的绝对值之和；净收入 = 两者之差。
/// - 总支出 = 正 expense allocation 之和；退款 = 负 expense allocation 的绝对值之和；净支出 = 两者之差（可为负）。
/// - 结余 = 净收入 − 净支出（可为负）。
/// - 转账本金、余额校准、分账结算、分账他人份额、收入/支出以外的交易都没有 allocation，因此不进入上述金额。
/// - 转账手续费是独立的 expense allocation，计入支出；分账本人份额是 expense allocation，仅本人份额计入支出。
public struct CashFlowOverview: Codable, Equatable, Hashable, Sendable {
    public let currencyCode: String
    public let range: DateRange
    /// 总收入：正 income allocation 合计。
    public let grossIncomeMinor: Int64
    /// 收入冲回：负 income allocation 的绝对值合计（非负）。
    public let incomeReversalMinor: Int64
    /// 净收入 = 总收入 − 收入冲回（可为负）。
    public let netIncomeMinor: Int64
    /// 总支出：正 expense allocation 合计。
    public let grossExpenseMinor: Int64
    /// 退款：负 expense allocation 的绝对值合计（非负）。
    public let refundMinor: Int64
    /// 净支出 = 总支出 − 退款（可为负；跨月退款可导致当月为负）。
    public let netExpenseMinor: Int64
    /// 结余 = 净收入 − 净支出。
    public let balanceMinor: Int64
    /// 参与统计的去重交易数：区间内该币种至少有一条 allocation 的交易（含退款/冲回交易）。
    public let transactionCount: Int
    public let incomeAllocationCount: Int
    public let expenseAllocationCount: Int

    public init(
        currencyCode: String,
        range: DateRange,
        grossIncomeMinor: Int64,
        incomeReversalMinor: Int64,
        netIncomeMinor: Int64,
        grossExpenseMinor: Int64,
        refundMinor: Int64,
        netExpenseMinor: Int64,
        balanceMinor: Int64,
        transactionCount: Int = 0,
        incomeAllocationCount: Int = 0,
        expenseAllocationCount: Int = 0
    ) {
        self.currencyCode = currencyCode
        self.range = range
        self.grossIncomeMinor = grossIncomeMinor
        self.incomeReversalMinor = incomeReversalMinor
        self.netIncomeMinor = netIncomeMinor
        self.grossExpenseMinor = grossExpenseMinor
        self.refundMinor = refundMinor
        self.netExpenseMinor = netExpenseMinor
        self.balanceMinor = balanceMinor
        self.transactionCount = transactionCount
        self.incomeAllocationCount = incomeAllocationCount
        self.expenseAllocationCount = expenseAllocationCount
    }

    public static func zero(currencyCode: String, range: DateRange) -> CashFlowOverview {
        CashFlowOverview(
            currencyCode: currencyCode,
            range: range,
            grossIncomeMinor: 0,
            incomeReversalMinor: 0,
            netIncomeMinor: 0,
            grossExpenseMinor: 0,
            refundMinor: 0,
            netExpenseMinor: 0,
            balanceMinor: 0,
            transactionCount: 0,
            incomeAllocationCount: 0,
            expenseAllocationCount: 0
        )
    }

    /// 结余的同义便捷访问。
    public var netMinor: Int64 { balanceMinor }
    /// 净支出为负（退款大于当期支出）时 UI 必须如实显示，不得改用饼图。
    public var hasNegativeNetExpense: Bool { netExpenseMinor < 0 }
    /// 净收入为负（收入冲回大于当期收入）时 UI 必须如实显示。
    public var hasNegativeNetIncome: Bool { netIncomeMinor < 0 }
}

// MARK: - 分类统计

/// 一个分类节点（一级或二级）在所选方向下的净额/毛额/冲减/占比。
///
/// - 一级节点的金额、笔数包含其全部二级子节点以及直接记在一级分类上的分配，不重复计入。
/// - `grossMinor` = 该方向正 allocation 合计；`offsetMinor` = 该方向负 allocation 绝对值合计（支出退款 / 收入冲回）。
/// - `netMinor = grossMinor - offsetMinor`，可为负。
public struct CategoryStatistic: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID { categoryID }
    public let categoryID: UUID
    public let name: String
    /// 本次统计的方向（由调用方传入，不是分类实体的方向）。
    public let direction: CategoryDirection
    /// 二级节点为其一级父分类 ID；一级节点为 nil。
    public let parentID: UUID?
    public let isArchived: Bool
    public let sortOrder: Int
    public let grossMinor: Int64
    public let offsetMinor: Int64
    public let netMinor: Int64
    /// 占同方向本期净额（`CategoryBreakdown.totalNetMinor`）的比例，0.25 表示 25%。
    /// 仅当 `netMinor >= 0` 且 `totalNetMinor > 0` 时为非 nil；负净额、分母为 0 或负分母一律为 nil。
    public let share: Decimal?
    /// 展示层带符号条形图因子，取值 [-1, 1]；负净额为负值。
    /// 一级节点相对全部一级节点的最大绝对净额归一；二级节点相对同父级兄弟节点的最大绝对净额归一。
    /// 同级全部净额为 0 时为 nil。仅用于图表渲染，不参与任何账务回写。
    public let signedBarFraction: Double?
    public let allocationCount: Int
    public let transactionCount: Int
    /// 二级节点；一级节点无子级时为空数组。二级节点自身不再包含 children。
    public let children: [CategoryStatistic]

    public init(
        categoryID: UUID,
        name: String,
        direction: CategoryDirection,
        parentID: UUID? = nil,
        isArchived: Bool = false,
        sortOrder: Int = 0,
        grossMinor: Int64,
        offsetMinor: Int64,
        netMinor: Int64,
        share: Decimal? = nil,
        signedBarFraction: Double? = nil,
        allocationCount: Int = 0,
        transactionCount: Int = 0,
        children: [CategoryStatistic] = []
    ) {
        self.categoryID = categoryID
        self.name = name
        self.direction = direction
        self.parentID = parentID
        self.isArchived = isArchived
        self.sortOrder = sortOrder
        self.grossMinor = grossMinor
        self.offsetMinor = offsetMinor
        self.netMinor = netMinor
        self.share = share
        self.signedBarFraction = signedBarFraction
        self.allocationCount = allocationCount
        self.transactionCount = transactionCount
        self.children = children
    }

    /// `share` 的百分数形式（25.0 表示 25%）；负净额/分母非正时同样为 nil。
    public var sharePercent: Decimal? {
        guard let share else { return nil }
        return share * 100
    }

    public var hasChildren: Bool { !children.isEmpty }
    public var hasNegativeNet: Bool { netMinor < 0 }
}

/// 分类统计结果：仅包含区间内该币种、该方向下实际发生过分配的（一级 / 二级）分类。
public struct CategoryBreakdown: Codable, Equatable, Hashable, Sendable {
    public let currencyCode: String
    public let range: DateRange
    public let direction: CategoryDirection
    /// 一级分类汇总，默认按净额降序（再按毛额降序、分类顺序、名称、ID 稳定排序）。
    public let rows: [CategoryStatistic]
    /// 所有一级/二级行合计；等于该方向 `CashFlowOverview` 的毛额/冲减/净额。
    public let totalGrossMinor: Int64
    public let totalOffsetMinor: Int64
    public let totalNetMinor: Int64
    /// 一级行（含子级）中的最大绝对净额，供图表刻度使用。
    public let maxAbsoluteNetMinor: Int64
    /// 是否存在任意一级或二级净额为负的行（负净额不得用饼图，应使用带符号条形图/列表）。
    public let hasNegativeNet: Bool
    /// 参与该方向统计的去重交易数。
    public let transactionCount: Int
    public let allocationCount: Int

    public init(
        currencyCode: String,
        range: DateRange,
        direction: CategoryDirection,
        rows: [CategoryStatistic],
        totalGrossMinor: Int64,
        totalOffsetMinor: Int64,
        totalNetMinor: Int64,
        maxAbsoluteNetMinor: Int64,
        hasNegativeNet: Bool,
        transactionCount: Int = 0,
        allocationCount: Int = 0
    ) {
        self.currencyCode = currencyCode
        self.range = range
        self.direction = direction
        self.rows = rows
        self.totalGrossMinor = totalGrossMinor
        self.totalOffsetMinor = totalOffsetMinor
        self.totalNetMinor = totalNetMinor
        self.maxAbsoluteNetMinor = maxAbsoluteNetMinor
        self.hasNegativeNet = hasNegativeNet
        self.transactionCount = transactionCount
        self.allocationCount = allocationCount
    }

    /// 净额分母为正时才允许计算占比（负净额、零分母、负分母均不除）。
    public var isShareApplicable: Bool { totalNetMinor > 0 }
}

// MARK: - 收支趋势

/// 收支趋势的一个桶。`range` 为按报表日历真实边界生成、并按请求区间裁剪后的半开区间。
public struct CashFlowTrendBucket: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: Date { range.start }
    public let range: DateRange
    public let overview: CashFlowOverview

    public init(range: DateRange, overview: CashFlowOverview) {
        self.range = range
        self.overview = overview
    }

    public var start: Date { range.start }
    public var end: Date { range.end }
    public var grossIncomeMinor: Int64 { overview.grossIncomeMinor }
    public var incomeReversalMinor: Int64 { overview.incomeReversalMinor }
    public var netIncomeMinor: Int64 { overview.netIncomeMinor }
    public var grossExpenseMinor: Int64 { overview.grossExpenseMinor }
    public var refundMinor: Int64 { overview.refundMinor }
    public var netExpenseMinor: Int64 { overview.netExpenseMinor }
    public var balanceMinor: Int64 { overview.balanceMinor }
    public var transactionCount: Int { overview.transactionCount }
}

/// 收支趋势：`buckets` 覆盖整个请求区间（首尾桶按区间裁剪），`overview` 为整个区间合计。
public struct CashFlowTrend: Codable, Equatable, Hashable, Sendable {
    public let currencyCode: String
    public let range: DateRange
    public let unit: DateBucketUnit
    public let overview: CashFlowOverview
    public let buckets: [CashFlowTrendBucket]

    public init(
        currencyCode: String,
        range: DateRange,
        unit: DateBucketUnit,
        overview: CashFlowOverview,
        buckets: [CashFlowTrendBucket]
    ) {
        self.currencyCode = currencyCode
        self.range = range
        self.unit = unit
        self.overview = overview
        self.buckets = buckets
    }
}

// MARK: - 资产趋势

/// 某币种在某个时点的资产 / 负债 / 净资产快照（最小货币单位）。
/// 正余额计资产，负余额计负债（不论账户类型）；`liabilityMinor` 为非负的负债绝对值。
public struct AssetSnapshot: Codable, Equatable, Hashable, Sendable {
    public let currencyCode: String
    /// 快照时点：期初为 `range.start`；桶终点为该桶排他终点 `bucket.end`（即 `< asOf` 的资金事实）。
    public let asOf: Date
    public let assetMinor: Int64
    public let liabilityMinor: Int64
    public let netMinor: Int64
    /// 参与快照的所选币种账户数：`accounts` 输入中该币种的全部账户
    /// （含尚未到开户日、零余额、归档/隐藏与系统分账账户）。
    public let accountCount: Int

    public init(
        currencyCode: String,
        asOf: Date,
        assetMinor: Int64,
        liabilityMinor: Int64,
        netMinor: Int64,
        accountCount: Int
    ) {
        self.currencyCode = currencyCode
        self.asOf = asOf
        self.assetMinor = assetMinor
        self.liabilityMinor = liabilityMinor
        self.netMinor = netMinor
        self.accountCount = accountCount
    }
}

/// 资产趋势中的一个桶终点快照。`range.end` 即该快照时点（半开区间终点，不含该时刻的交易）。
public struct AssetTrendPoint: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: Date { range.start }
    public let range: DateRange
    public let snapshot: AssetSnapshot

    public init(range: DateRange, snapshot: AssetSnapshot) {
        self.range = range
        self.snapshot = snapshot
    }

    public var start: Date { range.start }
    public var end: Date { range.end }
    public var assetMinor: Int64 { snapshot.assetMinor }
    public var liabilityMinor: Int64 { snapshot.liabilityMinor }
    public var netMinor: Int64 { snapshot.netMinor }
    public var accountCount: Int { snapshot.accountCount }
}

/// 资产趋势：`opening` 为区间起点期初余额（`[start, ...)` 之前已生效的期初余额 + 严格早于起点的 postings）；
/// `points` 为每个桶终点（`< bucket.end`）的资产/负债/净资产。含转账、余额校准、分账内部账户与期初余额，
/// 与收支公式无关，也不跨币种合计。
public struct AssetTrend: Codable, Equatable, Hashable, Sendable {
    public let currencyCode: String
    public let range: DateRange
    public let unit: DateBucketUnit
    public let opening: AssetSnapshot
    public let points: [AssetTrendPoint]

    public init(
        currencyCode: String,
        range: DateRange,
        unit: DateBucketUnit,
        opening: AssetSnapshot,
        points: [AssetTrendPoint]
    ) {
        self.currencyCode = currencyCode
        self.range = range
        self.unit = unit
        self.opening = opening
        self.points = points
    }

    /// 区间最后一个桶终点的快照；空区间（无桶）时为 nil。
    public var closing: AssetSnapshot? { points.last?.snapshot }
}

// MARK: - 账户统计

/// 账户资金腿分类。账户统计包含所有资金腿（含转账、校准、分账内部往来），不等同于收支。
///
/// - `expense`：本人支出对应的资金流出腿——普通支出、转账手续费、我先付时付款账户中的本人份额。
/// - `expenseRefund` / `incomeReversal`：支出退款流入 / 收入冲回流出。
/// - `transfer`：转账本金（不含手续费；手续费归入 `expense`）。
/// - `adjustment`：余额校准差额（正为流入、负为流出）。
/// - `sharedInternal`：分账内部往来——我先付时他人份额（付款账户流出 + 应收账户流入）、别人先付的应付账户变动、
///   全部结算腿（现金与应收/应付）。这些腿不进入收支。
/// - `openingBalance`：区间内新开户账户的期初余额生效（`range.start < openingDate < range.end`），
///   仅存在于账户统计，用于保证 `期初 + 流入 − 流出 = 期末`，不是交易，`transactionCount` 为 0。
public enum AccountFlowKind: String, Codable, CaseIterable, Sendable, Identifiable, Hashable {
    case income
    case expense
    case expenseRefund
    case incomeReversal
    case transfer
    case adjustment
    case sharedInternal
    case openingBalance

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .income: return "收入"
        case .expense: return "支出"
        case .expenseRefund: return "支出退款"
        case .incomeReversal: return "收入冲回"
        case .transfer: return "转账"
        case .adjustment: return "余额校准"
        case .sharedInternal: return "分账往来"
        case .openingBalance: return "期初余额生效"
        }
    }

    /// 是否属于个人收支口径（收入、支出、退款、冲回）。转账/校准/分账往来/期初余额生效不属于收支。
    public var isIncomeExpense: Bool {
        switch self {
        case .income, .expense, .expenseRefund, .incomeReversal:
            return true
        case .transfer, .adjustment, .sharedInternal, .openingBalance:
            return false
        }
    }
}

/// 账户在单一资金腿分类下的流入/流出（最小货币单位）。`inflowMinor`、`outflowMinor` 均非负。
public struct AccountFlowLine: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: AccountFlowKind { kind }
    public let kind: AccountFlowKind
    public let inflowMinor: Int64
    public let outflowMinor: Int64
    /// 该分类下涉及的去重交易数；`openingBalance` 不是交易，为 0。
    public let transactionCount: Int
    public let netMinor: Int64

    public init(kind: AccountFlowKind, inflowMinor: Int64, outflowMinor: Int64, transactionCount: Int, netMinor: Int64) {
        self.kind = kind
        self.inflowMinor = inflowMinor
        self.outflowMinor = outflowMinor
        self.transactionCount = transactionCount
        self.netMinor = netMinor
    }
}

/// 单个账户在区间内的资金统计。包含该账户的全部 postings（普通收支、转账、校准、分账内部往来、结算）。
///
/// 恒等式：`closingBalanceMinor == openingBalanceMinor + inflowMinor - outflowMinor`，
/// 且 `netChangeMinor == inflowMinor - outflowMinor`；`flows` 各行流入/流出之和分别等于总流入/总流出。
/// 这是账户维度的资金流向，**不是**个人收支（例如本人账户之间的转账会在两端同时计入流入/流出）。
public struct AccountStatistic: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID { accountID }
    public let accountID: UUID
    public let name: String
    public let currencyCode: String
    public let openingBalanceMinor: Int64
    /// 全部资金流入腿合计（非负），含转账转入、分账往来、校准正差额与新开户期初余额生效。
    public let inflowMinor: Int64
    /// 全部资金流出腿合计（非负），含转账转出、分账往来、校准负差额。
    public let outflowMinor: Int64
    public let netChangeMinor: Int64
    public let closingBalanceMinor: Int64
    /// 区间内该账户涉及的去重交易数（任何类型、任何 posting；不含期初余额生效）。
    public let transactionCount: Int
    public let isSystem: Bool
    public let systemKind: SystemAccountKind?
    public let isArchived: Bool
    public let isHidden: Bool
    public let sortOrder: Int
    /// 有活动的资金腿分类，按 `AccountFlowKind.allCases` 顺序排列；和为 0 的分类不出现。
    public let flows: [AccountFlowLine]

    public init(
        accountID: UUID,
        name: String,
        currencyCode: String,
        openingBalanceMinor: Int64,
        inflowMinor: Int64,
        outflowMinor: Int64,
        netChangeMinor: Int64,
        closingBalanceMinor: Int64,
        transactionCount: Int,
        isSystem: Bool = false,
        systemKind: SystemAccountKind? = nil,
        isArchived: Bool = false,
        isHidden: Bool = false,
        sortOrder: Int = 0,
        flows: [AccountFlowLine] = []
    ) {
        self.accountID = accountID
        self.name = name
        self.currencyCode = currencyCode
        self.openingBalanceMinor = openingBalanceMinor
        self.inflowMinor = inflowMinor
        self.outflowMinor = outflowMinor
        self.netChangeMinor = netChangeMinor
        self.closingBalanceMinor = closingBalanceMinor
        self.transactionCount = transactionCount
        self.isSystem = isSystem
        self.systemKind = systemKind
        self.isArchived = isArchived
        self.isHidden = isHidden
        self.sortOrder = sortOrder
        self.flows = flows
    }

    public func flow(_ kind: AccountFlowKind) -> AccountFlowLine? {
        flows.first { $0.kind == kind }
    }

    public var incomeInflowMinor: Int64 { flow(.income)?.inflowMinor ?? 0 }
    public var incomeReversalOutflowMinor: Int64 { flow(.incomeReversal)?.outflowMinor ?? 0 }
    public var expenseOutflowMinor: Int64 { flow(.expense)?.outflowMinor ?? 0 }
    public var expenseRefundInflowMinor: Int64 { flow(.expenseRefund)?.inflowMinor ?? 0 }
    public var transferInflowMinor: Int64 { flow(.transfer)?.inflowMinor ?? 0 }
    public var transferOutflowMinor: Int64 { flow(.transfer)?.outflowMinor ?? 0 }
    public var transferNetMinor: Int64 { transferInflowMinor - transferOutflowMinor }
    public var adjustmentInflowMinor: Int64 { flow(.adjustment)?.inflowMinor ?? 0 }
    public var adjustmentOutflowMinor: Int64 { flow(.adjustment)?.outflowMinor ?? 0 }
    public var adjustmentNetMinor: Int64 { adjustmentInflowMinor - adjustmentOutflowMinor }
    public var sharedInflowMinor: Int64 { flow(.sharedInternal)?.inflowMinor ?? 0 }
    public var sharedOutflowMinor: Int64 { flow(.sharedInternal)?.outflowMinor ?? 0 }
    public var sharedNetMinor: Int64 { sharedInflowMinor - sharedOutflowMinor }
    public var openingBalanceInflowMinor: Int64 { flow(.openingBalance)?.inflowMinor ?? 0 }
    public var openingBalanceOutflowMinor: Int64 { flow(.openingBalance)?.outflowMinor ?? 0 }
    /// 仅个人收支口径的流入（收入 + 支出退款）。不包含转账、校准、分账往来。
    public var cashFlowInflowMinor: Int64 { incomeInflowMinor + expenseRefundInflowMinor }
    /// 仅个人收支口径的流出（支出 + 收入冲回）。不包含转账、校准、分账往来。
    public var cashFlowOutflowMinor: Int64 { expenseOutflowMinor + incomeReversalOutflowMinor }

    /// 区间内是否有任何活动或非零期初/期末余额。
    public var hasActivity: Bool {
        transactionCount > 0 || !flows.isEmpty || openingBalanceMinor != 0 || closingBalanceMinor != 0
    }
}

/// 账户统计结果。`accounts` 包含所选币种在 `accounts` 输入中的全部账户（含归档/隐藏/系统分账账户），
/// 无活动的账户以零值出现，可用 `hasActivity` 过滤。
public struct AccountStatisticsReport: Codable, Equatable, Hashable, Sendable {
    public let currencyCode: String
    public let range: DateRange
    public let accounts: [AccountStatistic]
    /// 所有账户期初带符号余额之和（= 期初净资产）。
    public let totalOpeningNetMinor: Int64
    /// 所有账户流入腿之和（毛额，含内部转账两端与分账往来，不能当作收入）。
    public let totalInflowMinor: Int64
    /// 所有账户流出腿之和（毛额，含内部转账两端与分账往来，不能当作支出）。
    public let totalOutflowMinor: Int64
    /// 所有账户净变动之和（= 期末净资产 − 期初净资产；内部转账在合计中抵消）。
    public let totalNetChangeMinor: Int64
    /// 所有账户期末带符号余额之和（= 期末净资产 = 资产 − 负债）。
    public let totalClosingNetMinor: Int64
    /// 区间内该币种涉及的去重交易数（含转账/校准/结算，不等于收支交易数）。
    public let transactionCount: Int

    public init(
        currencyCode: String,
        range: DateRange,
        accounts: [AccountStatistic],
        totalOpeningNetMinor: Int64,
        totalInflowMinor: Int64,
        totalOutflowMinor: Int64,
        totalNetChangeMinor: Int64,
        totalClosingNetMinor: Int64,
        transactionCount: Int = 0
    ) {
        self.currencyCode = currencyCode
        self.range = range
        self.accounts = accounts
        self.totalOpeningNetMinor = totalOpeningNetMinor
        self.totalInflowMinor = totalInflowMinor
        self.totalOutflowMinor = totalOutflowMinor
        self.totalNetChangeMinor = totalNetChangeMinor
        self.totalClosingNetMinor = totalClosingNetMinor
        self.transactionCount = transactionCount
    }

    public var accountsWithActivity: [AccountStatistic] { accounts.filter(\.hasActivity) }

    public func statistic(forAccountID id: UUID) -> AccountStatistic? {
        accounts.first { $0.accountID == id }
    }
}

// MARK: - 标签统计

/// 单个标签的非互斥统计。同一交易带有多个标签时，会分别完整计入每个标签，因此各标签合计可能超过总消费/总收入。
///
/// 计数口径（标签与商家一致）：
/// - `transactionCount`：正向金额（新消费 / 新收入）交易笔数，**不含**退款/冲回交易；
/// - `expenseTransactionCount` / `incomeTransactionCount`：分别含正向 expense / income allocation 的交易数；
/// - `refundTransactionCount`：含负向 allocation（退款或收入冲回）的交易数；
/// - `allTransactionCount`：以上全部贡献交易去重后的总数（含退款/冲回）。
public struct TagStatistic: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID { tagID }
    public let tagID: UUID
    public let name: String
    public let colorHex: String?
    public let isArchived: Bool
    public let grossIncomeMinor: Int64
    public let incomeReversalMinor: Int64
    public let netIncomeMinor: Int64
    public let grossExpenseMinor: Int64
    public let refundMinor: Int64
    public let netExpenseMinor: Int64
    /// 净收支 = 净收入 − 净支出；正数表示净收入，负数表示净支出。
    public let netMinor: Int64
    /// 新消费/新收入交易笔数（不含退款/冲回）。
    public let transactionCount: Int
    public let expenseTransactionCount: Int
    public let incomeTransactionCount: Int
    public let refundTransactionCount: Int
    /// 全部贡献交易数（含退款/冲回），去重。
    public let allTransactionCount: Int
    public let allocationCount: Int

    public init(
        tagID: UUID,
        name: String,
        colorHex: String? = nil,
        isArchived: Bool = false,
        grossIncomeMinor: Int64,
        incomeReversalMinor: Int64,
        netIncomeMinor: Int64,
        grossExpenseMinor: Int64,
        refundMinor: Int64,
        netExpenseMinor: Int64,
        netMinor: Int64,
        transactionCount: Int = 0,
        expenseTransactionCount: Int = 0,
        incomeTransactionCount: Int = 0,
        refundTransactionCount: Int = 0,
        allTransactionCount: Int = 0,
        allocationCount: Int = 0
    ) {
        self.tagID = tagID
        self.name = name
        self.colorHex = colorHex
        self.isArchived = isArchived
        self.grossIncomeMinor = grossIncomeMinor
        self.incomeReversalMinor = incomeReversalMinor
        self.netIncomeMinor = netIncomeMinor
        self.grossExpenseMinor = grossExpenseMinor
        self.refundMinor = refundMinor
        self.netExpenseMinor = netExpenseMinor
        self.netMinor = netMinor
        self.transactionCount = transactionCount
        self.expenseTransactionCount = expenseTransactionCount
        self.incomeTransactionCount = incomeTransactionCount
        self.refundTransactionCount = refundTransactionCount
        self.allTransactionCount = allTransactionCount
        self.allocationCount = allocationCount
    }
}

/// 标签统计结果。标签非互斥：`sumOfTag*` 是各标签行直接相加，可能大于 `overview` 的总消费/总收入。
/// 当 `hasOverlappingTags == true` 时，确实存在带多个标签的交易，UI 必须注明“各标签合计可能超过总消费”，
/// 且不得用可直接求和的饼图表现。
public struct TagStatisticsReport: Codable, Equatable, Hashable, Sendable {
    /// 固定提示文案，供 UI 直接展示。
    public static let nonExclusiveDisclaimer = "标签统计非互斥：同一笔交易会分别计入其每个标签，各标签合计可能超过总消费/总收入，不能相加当作总计，也不应使用饼图。"

    public let currencyCode: String
    public let range: DateRange
    public let tags: [TagStatistic]
    /// 区间总体收支（分母/对照口径，与 `overview(range:currency:)` 一致）。
    public let overview: CashFlowOverview
    /// 各标签行净支出直接相加（非互斥，可能超过 `overview.netExpenseMinor`）。
    public let sumOfTagNetExpenseMinor: Int64
    /// 各标签行净收入直接相加（非互斥）。
    public let sumOfTagNetIncomeMinor: Int64
    /// 各标签行毛支出直接相加（非互斥，可能超过 `overview.grossExpenseMinor`）。
    public let sumOfTagGrossExpenseMinor: Int64
    /// 区间内带 ≥2 个标签且参与收支统计的交易数。> 0 即存在重复计入，`hasOverlappingTags` 为 true。
    public let transactionsWithMultipleTagsCount: Int
    public let hasOverlappingTags: Bool

    public init(
        currencyCode: String,
        range: DateRange,
        tags: [TagStatistic],
        overview: CashFlowOverview,
        sumOfTagNetExpenseMinor: Int64,
        sumOfTagNetIncomeMinor: Int64,
        sumOfTagGrossExpenseMinor: Int64,
        transactionsWithMultipleTagsCount: Int,
        hasOverlappingTags: Bool
    ) {
        self.currencyCode = currencyCode
        self.range = range
        self.tags = tags
        self.overview = overview
        self.sumOfTagNetExpenseMinor = sumOfTagNetExpenseMinor
        self.sumOfTagNetIncomeMinor = sumOfTagNetIncomeMinor
        self.sumOfTagGrossExpenseMinor = sumOfTagGrossExpenseMinor
        self.transactionsWithMultipleTagsCount = transactionsWithMultipleTagsCount
        self.hasOverlappingTags = hasOverlappingTags
    }

    public var disclaimer: String { Self.nonExclusiveDisclaimer }
}

// MARK: - 商家统计

/// 单个商家（交易对象）的统计。`counterpartyID == nil` 专门表示“未指定”项。
///
/// 计数口径与标签一致：`transactionCount` 为新消费/新收入笔数（不含退款/冲回）；
/// 退款/冲回抵扣 `netExpenseMinor` / `netIncomeMinor` 金额，但不计入 `transactionCount`，
/// 只计入 `refundTransactionCount` 与 `allTransactionCount`。
public struct MerchantStatistic: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String { counterpartyID?.uuidString ?? "unspecified" }
    /// nil 表示未指定商家；不是伪造的 UUID。
    public let counterpartyID: UUID?
    public let name: String
    public let kind: CounterpartyKind?
    public let isUnspecified: Bool
    public let grossIncomeMinor: Int64
    public let incomeReversalMinor: Int64
    public let netIncomeMinor: Int64
    public let grossExpenseMinor: Int64
    public let refundMinor: Int64
    public let netExpenseMinor: Int64
    /// 净收支 = 净收入 − 净支出。
    public let netMinor: Int64
    /// 新消费/新收入交易笔数（不含退款/冲回）。
    public let transactionCount: Int
    public let expenseTransactionCount: Int
    public let incomeTransactionCount: Int
    public let refundTransactionCount: Int
    /// 全部贡献交易数（含退款/冲回），去重。
    public let allTransactionCount: Int
    public let allocationCount: Int

    public init(
        counterpartyID: UUID?,
        name: String,
        kind: CounterpartyKind? = nil,
        isUnspecified: Bool,
        grossIncomeMinor: Int64,
        incomeReversalMinor: Int64,
        netIncomeMinor: Int64,
        grossExpenseMinor: Int64,
        refundMinor: Int64,
        netExpenseMinor: Int64,
        netMinor: Int64,
        transactionCount: Int = 0,
        expenseTransactionCount: Int = 0,
        incomeTransactionCount: Int = 0,
        refundTransactionCount: Int = 0,
        allTransactionCount: Int = 0,
        allocationCount: Int = 0
    ) {
        self.counterpartyID = counterpartyID
        self.name = name
        self.kind = kind
        self.isUnspecified = isUnspecified
        self.grossIncomeMinor = grossIncomeMinor
        self.incomeReversalMinor = incomeReversalMinor
        self.netIncomeMinor = netIncomeMinor
        self.grossExpenseMinor = grossExpenseMinor
        self.refundMinor = refundMinor
        self.netExpenseMinor = netExpenseMinor
        self.netMinor = netMinor
        self.transactionCount = transactionCount
        self.expenseTransactionCount = expenseTransactionCount
        self.incomeTransactionCount = incomeTransactionCount
        self.refundTransactionCount = refundTransactionCount
        self.allTransactionCount = allTransactionCount
        self.allocationCount = allocationCount
    }
}

/// 商家统计结果。`merchants` 中未指定商家以 `counterpartyID == nil` 的一行出现（若有），并排在最后；
/// 纯退款/冲回的商家同样成行（金额为负、新消费笔数为 0）。
public struct MerchantStatisticsReport: Codable, Equatable, Hashable, Sendable {
    public let currencyCode: String
    public let range: DateRange
    public let merchants: [MerchantStatistic]
    /// 未指定商家行（`counterpartyID == nil`）；区间内没有未指定商家的收支时为 nil。
    public let unspecifiedMerchant: MerchantStatistic?
    public let overview: CashFlowOverview

    public init(
        currencyCode: String,
        range: DateRange,
        merchants: [MerchantStatistic],
        unspecifiedMerchant: MerchantStatistic?,
        overview: CashFlowOverview
    ) {
        self.currencyCode = currencyCode
        self.range = range
        self.merchants = merchants
        self.unspecifiedMerchant = unspecifiedMerchant
        self.overview = overview
    }

    public var specifiedMerchants: [MerchantStatistic] { merchants.filter { !$0.isUnspecified } }

    public func statistic(forCounterpartyID id: UUID?) -> MerchantStatistic? {
        merchants.first { $0.counterpartyID == id }
    }
}

// MARK: - 日历

/// 日历中的一天（报表时区的本地日）。`date` 为该本地日零点，`dayKey` 为 `yyyy-MM-dd`；
/// `range` 是该本地日与请求区间的交集（半开），所以 `overview` 只会统计落在请求区间内的交易。
///
/// 收支金额只来自 allocations（转账、校准、分账结算不进收支）；`transferCount`、`adjustmentCount`、
/// `sharedSettlementCount` 单独计数，`transactionCount` 为当日该币种出现过的全部交易（含上述非收支类型）。
public struct CalendarDayStatistic: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String { dayKey }
    public let date: Date
    public let dayKey: String
    public let range: DateRange
    public let overview: CashFlowOverview
    /// 当日该币种涉及的全部交易数（含转账/校准/分账结算；按 postings 或 allocations 涉及该币种判断）。
    public let transactionCount: Int
    /// 当日该币种涉及的转账聚合数（含带手续费的转账聚合；手续费金额仍只计入支出）。
    public let transferCount: Int
    /// 当日该币种涉及的余额校准聚合数。
    public let adjustmentCount: Int
    /// 当日该币种涉及的分账结算聚合数（结算不属于收支）。
    public let sharedSettlementCount: Int

    public init(
        date: Date,
        dayKey: String,
        range: DateRange,
        overview: CashFlowOverview,
        transactionCount: Int = 0,
        transferCount: Int = 0,
        adjustmentCount: Int = 0,
        sharedSettlementCount: Int = 0
    ) {
        self.date = date
        self.dayKey = dayKey
        self.range = range
        self.overview = overview
        self.transactionCount = transactionCount
        self.transferCount = transferCount
        self.adjustmentCount = adjustmentCount
        self.sharedSettlementCount = sharedSettlementCount
    }

    public var start: Date { range.start }
    public var end: Date { range.end }
    public var grossIncomeMinor: Int64 { overview.grossIncomeMinor }
    public var incomeReversalMinor: Int64 { overview.incomeReversalMinor }
    public var netIncomeMinor: Int64 { overview.netIncomeMinor }
    public var grossExpenseMinor: Int64 { overview.grossExpenseMinor }
    public var refundMinor: Int64 { overview.refundMinor }
    public var netExpenseMinor: Int64 { overview.netExpenseMinor }
    public var balanceMinor: Int64 { overview.balanceMinor }
}

/// 日历账单：`days` 按本地日期升序覆盖请求区间内的每一天（无交易的日也以零值出现），首尾日按区间裁剪。
public struct CalendarDaysReport: Codable, Equatable, Hashable, Sendable {
    public let currencyCode: String
    public let range: DateRange
    public let days: [CalendarDayStatistic]
    public let overview: CashFlowOverview

    public init(
        currencyCode: String,
        range: DateRange,
        days: [CalendarDayStatistic],
        overview: CashFlowOverview
    ) {
        self.currencyCode = currencyCode
        self.range = range
        self.days = days
        self.overview = overview
    }

    public func day(forDayKey dayKey: String) -> CalendarDayStatistic? {
        days.first { $0.dayKey == dayKey }
    }
}

// MARK: - 同期对比

public enum PeriodComparisonKind: String, Codable, CaseIterable, Sendable, Identifiable, Hashable {
    /// 当前月 vs 上月。
    case month
    /// 当前年 vs 上一年。
    case year

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .month: return "月"
        case .year: return "年"
        }
    }
}

public enum PeriodComparisonProgress: String, Codable, CaseIterable, Sendable, Identifiable, Hashable {
    /// 完整本期 vs 完整上期。
    case full
    /// 本期起点至 `now` vs 上期起点至对齐后的同一进度（报表时区本地日期+时间，不存在日夹取到月末/闰日夹取）。
    case sameProgress

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .full: return "完整周期"
        case .sameProgress: return "截至相同进度"
        }
    }
}

/// 单个指标的本期/上期对比。
///
/// `changeRate = (currentMinor - previousMinor) / |previousMinor|`（0.5 表示 +50%；上期为负时用其绝对值作分母）。
/// 上期金额为 0 时 `changeRate == nil`（`isApplicable == false`），UI 必须显示“不适用”，不得除零或显示 ∞。
public struct PeriodComparisonMetric: Codable, Equatable, Hashable, Sendable {
    /// 上期为 0 时 UI 显示的固定文案。
    public static let notApplicableText = "不适用"

    public let currentMinor: Int64
    public let previousMinor: Int64
    /// `currentMinor - previousMinor`。
    public let changeMinor: Int64
    /// 变化率（0.5 = +50%）；上期为 0 时为 nil（“不适用”）。
    public let changeRate: Decimal?

    public init(currentMinor: Int64, previousMinor: Int64, changeMinor: Int64, changeRate: Decimal?) {
        self.currentMinor = currentMinor
        self.previousMinor = previousMinor
        self.changeMinor = changeMinor
        self.changeRate = changeRate
    }

    /// 变化率是否适用；false 时 UI 显示“不适用”。
    public var isApplicable: Bool { changeRate != nil }
    public var isNotApplicable: Bool { changeRate == nil }

    /// 展示辅助：如 "+50.0%"、"-12.3%"、"+0.0%"；上期为 0 时返回“不适用”。仅展示，不回写账务。
    public var rateText: String {
        guard let changeRate else { return Self.notApplicableText }
        var scaled = changeRate * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 1, .plain)
        if rounded == 0 { return "0.0%" }
        var body = NSDecimalNumber(decimal: rounded).stringValue
        if !body.contains(".") { body += ".0" }
        return rounded > 0 ? "+" + body + "%" : body + "%"
    }
}

/// 收支概览全部七项金额的同期对比。
public struct PeriodComparisonOverview: Codable, Equatable, Hashable, Sendable {
    public let grossIncome: PeriodComparisonMetric
    public let incomeReversal: PeriodComparisonMetric
    public let netIncome: PeriodComparisonMetric
    public let grossExpense: PeriodComparisonMetric
    public let refund: PeriodComparisonMetric
    public let netExpense: PeriodComparisonMetric
    public let balance: PeriodComparisonMetric

    public init(
        grossIncome: PeriodComparisonMetric,
        incomeReversal: PeriodComparisonMetric,
        netIncome: PeriodComparisonMetric,
        grossExpense: PeriodComparisonMetric,
        refund: PeriodComparisonMetric,
        netExpense: PeriodComparisonMetric,
        balance: PeriodComparisonMetric
    ) {
        self.grossIncome = grossIncome
        self.incomeReversal = incomeReversal
        self.netIncome = netIncome
        self.grossExpense = grossExpense
        self.refund = refund
        self.netExpense = netExpense
        self.balance = balance
    }
}

/// 同期对比结果：返回实际使用的当前区间与上期区间、双方完整概览与七项指标的变化率。
///
/// 口径（报表时区 Gregorian 日历，半开区间）：
/// - `full`：当前自然月/年 vs 上一个自然月/年（当前完整周期包含尚未到来的日期，有效事实中不会有未来交易）。
/// - `sameProgress`：当前区间为 `[本期起点, now)`；上期区间为 `[上期起点, 对齐时刻)`，对齐时刻与 `now`
///   在报表时区的本地时、分、秒、纳秒相同，日序号相同；该日在上期不存在时取上期月末（月对比），
///   年对比取上年同月同日、闰日夹取（如 2 月 29 日 → 上年 2 月 28 日）。对齐按本地钟面时间，跨 DST 时 UTC 偏移可不同。
/// - 区间终点为排他边界：`occurredAt == now` 的交易不计入本期 sameProgress，`occurredAt == 上期对齐时刻` 不计入上期。
public struct PeriodComparison: Codable, Equatable, Hashable, Sendable {
    public let kind: PeriodComparisonKind
    public let progress: PeriodComparisonProgress
    public let currencyCode: String
    /// 计算“当前”与“相同进度”所用的时刻（报表时区下）。
    public let now: Date
    public let currentRange: DateRange
    public let previousRange: DateRange
    public let current: CashFlowOverview
    public let previous: CashFlowOverview
    public let metrics: PeriodComparisonOverview

    public init(
        kind: PeriodComparisonKind,
        progress: PeriodComparisonProgress,
        currencyCode: String,
        now: Date,
        currentRange: DateRange,
        previousRange: DateRange,
        current: CashFlowOverview,
        previous: CashFlowOverview,
        metrics: PeriodComparisonOverview
    ) {
        self.kind = kind
        self.progress = progress
        self.currencyCode = currencyCode
        self.now = now
        self.currentRange = currentRange
        self.previousRange = previousRange
        self.current = current
        self.previous = previous
        self.metrics = metrics
    }
}
