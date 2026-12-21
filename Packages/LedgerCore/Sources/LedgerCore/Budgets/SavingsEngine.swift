import Foundation

// MARK: - 校验结果

/// 储蓄分配保存前的校验错误。所有错误文案为面向用户的中文说明。
public enum SavingsAllocationError: Error, LocalizedError, Equatable, Sendable {
    /// 分配或释放金额必须大于 0（释放以正数金额传入，由 engine 生成负额记录）。
    case nonPositiveAmount
    case goalNotFound(UUID)
    case accountNotFound(UUID)
    case goalNotActive(SavingsGoalStatus)
    case currencyMismatch(goalCurrency: String, accountCurrency: String)
    case accountIsSystem(String)
    case accountNotAsset(String)
    case accountArchived(String)
    /// 新分配超过该账户当前可分配额度（`availableMinor` 已裁剪到 >= 0）。
    case exceedsAvailable(requestedMinor: Int64, availableMinor: Int64)
    /// 释放超过该 `(goal, account)` 的净已分配额（`earmarkedMinor` 已裁剪到 >= 0）。
    case exceedsEarmarked(requestedMinor: Int64, earmarkedMinor: Int64)

    public var errorDescription: String? {
        switch self {
        case .nonPositiveAmount:
            return "金额必须大于 0"
        case .goalNotFound:
            return "找不到储蓄目标"
        case .accountNotFound:
            return "找不到账户"
        case .goalNotActive(let status):
            return "目标当前状态为「\(status.title)」，不能再新增分配；请新建目标或先恢复为进行中"
        case .currencyMismatch(let goalCurrency, let accountCurrency):
            return "目标币种 \(goalCurrency) 与账户币种 \(accountCurrency) 不一致，不能用该账户 earmark"
        case .accountIsSystem(let name):
            return "账户「\(name)」是系统分账往来账户，不能用于储蓄 earmark"
        case .accountNotAsset(let name):
            return "账户「\(name)」不是资产性质账户，不能用于储蓄 earmark"
        case .accountArchived(let name):
            return "账户「\(name)」已归档，不能新增储蓄分配"
        case .exceedsAvailable:
            // 关联值携带请求额/可分配上限（最小货币单位），由调用方结合目标币种展示；此处不假设币种。
            return "分配金额超过该账户当前可分配额度"
        case .exceedsEarmarked:
            return "释放金额超过该目标在此账户的净已分配额"
        }
    }
}

/// 分配/释放校验结论。
public enum SavingsAllocationValidation: Equatable, Sendable {
    /// 通过；`limitMinor` 为新分配时的当前可分配额度，或释放时的该 `(goal, account)` 净已分配额。
    case allowed(limitMinor: Int64)
    case rejected(SavingsAllocationError)

    public var isAllowed: Bool {
        if case .allowed = self { return true }
        return false
    }

    public var error: SavingsAllocationError? {
        if case .rejected(let error) = self { return error }
        return nil
    }

    public var limitMinor: Int64? {
        if case .allowed(let limit) = self { return limit }
        return nil
    }
}

// MARK: - 结果类型

/// 目标在某账户上的净 earmark 明细。
public struct SavingsGoalAccountEarmark: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String {
        "\(goalID.uuidString.lowercased())|\(accountID.uuidString.lowercased())"
    }
    public let goalID: UUID
    public let accountID: UUID
    public let accountName: String?
    public let accountCurrencyCode: String?
    /// 该目标在该账户上的净 earmark（分配正额 + 释放负额）。
    public let netAllocatedMinor: Int64
    /// 账户当前真实余额；账户已不存在时为 nil。
    public let accountCurrentBalanceMinor: Int64?
    /// 账户级可分配额度（= max(0, 余额) - 该账户全部目标净 earmark；可能为负表示资金缺口）。
    public let accountAvailableMinor: Int64?
    /// 账户级资金缺口（= max(0, 该账户全部目标净 earmark - max(0, 余额))）。
    public let accountFundingShortfallMinor: Int64
    /// 该目标在此账户有正 earmark，且此账户实际余额已不足覆盖全部 earmark。
    public let affectsFundingShortfall: Bool

    public init(
        goalID: UUID,
        accountID: UUID,
        accountName: String?,
        accountCurrencyCode: String?,
        netAllocatedMinor: Int64,
        accountCurrentBalanceMinor: Int64?,
        accountAvailableMinor: Int64?,
        accountFundingShortfallMinor: Int64,
        affectsFundingShortfall: Bool
    ) {
        self.goalID = goalID
        self.accountID = accountID
        self.accountName = accountName
        self.accountCurrencyCode = accountCurrencyCode
        self.netAllocatedMinor = netAllocatedMinor
        self.accountCurrentBalanceMinor = accountCurrentBalanceMinor
        self.accountAvailableMinor = accountAvailableMinor
        self.accountFundingShortfallMinor = accountFundingShortfallMinor
        self.affectsFundingShortfall = affectsFundingShortfall
    }
}

/// 单个储蓄目标的进度与资金覆盖视图。
public struct SavingsGoalView: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID { goal.id }
    public let goal: SavingsGoal
    public let targetMinor: Int64
    /// 净已分配 = 该目标全部 allocation 的带符号和（跨账户）。
    public let netAllocatedMinor: Int64
    /// 距离目标还差多少 = max(0, target - net)；超目标时为 0。
    public let remainingMinor: Int64
    /// 超过目标多少 = max(0, net - target)；未达/刚好达成时为 0。
    public let excessMinor: Int64
    /// 是否达到或超过目标（`netAllocatedMinor >= targetMinor`）。
    public let isReached: Bool
    /// 是否严格超过目标（`netAllocatedMinor > targetMinor`）。
    public let isOverTarget: Bool
    /// 按账户的净 earmark 明细（仅非零净额；按账户输入顺序，未知账户排后）。
    public let accountEarmarks: [SavingsGoalAccountEarmark]
    /// 该目标有正 earmark 且账户实际余额不足的账户 ID（按账户顺序）。
    public let fundingShortfallAccountIDs: [UUID]
    /// 目标为进行中时，全部合格同币种账户当前可继续分配的正额度合计；非进行中为 0。
    public let allocatableMinor: Int64

    public init(
        goal: SavingsGoal,
        targetMinor: Int64,
        netAllocatedMinor: Int64,
        remainingMinor: Int64,
        excessMinor: Int64,
        isReached: Bool,
        isOverTarget: Bool,
        accountEarmarks: [SavingsGoalAccountEarmark],
        fundingShortfallAccountIDs: [UUID],
        allocatableMinor: Int64
    ) {
        self.goal = goal
        self.targetMinor = targetMinor
        self.netAllocatedMinor = netAllocatedMinor
        self.remainingMinor = remainingMinor
        self.excessMinor = excessMinor
        self.isReached = isReached
        self.isOverTarget = isOverTarget
        self.accountEarmarks = accountEarmarks
        self.fundingShortfallAccountIDs = fundingShortfallAccountIDs
        self.allocatableMinor = allocatableMinor
    }

    /// 是否有任何为其 earmark 的账户实际余额已不足（仅提示，不自动改历史分配）。
    public var hasFundingShortfall: Bool { !fundingShortfallAccountIDs.isEmpty }

    /// 净已分配为负（异常历史数据：释放多于分配）；如实展示为负进度。
    public var isNegativeNetAllocated: Bool { netAllocatedMinor < 0 }

    /// 进度比例（未裁剪） = 净已分配 / 目标额；目标额 <= 0 时为 nil。
    public var progressRatio: Decimal? {
        guard targetMinor > 0 else { return nil }
        return Decimal(netAllocatedMinor) / Decimal(targetMinor)
    }

    /// 进度（整数万分比，向零截断，可 > 10000 表示超目标）；目标额 <= 0 时为 nil。
    public var progressBasisPoints: Int? {
        guard targetMinor > 0 else { return nil }
        return BudgetRatio.truncatedBasisPoints(numerator: netAllocatedMinor, denominator: targetMinor)
    }

    /// 进度条展示用比例，裁剪到 `[0, 1]`。
    public var clampedProgressRatio: Decimal {
        guard targetMinor > 0 else { return netAllocatedMinor > 0 ? 1 : 0 }
        if netAllocatedMinor <= 0 { return 0 }
        if netAllocatedMinor >= targetMinor { return 1 }
        return Decimal(netAllocatedMinor) / Decimal(targetMinor)
    }
}

/// 账户级 earmark 汇总（含真实余额、净 earmark、可分配额度与资金缺口）。
public struct AccountEarmarkSummary: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID { accountID }
    public let accountID: UUID
    public let accountName: String
    public let currencyCode: String
    public let nature: AccountNature?
    /// 账户当前真实余额（期初 + 全部有效 postings；earmark 不改变它）。
    public let currentBalanceMinor: Int64
    public let positiveBalanceMinor: Int64
    /// 该账户全部目标（含已关闭目标保留的、甚至目标已不存在的孤立记录）的净 earmark 合计。
    public let earmarkedMinor: Int64
    /// 可分配额度 = max(0, 当前余额) - 全部净 earmark；资金缺口时为负。
    public let availableMinor: Int64
    /// 资金缺口 = max(0, earmarked - max(0, 余额))。
    public let fundingShortfallMinor: Int64
    /// 结构上是否可用于新增分配：资产性质 + 非系统 + 未归档（隐藏账户允许；币种匹配按目标单独校验）。
    public let isEligibleForNewAllocation: Bool
    public let isSystem: Bool
    public let isArchived: Bool
    /// 在该账户上有非零净 earmark 的目标 ID（含目标记录缺失的孤立 earmark），字典序。
    public let goalIDs: [UUID]

    public init(
        accountID: UUID,
        accountName: String,
        currencyCode: String,
        nature: AccountNature?,
        currentBalanceMinor: Int64,
        positiveBalanceMinor: Int64,
        earmarkedMinor: Int64,
        availableMinor: Int64,
        fundingShortfallMinor: Int64,
        isEligibleForNewAllocation: Bool,
        isSystem: Bool,
        isArchived: Bool,
        goalIDs: [UUID]
    ) {
        self.accountID = accountID
        self.accountName = accountName
        self.currencyCode = currencyCode
        self.nature = nature
        self.currentBalanceMinor = currentBalanceMinor
        self.positiveBalanceMinor = positiveBalanceMinor
        self.earmarkedMinor = earmarkedMinor
        self.availableMinor = availableMinor
        self.fundingShortfallMinor = fundingShortfallMinor
        self.isEligibleForNewAllocation = isEligibleForNewAllocation
        self.isSystem = isSystem
        self.isArchived = isArchived
        self.goalIDs = goalIDs
    }

    public var hasFundingShortfall: Bool { fundingShortfallMinor > 0 }
}

/// 某个目标当前可选择的合格账户及可分配额度（仅同币种、资产性质、非系统、未归档）。
public struct SavingsEligibleAccount: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID { accountID }
    public let accountID: UUID
    public let accountName: String
    public let currencyCode: String
    public let currentBalanceMinor: Int64
    public let positiveBalanceMinor: Int64
    public let earmarkedMinor: Int64
    /// 原始可分配额度（负值表示资金缺口）。
    public let availableMinor: Int64
    /// 可新增分配额度 = max(0, availableMinor)。
    public let allocatableMinor: Int64

    public init(
        accountID: UUID,
        accountName: String,
        currencyCode: String,
        currentBalanceMinor: Int64,
        positiveBalanceMinor: Int64,
        earmarkedMinor: Int64,
        availableMinor: Int64,
        allocatableMinor: Int64
    ) {
        self.accountID = accountID
        self.accountName = accountName
        self.currencyCode = currencyCode
        self.currentBalanceMinor = currentBalanceMinor
        self.positiveBalanceMinor = positiveBalanceMinor
        self.earmarkedMinor = earmarkedMinor
        self.availableMinor = availableMinor
        self.allocatableMinor = allocatableMinor
    }

    public var hasFundingShortfall: Bool { availableMinor < 0 }
}

/// 账户实际余额不足以覆盖已 earmark 金额时的资金缺口提示（仅标记，不改分配）。
public struct SavingsFundingShortfall: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID { accountID }
    public let accountID: UUID
    public let accountName: String
    public let currencyCode: String
    public let currentBalanceMinor: Int64
    public let positiveBalanceMinor: Int64
    public let earmarkedMinor: Int64
    public let shortfallMinor: Int64
    public let goalIDs: [UUID]

    public init(
        accountID: UUID,
        accountName: String,
        currencyCode: String,
        currentBalanceMinor: Int64,
        positiveBalanceMinor: Int64,
        earmarkedMinor: Int64,
        shortfallMinor: Int64,
        goalIDs: [UUID]
    ) {
        self.accountID = accountID
        self.accountName = accountName
        self.currencyCode = currencyCode
        self.currentBalanceMinor = currentBalanceMinor
        self.positiveBalanceMinor = positiveBalanceMinor
        self.earmarkedMinor = earmarkedMinor
        self.shortfallMinor = shortfallMinor
        self.goalIDs = goalIDs
    }
}

// MARK: - 关闭处置（保留 / 释放）

/// 目标完成、归档或取消时用户必须明确选择的处置方式。
public enum SavingsDisposition: String, Codable, CaseIterable, Sendable {
    /// 保留 earmark：不产生任何分配记录变化。
    case retain
    /// 释放 earmark：按 (goal, account) 净额生成负额分配记录，供 store 原子写入。
    case release

    public var title: String {
        switch self {
        case .retain: return "保留分配"
        case .release: return "释放分配"
        }
    }
}

/// 释放计划中的一条 `(goal, account)` 负额记录。
public struct SavingsReleaseItem: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String {
        "\(goalID.uuidString.lowercased())|\(accountID.uuidString.lowercased())"
    }
    public let goalID: UUID
    public let accountID: UUID
    /// 该 `(goal, account)` 当前的净已分配额（正数）。
    public let netAllocatedMinor: Int64
    /// 需释放的正金额；等于 `netAllocatedMinor`，使净额归零。
    public let releaseAmountMinor: Int64
    /// 供 store 直接落库的带符号金额（负额）。
    public var signedAmountMinor: Int64 { -releaseAmountMinor }

    public init(goalID: UUID, accountID: UUID, netAllocatedMinor: Int64, releaseAmountMinor: Int64) {
        self.goalID = goalID
        self.accountID = accountID
        self.netAllocatedMinor = netAllocatedMinor
        self.releaseAmountMinor = releaseAmountMinor
    }
}

/// 目标关闭时的保留/释放计划（纯计算结果，不修改任何数据，由 store 决定何时写入）。
public struct SavingsReleasePlan: Codable, Equatable, Hashable, Sendable {
    public let goalID: UUID
    public let goalName: String
    public let goalStatus: SavingsGoalStatus
    public let disposition: SavingsDisposition
    public let occurredAt: Date
    /// 需要写入的负额分配记录（`retain` 时为空）；ID 由目标/账户/时间/净额确定性派生，
    /// 同一计划重试不会生成不同 ID。账户顺序与账户输入顺序一致，未知账户排后。
    public let items: [SavingsReleaseItem]
    /// 释放总额（正数）；`retain` 时为 0。
    public let totalReleaseMinor: Int64
    /// 等价于 `items` 的 `SavingsAllocation` 负额列表，可直接交给 store 追加保存。
    public let allocations: [SavingsAllocation]

    public init(
        goalID: UUID,
        goalName: String,
        goalStatus: SavingsGoalStatus,
        disposition: SavingsDisposition,
        occurredAt: Date,
        items: [SavingsReleaseItem],
        totalReleaseMinor: Int64,
        allocations: [SavingsAllocation]
    ) {
        self.goalID = goalID
        self.goalName = goalName
        self.goalStatus = goalStatus
        self.disposition = disposition
        self.occurredAt = occurredAt
        self.items = items
        self.totalReleaseMinor = totalReleaseMinor
        self.allocations = allocations
    }

    /// 保留计划：不改变任何分配/账户/收支。
    public var isRetain: Bool { disposition == .retain }

    /// 计划中没有任何需要写入的负额记录（保留，或净额均 <= 0）。
    public var isEmpty: Bool { items.isEmpty }
}

// MARK: - 储蓄引擎

/// 储蓄目标 earmark 引擎（纯 Swift，不依赖 SwiftData）。
///
/// 核心口径（PRD §10 BUD-02 / ARCHITECTURE §6 / Q-06）：
/// - `SavingsAllocation` 只是对同币种资产账户可分配正余额的 earmark，**不是 posting/allocation**，
///   不改变账户真实余额，也不追加任何收入/支出；联系人、分账、结算与本引擎无关。
/// - 每目标净已分配 = 该目标全部 allocation 的带符号和；进度 = 净已分配 / 目标额，允许超过并如实展示。
/// - 按账户净 earmark = 该账户全部目标（含已关闭目标保留的、甚至目标记录已不存在的孤立分配）的带符号和；
///   不因目标删除或关闭自动释放。
/// - 账户可分配额度 = `max(0, 当前余额) - 该账户全部净 earmark`；可新增分配的账户还须满足
///   同币种、资产性质（按 `AccountType.nature`）、非系统、未归档；隐藏账户允许。
/// - 新分配保存前校验：金额 > 0、目标存在且进行中、账户存在且合格、币种一致、金额 <= 可分配额度；
///   释放保存前校验：金额 > 0、`(goal, account)` 存在、金额 <= 该 `(goal, account)` 净已分配额。
///   不设“目标额封顶”：进度允许达到/超过目标；引擎也从不自动修改历史分配。
/// - 后续账户真实余额下降导致 `earmarked > max(0, 余额)` 时，只输出资金缺口标记，不自动改分配。
/// - 当前余额取引擎输入 `transactions` 的完整有效事实集（全部未删除 postings + 期初余额），
///   与 `BalanceEngine` 同一投影；需要历史时点时应由调用方传入该时点的交易快照。
public struct SavingsEngine: Sendable {
    public let goals: [SavingsGoal]
    public let allocations: [SavingsAllocation]
    public let accounts: [Account]
    public let accountTypes: [AccountType]
    public let transactions: [TransactionAggregate]
    public let calendar: ReportingCalendar

    public init(
        goals: [SavingsGoal],
        allocations: [SavingsAllocation] = [],
        accounts: [Account] = [],
        accountTypes: [AccountType] = [],
        transactions: [TransactionAggregate] = [],
        calendar: ReportingCalendar = .deviceDefault()
    ) {
        self.goals = goals
        self.allocations = allocations
        self.accounts = accounts
        self.accountTypes = accountTypes
        self.transactions = transactions
        self.calendar = calendar
    }

    // MARK: 目标视图

    /// 所有目标视图（按 `goals` 输入顺序；重复 ID 只取第一个）。
    public func goalViews() throws -> [SavingsGoalView] {
        let snapshot = try makeSnapshot()
        var seen = Set<UUID>()
        var result: [SavingsGoalView] = []
        for goal in goals where seen.insert(goal.id).inserted {
            result.append(try makeGoalView(goal: goal, snapshot: snapshot))
        }
        return result
    }

    /// 单个目标视图；目标不存在返回 nil。
    public func goalView(forGoalID goalID: UUID) throws -> SavingsGoalView? {
        guard let goal = goals.first(where: { $0.id == goalID }) else { return nil }
        let snapshot = try makeSnapshot()
        return try makeGoalView(goal: goal, snapshot: snapshot)
    }

    // MARK: 账户 earmark 汇总 / 资金缺口

    /// 所有账户的 earmark 汇总（按 `accounts` 输入顺序；重复 ID 只取第一个）。
    public func accountEarmarkSummaries() throws -> [AccountEarmarkSummary] {
        let snapshot = try makeSnapshot()
        return snapshot.orderedAccounts.compactMap { snapshot.accountSummaries[$0.id] }
    }

    /// 单个账户的 earmark 汇总；账户不存在返回 nil。
    public func accountEarmarkSummary(forAccountID accountID: UUID) throws -> AccountEarmarkSummary? {
        let snapshot = try makeSnapshot()
        return snapshot.accountSummaries[accountID]
    }

    /// 当前存在资金缺口的账户（按账户输入顺序）。
    public func fundingShortfalls() throws -> [SavingsFundingShortfall] {
        try accountEarmarkSummaries().compactMap { summary in
            guard summary.hasFundingShortfall else { return nil }
            return SavingsFundingShortfall(
                accountID: summary.accountID,
                accountName: summary.accountName,
                currencyCode: summary.currencyCode,
                currentBalanceMinor: summary.currentBalanceMinor,
                positiveBalanceMinor: summary.positiveBalanceMinor,
                earmarkedMinor: summary.earmarkedMinor,
                shortfallMinor: summary.fundingShortfallMinor,
                goalIDs: summary.goalIDs
            )
        }
    }

    /// 指定目标当前可新增分配的账户（仅同币种、资产性质、非系统、未归档；按账户输入顺序）。
    public func eligibleAccounts(forGoalID goalID: UUID) throws -> [SavingsEligibleAccount] {
        guard let goal = goals.first(where: { $0.id == goalID }) else { return [] }
        let snapshot = try makeSnapshot()
        let goalCurrency = goal.currencyCode.uppercased()
        return snapshot.orderedAccounts.compactMap { account in
            guard let summary = snapshot.accountSummaries[account.id],
                  summary.isEligibleForNewAllocation,
                  summary.currencyCode.uppercased() == goalCurrency else { return nil }
            return SavingsEligibleAccount(
                accountID: account.id,
                accountName: account.name,
                currencyCode: account.currencyCode,
                currentBalanceMinor: summary.currentBalanceMinor,
                positiveBalanceMinor: summary.positiveBalanceMinor,
                earmarkedMinor: summary.earmarkedMinor,
                availableMinor: summary.availableMinor,
                allocatableMinor: max(0, summary.availableMinor)
            )
        }
    }

    // MARK: 保存前校验

    /// 校验一笔新增分配（正金额）。通过后由 store 追加一条 `SavingsAllocation`；引擎不写库。
    ///
    /// 校验顺序：金额 > 0 -> 目标存在 -> 账户存在 -> 目标进行中 -> 同币种 -> 非系统 ->
    /// 资产性质（账户类型已知且为 `.asset`）-> 未归档 -> 金额 <= 可分配额度。
    public func validateNewAllocation(
        goalID: UUID,
        accountID: UUID,
        amountMinor: Int64
    ) throws -> SavingsAllocationValidation {
        guard amountMinor > 0 else { return .rejected(.nonPositiveAmount) }
        guard let goal = goals.first(where: { $0.id == goalID }) else {
            return .rejected(.goalNotFound(goalID))
        }
        guard let account = accounts.first(where: { $0.id == accountID }) else {
            return .rejected(.accountNotFound(accountID))
        }
        guard goal.status == .active else {
            return .rejected(.goalNotActive(goal.status))
        }
        guard goal.currencyCode.uppercased() == account.currencyCode.uppercased() else {
            return .rejected(.currencyMismatch(
                goalCurrency: goal.currencyCode.uppercased(),
                accountCurrency: account.currencyCode.uppercased()
            ))
        }
        if account.isSystem {
            return .rejected(.accountIsSystem(account.name))
        }
        guard let type = accountTypes.first(where: { $0.id == account.typeID }), type.nature == .asset else {
            return .rejected(.accountNotAsset(account.name))
        }
        if account.isArchived {
            return .rejected(.accountArchived(account.name))
        }

        let snapshot = try makeSnapshot()
        guard let summary = snapshot.accountSummaries[accountID] else {
            return .rejected(.accountNotFound(accountID))
        }
        let limit = max(0, summary.availableMinor)
        guard amountMinor <= limit else {
            return .rejected(.exceedsAvailable(requestedMinor: amountMinor, availableMinor: limit))
        }
        return .allowed(limitMinor: limit)
    }

    /// 校验一笔释放（以正金额传入，store 保存为负额）。允许对已关闭目标、归档账户释放历史 earmark。
    ///
    /// 校验顺序：金额 > 0 -> 目标存在 -> 账户存在 -> 金额 <= 该 `(goal, account)` 净已分配额。
    public func validateRelease(
        goalID: UUID,
        accountID: UUID,
        amountMinor: Int64
    ) throws -> SavingsAllocationValidation {
        guard amountMinor > 0 else { return .rejected(.nonPositiveAmount) }
        guard goals.contains(where: { $0.id == goalID }) else {
            return .rejected(.goalNotFound(goalID))
        }
        guard accounts.contains(where: { $0.id == accountID }) else {
            return .rejected(.accountNotFound(accountID))
        }
        let pairNet = try netAllocatedMinor(goalID: goalID, accountID: accountID)
        let limit = max(0, pairNet)
        guard amountMinor <= pairNet else {
            return .rejected(.exceedsEarmarked(requestedMinor: amountMinor, earmarkedMinor: limit))
        }
        return .allowed(limitMinor: limit)
    }

    // MARK: 关闭时的保留 / 释放计划

    /// 为给定目标生成保留/释放计划（纯计算，不修改任何数据）。
    ///
    /// - `.retain`：不产生负额记录，所有 earmark 原样保留。
    /// - `.release`：对每个净分配额 > 0 的 `(goal, account)` 生成一条负数 `SavingsAllocation`
    ///   （金额为 `-净额`），使该目标在所有账户上的净 earmark 归零；净额 <= 0 的账户不生成记录。
    ///   `occurredAt` 同时作为负额分配的发生时间与确定性 ID 的一部分。
    ///
    /// 本方法不校验目标状态；完成/归档/取消由 store 在用户明确选择后调用并落库。
    public func releasePlan(
        for goal: SavingsGoal,
        disposition: SavingsDisposition,
        occurredAt: Date = Date()
    ) throws -> SavingsReleasePlan {
        var perAccount: [UUID: Int64] = [:]
        for allocation in allocations where allocation.goalID == goal.id {
            perAccount[allocation.accountID] = try MoneyMath.add(
                perAccount[allocation.accountID] ?? 0,
                allocation.signedAmountMinor
            )
        }
        let order = accountOrderMap()
        let orderedAccountIDs = perAccount.keys.sorted { lhs, rhs in
            let li = order[lhs] ?? Int.max
            let ri = order[rhs] ?? Int.max
            if li != ri { return li < ri }
            return lhs.uuidString.lowercased() < rhs.uuidString.lowercased()
        }

        switch disposition {
        case .retain:
            return SavingsReleasePlan(
                goalID: goal.id,
                goalName: goal.name,
                goalStatus: goal.status,
                disposition: .retain,
                occurredAt: occurredAt,
                items: [],
                totalReleaseMinor: 0,
                allocations: []
            )
        case .release:
            let milliseconds = Int64((occurredAt.timeIntervalSince1970 * 1000).rounded())
            var items: [SavingsReleaseItem] = []
            var releaseAllocations: [SavingsAllocation] = []
            var total: Int64 = 0
            for accountID in orderedAccountIDs {
                let net = perAccount[accountID] ?? 0
                guard net > 0 else { continue }
                items.append(SavingsReleaseItem(
                    goalID: goal.id,
                    accountID: accountID,
                    netAllocatedMinor: net,
                    releaseAmountMinor: net
                ))
                total = try MoneyMath.add(total, net)
                let allocationID = DeterministicID.uuid(
                    "savingsRelease|\(goal.id.uuidString.lowercased())|\(accountID.uuidString.lowercased())|\(milliseconds)|\(net)"
                )
                releaseAllocations.append(SavingsAllocation(
                    id: allocationID,
                    goalID: goal.id,
                    accountID: accountID,
                    signedAmountMinor: -net,
                    occurredAt: occurredAt,
                    note: "释放储蓄目标「\(goal.name)」的 earmark"
                ))
            }
            return SavingsReleasePlan(
                goalID: goal.id,
                goalName: goal.name,
                goalStatus: goal.status,
                disposition: .release,
                occurredAt: occurredAt,
                items: items,
                totalReleaseMinor: total,
                allocations: releaseAllocations
            )
        }
    }

    /// 按目标 ID 生成关闭处置计划；目标不存在返回 nil。
    public func releasePlan(
        forGoalID goalID: UUID,
        disposition: SavingsDisposition,
        occurredAt: Date = Date()
    ) throws -> SavingsReleasePlan? {
        guard let goal = goals.first(where: { $0.id == goalID }) else { return nil }
        return try releasePlan(for: goal, disposition: disposition, occurredAt: occurredAt)
    }

    // MARK: 内部：快照与计算

    private struct PairKey: Hashable {
        let goalID: UUID
        let accountID: UUID
    }

    private struct Snapshot {
        let orderedAccounts: [Account]
        let accountsByID: [UUID: Account]
        let accountOrder: [UUID: Int]
        let goalsByID: [UUID: SavingsGoal]
        let balances: [UUID: Int64]
        let goalNet: [UUID: Int64]
        let accountNet: [UUID: Int64]
        let pairNet: [PairKey: Int64]
        let accountSummaries: [UUID: AccountEarmarkSummary]
    }

    private func makeSnapshot() throws -> Snapshot {
        var goalsByID: [UUID: SavingsGoal] = [:]
        for goal in goals where goalsByID[goal.id] == nil {
            goalsByID[goal.id] = goal
        }
        var accountTypesByID: [UUID: AccountType] = [:]
        for type in accountTypes where accountTypesByID[type.id] == nil {
            accountTypesByID[type.id] = type
        }
        var accountsByID: [UUID: Account] = [:]
        var orderedAccounts: [Account] = []
        var accountOrder: [UUID: Int] = [:]
        for account in accounts where accountsByID[account.id] == nil {
            accountsByID[account.id] = account
            accountOrder[account.id] = orderedAccounts.count
            orderedAccounts.append(account)
        }

        var goalNet: [UUID: Int64] = [:]
        var accountNet: [UUID: Int64] = [:]
        var pairNet: [PairKey: Int64] = [:]
        for allocation in allocations {
            goalNet[allocation.goalID] = try MoneyMath.add(
                goalNet[allocation.goalID] ?? 0,
                allocation.signedAmountMinor
            )
            accountNet[allocation.accountID] = try MoneyMath.add(
                accountNet[allocation.accountID] ?? 0,
                allocation.signedAmountMinor
            )
            let key = PairKey(goalID: allocation.goalID, accountID: allocation.accountID)
            pairNet[key] = try MoneyMath.add(pairNet[key] ?? 0, allocation.signedAmountMinor)
        }

        // 与 BalanceEngine 同一投影：期初余额 + 全部有效 postings；当前余额视为输入事实的完整集合。
        var balances: [UUID: Int64] = [:]
        balances.reserveCapacity(orderedAccounts.count)
        for account in orderedAccounts {
            balances[account.id] = try BalanceEngine.balance(
                for: account,
                transactions: transactions,
                at: .distantFuture,
                includeAtDate: true
            )
        }

        var summaries: [UUID: AccountEarmarkSummary] = [:]
        summaries.reserveCapacity(orderedAccounts.count)
        for account in orderedAccounts {
            let balance = balances[account.id] ?? 0
            let positive = max(0, balance)
            let earmarked = accountNet[account.id] ?? 0
            let available = try MoneyMath.subtract(positive, earmarked)
            let shortfall: Int64 = available < 0 ? try MoneyMath.negate(available) : 0
            let typeNature = accountTypesByID[account.typeID]?.nature
            let eligible = !account.isSystem && typeNature == .asset && !account.isArchived
            let goalIDs = pairNet
                .filter { $0.key.accountID == account.id && $0.value != 0 }
                .map(\.key.goalID)
                .sorted { $0.uuidString.lowercased() < $1.uuidString.lowercased() }
            summaries[account.id] = AccountEarmarkSummary(
                accountID: account.id,
                accountName: account.name,
                currencyCode: account.currencyCode,
                nature: typeNature,
                currentBalanceMinor: balance,
                positiveBalanceMinor: positive,
                earmarkedMinor: earmarked,
                availableMinor: available,
                fundingShortfallMinor: shortfall,
                isEligibleForNewAllocation: eligible,
                isSystem: account.isSystem,
                isArchived: account.isArchived,
                goalIDs: goalIDs
            )
        }

        return Snapshot(
            orderedAccounts: orderedAccounts,
            accountsByID: accountsByID,
            accountOrder: accountOrder,
            goalsByID: goalsByID,
            balances: balances,
            goalNet: goalNet,
            accountNet: accountNet,
            pairNet: pairNet,
            accountSummaries: summaries
        )
    }

    private func makeGoalView(goal: SavingsGoal, snapshot: Snapshot) throws -> SavingsGoalView {
        let net = snapshot.goalNet[goal.id] ?? 0
        let difference = try MoneyMath.subtract(goal.targetMinor, net)
        let remaining = max(0, difference)
        let excess: Int64 = difference < 0 ? try MoneyMath.negate(difference) : 0

        let pairRows = snapshot.pairNet.filter { $0.key.goalID == goal.id && $0.value != 0 }
        let sortedKeys = pairRows.keys.sorted { lhs, rhs in
            let li = snapshot.accountOrder[lhs.accountID] ?? Int.max
            let ri = snapshot.accountOrder[rhs.accountID] ?? Int.max
            if li != ri { return li < ri }
            let l = lhs.accountID.uuidString.lowercased()
            let r = rhs.accountID.uuidString.lowercased()
            if l != r { return l < r }
            return lhs.goalID.uuidString.lowercased() < rhs.goalID.uuidString.lowercased()
        }
        var earmarks: [SavingsGoalAccountEarmark] = []
        earmarks.reserveCapacity(sortedKeys.count)
        var shortfallAccountIDs: [UUID] = []
        for key in sortedKeys {
            let netOnAccount = pairRows[key] ?? 0
            let account = snapshot.accountsByID[key.accountID]
            let summary = snapshot.accountSummaries[key.accountID]
            let shortfall = summary?.fundingShortfallMinor ?? 0
            let affects = netOnAccount > 0 && shortfall > 0
            if affects { shortfallAccountIDs.append(key.accountID) }
            earmarks.append(SavingsGoalAccountEarmark(
                goalID: goal.id,
                accountID: key.accountID,
                accountName: account?.name,
                accountCurrencyCode: account?.currencyCode,
                netAllocatedMinor: netOnAccount,
                accountCurrentBalanceMinor: summary?.currentBalanceMinor,
                accountAvailableMinor: summary?.availableMinor,
                accountFundingShortfallMinor: shortfall,
                affectsFundingShortfall: affects
            ))
        }

        var allocatable: Int64 = 0
        if goal.status == .active {
            let goalCurrency = goal.currencyCode.uppercased()
            for account in snapshot.orderedAccounts {
                guard let summary = snapshot.accountSummaries[account.id],
                      summary.isEligibleForNewAllocation,
                      summary.currencyCode.uppercased() == goalCurrency else { continue }
                let value = max(0, summary.availableMinor)
                if value > 0 {
                    allocatable = try MoneyMath.add(allocatable, value)
                }
            }
        }

        return SavingsGoalView(
            goal: goal,
            targetMinor: goal.targetMinor,
            netAllocatedMinor: net,
            remainingMinor: remaining,
            excessMinor: excess,
            isReached: net >= goal.targetMinor,
            isOverTarget: net > goal.targetMinor,
            accountEarmarks: earmarks,
            fundingShortfallAccountIDs: shortfallAccountIDs,
            allocatableMinor: allocatable
        )
    }

    private func accountOrderMap() -> [UUID: Int] {
        var result: [UUID: Int] = [:]
        for (index, account) in accounts.enumerated() where result[account.id] == nil {
            result[account.id] = index
        }
        return result
    }

    private func netAllocatedMinor(goalID: UUID, accountID: UUID) throws -> Int64 {
        var total: Int64 = 0
        for allocation in allocations where allocation.goalID == goalID && allocation.accountID == accountID {
            total = try MoneyMath.add(total, allocation.signedAmountMinor)
        }
        return total
    }
}
