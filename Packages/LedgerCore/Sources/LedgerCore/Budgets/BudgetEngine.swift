import Foundation

// MARK: - 预算周期视图

/// 一个物化预算周期在给定交易事实集下的完整执行结果。
///
/// 所有金额均为带符号的最小货币单位整数；比率只用于展示，不参与账务写回。
/// 视图本身不持久化：历史事实（交易）或基础金额快照一旦变化，重新构造引擎即可重算。
public struct BudgetPeriodView: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID { period.id }

    /// 该视图对应的物化周期（含基础金额快照与 `previousPeriodKey`）。
    public let period: BudgetPeriod
    /// 周期所属预算计划（用于名称、币种、范围、阈值与结转开关）。
    public let plan: BudgetPlan

    /// 已使用：期间内本人 expense allocation 净额（含手续费；退款为负；可超额、可为负）。
    public let usageMinor: Int64
    /// 从上一相邻周期带入的正结转；无前驱 / 非相邻 / 前周期未启用结转时为 0。
    public let rolloverInMinor: Int64
    /// 可用额度 = 基础金额快照 + 滚入结转。
    public let availableMinor: Int64
    /// 剩余 = 可用额度 - 已使用（超额时可为负）。
    public let remainingMinor: Int64
    /// 超额值 = max(0, 已使用 - 可用额度)。
    public let overageMinor: Int64

    public init(
        period: BudgetPeriod,
        plan: BudgetPlan,
        usageMinor: Int64,
        rolloverInMinor: Int64,
        availableMinor: Int64,
        remainingMinor: Int64,
        overageMinor: Int64
    ) {
        self.period = period
        self.plan = plan
        self.usageMinor = usageMinor
        self.rolloverInMinor = rolloverInMinor
        self.availableMinor = availableMinor
        self.remainingMinor = remainingMinor
        self.overageMinor = overageMinor
    }

    /// 是否超额（已使用 > 可用额度）。
    public var isOverspent: Bool { overageMinor > 0 }

    /// 是否为负净支出（退款/冲回大于支出）。
    public var isNegativeUsage: Bool { usageMinor < 0 }

    /// 进度比例（未裁剪） = 已使用 / 可用额度；可用额度 <= 0 时比率无定义，返回 nil。
    /// 仅用于展示，金额判断一律使用整数。
    public var progressRatio: Decimal? {
        guard availableMinor > 0 else { return nil }
        return Decimal(usageMinor) / Decimal(availableMinor)
    }

    /// 进度条展示用比例，裁剪到 `[0, 1]`；负净支出为 0，超额为 1。
    public var clampedProgressRatio: Decimal {
        guard availableMinor > 0 else { return usageMinor > 0 ? 1 : 0 }
        if usageMinor <= 0 { return 0 }
        if usageMinor >= availableMinor { return 1 }
        return Decimal(usageMinor) / Decimal(availableMinor)
    }

    /// 进度（整数万分比，向零截断）：`usage * 10000 / available`；可用额度 <= 0 时为 nil。
    /// 例如 600/1000 -> 6000（60%）；1500/1000 -> 15000（150%）。
    public var progressBasisPoints: Int? {
        BudgetRatio.truncatedBasisPoints(numerator: usageMinor, denominator: availableMinor)
    }

    /// 生效阈值（整数万分比，去重升序；计划未配置时默认 `[10000]`）。
    public var thresholdBasisPoints: [Int] {
        BudgetEngine.normalizedThresholds(plan.thresholdBasisPoints)
    }

    /// 已触达阈值（以**可用额度**为基准，整数万分比判断，升序去重）。
    public var reachedThresholds: [Int] {
        BudgetEngine.reachedThresholds(
            usageMinor: usageMinor,
            availableMinor: availableMinor,
            thresholds: thresholdBasisPoints
        )
    }

    /// 已触达阈值对应的通知幂等键（同预算 + 周期 + 阈值唯一）。
    public var reachedThresholdDedupKeys: [String] {
        reachedThresholds.map {
            BudgetEngine.thresholdDedupKey(
                planID: plan.id,
                periodKey: period.key,
                thresholdBasisPoints: $0
            )
        }
    }

    /// 本周期按规则可带给下一相邻周期的正结转（仅作展示；真正是否承接由下一周期的
    /// `previousPeriodKey`、相邻性、范围一致与唯一后继规则决定）。
    /// 公式：启用结转时 `max(0, 可用额度 - max(0, 净支出))`，否则 0。
    public var rolloverOutMinor: Int64 {
        guard plan.rolloverEnabled else { return 0 }
        if usageMinor > 0 { return max(0, remainingMinor) }
        return max(0, availableMinor)
    }
}

// MARK: - 重叠校验结果

/// 两条预算计划因同币种 + 同范围 + 同周期类型且周期重叠而冲突。
public struct BudgetOverlapConflict: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String {
        "\(candidatePlanID.uuidString.lowercased())|\(existingPlanID.uuidString.lowercased())"
    }
    /// 被校验的计划（新计划 / 正在编辑的计划）。
    public let candidatePlanID: UUID
    public let candidatePlanName: String
    /// 与之冲突的既有计划。
    public let existingPlanID: UUID
    public let existingPlanName: String
    public let currencyCode: String
    /// nil = 总预算；非 nil = 分类预算（必须完全相同才冲突，父子分类允许并存）。
    public let categoryID: UUID?
    public let periodKind: BudgetPeriodKind
    /// 重叠区间 `[overlapStart, overlapEnd)`；`overlapEnd == nil` 表示一端无结束边界。
    public let overlapStart: Date
    public let overlapEnd: Date?

    public init(
        candidatePlanID: UUID,
        candidatePlanName: String,
        existingPlanID: UUID,
        existingPlanName: String,
        currencyCode: String,
        categoryID: UUID?,
        periodKind: BudgetPeriodKind,
        overlapStart: Date,
        overlapEnd: Date?
    ) {
        self.candidatePlanID = candidatePlanID
        self.candidatePlanName = candidatePlanName
        self.existingPlanID = existingPlanID
        self.existingPlanName = existingPlanName
        self.currencyCode = currencyCode
        self.categoryID = categoryID
        self.periodKind = periodKind
        self.overlapStart = overlapStart
        self.overlapEnd = overlapEnd
    }

    /// 面向用户的中文冲突说明。
    public var message: String {
        let scope = categoryID == nil ? "总预算" : "分类预算"
        return "预算「\(candidatePlanName)」与「\(existingPlanName)」在 \(currencyCode) \(scope) 的\(periodKind.title)周期重叠；同币种、同范围、同周期类型不允许重叠。"
    }
}

// MARK: - 内部数学

/// 仅用于展示比率/进度的整数或精确十进制运算，不参与账务金额写回。
enum BudgetRatio {
    /// `numerator * 10000 / denominator`，向零截断；分母为 0 返回 nil。
    /// 优先使用纯整数运算；只有金额乘 10000 溢出 Int64 时才退回精确 Decimal（非浮点）。
    static func truncatedBasisPoints(numerator: Int64, denominator: Int64) -> Int? {
        guard denominator != 0 else { return nil }
        let (product, overflow) = numerator.multipliedReportingOverflow(by: 10000)
        if !overflow {
            let quotient = product / denominator
            if let value = Int(exactly: quotient) { return value }
        }
        let decimal = Decimal(numerator) * Decimal(10000) / Decimal(denominator)
        let maximum = Decimal(Int.max)
        let minimum = Decimal(Int.min)
        if decimal >= maximum { return Int.max }
        if decimal <= minimum { return Int.min }
        return Int(truncating: NSDecimalNumber(decimal: decimal))
    }
}

// MARK: - 预算引擎

/// 预算执行 / 结转 / 阈值 / 重叠校验引擎（纯 Swift，不依赖 SwiftData）。
///
/// 口径（与 PRD §10、ARCHITECTURE §6 一致）：
/// - 已使用 = 期间 `[startAt, endAt)` 内、该计划币种与分类范围（一级含全部后代）的
///   **expense allocation 净额**。计入支出、退款（负额）、个人分账的本人份额、转账手续费
///   （同一聚合中的独立 expense allocation）；不计入转账本金、余额校准、分账结算、收入、
///   他人份额与其它币种。已归档分类的历史分配照常计入。
/// - 可用 = 周期基础金额快照 + 滚入结转；剩余 = 可用 - 已使用；超额 = max(0, 已使用 - 可用)。
/// - 结转 = 前一相邻周期启用结转时 `max(0, 前可用 - max(0, 前净支出))`，否则 0。
///   链路由 `previousPeriodKey` 与事实动态派生：每条前驱周期最多向一个后继周期结转，
///   不存储累计结转额，因此历史修改/删除/回填后重算不会重复结转。
/// - 计划编辑不回溯已物化周期的 `baseMinorSnapshot`；显式调整某期基础金额属于 store 操作：
///   修改传入的 `periods` 中对应周期的 `baseMinorSnapshot` 后重新构造引擎即可。
public struct BudgetEngine: Sendable {
    public let plans: [BudgetPlan]
    public let periods: [BudgetPeriod]
    public let transactions: [TransactionAggregate]
    public let categories: [Category]
    /// 预算口径按 allocation 的币种/分类归集，不按账户筛选；账户列表保留以统一投影输入，
    /// 并为 store 校验账户存在性等提供上下文（归档账户的历史支出仍计入）。
    public let accounts: [Account]
    public let accountTypes: [AccountType]
    public let calendar: ReportingCalendar

    public init(
        plans: [BudgetPlan],
        periods: [BudgetPeriod] = [],
        transactions: [TransactionAggregate] = [],
        categories: [Category] = [],
        accounts: [Account] = [],
        accountTypes: [AccountType] = [],
        calendar: ReportingCalendar = .deviceDefault()
    ) {
        self.plans = plans
        self.periods = periods
        self.transactions = transactions
        self.categories = categories
        self.accounts = accounts
        self.accountTypes = accountTypes
        self.calendar = calendar
    }

    // MARK: 周期物化

    /// 物化周期并返回完整周期集合（保留已有周期快照原样 + 新生成周期）。
    ///
    /// - monthly：自 `plan.startAt` 起逐月生成，含覆盖 `through` 的月份，且只生成完整落在
    ///   `plan.endAt`（若设置，排他上界）内的月份；即 `period.startAt <= through` 且
    ///   `period.endAt <= plan.endAt`。锚点从 `plan.startAt` 逐月相加（月末锚点不漂移）。
    /// - custom：生成单个 `[plan.startAt, plan.endAt)` 周期（`startAt <= through` 且 `endAt > startAt`）。
    /// - 已有相同 `BudgetPeriodKey` 的周期不会被覆盖或改写（快照不可变）；新周期基础金额取
    ///   当前 `plan.baseMinor`，`createdAt` 取 `plan.updatedAt` 以保证纯函数输出确定性。
    /// - `active == false` 的计划不生成新周期，但其既有周期仍可作为其它新周期的前驱参与链接。
    /// - 新周期的 `previousPeriodKey`：在所有周期（已有 + 本次新生成）中寻找
    ///   `endAt == 新周期.startAt`、同币种、同 `categoryID`（nil=总预算）、同 `periodKind`
    ///   的前一相邻周期，优先同 plan；同 plan 有多个候选取最近开始者；跨 plan 候选取
    ///   最近开始者，再按 key 字典序。无候选则为 nil（不结转）。
    public func materialize(through: Date) -> [BudgetPeriod] {
        Self.materialize(
            plans: plans,
            existingPeriods: periods,
            through: through,
            calendar: calendar
        )
    }

    /// 纯静态物化入口，供 store 在不构造引擎时调用。
    public static func materialize(
        plans: [BudgetPlan],
        existingPeriods: [BudgetPeriod] = [],
        through: Date,
        calendar: ReportingCalendar
    ) -> [BudgetPeriod] {
        let plansByID = Self.plansByID(plans)

        // 第一阶段：生成全部新周期（先不链接），避免计划输入顺序影响跨 plan 前驱发现。
        var knownKeys = Set(existingPeriods.map(\.key))
        var newPeriods: [BudgetPeriod] = []
        for plan in plans where plan.active {
            for candidate in generatedPeriods(for: plan, through: through, calendar: calendar) {
                guard knownKeys.insert(candidate.key).inserted else { continue }
                newPeriods.append(candidate)
            }
        }

        // 第二阶段：为新周期链接前一相邻周期。
        let all = existingPeriods + newPeriods
        var linked: [BudgetPeriod] = []
        linked.reserveCapacity(newPeriods.count)
        for period in newPeriods {
            var copy = period
            copy.previousPeriodKey = previousPeriodLink(for: period, among: all, plansByID: plansByID)
            linked.append(copy)
        }

        return (existingPeriods + linked).sorted(by: periodSort)
    }

    /// 按计划生成候选周期（不查重、不链接）。
    static func generatedPeriods(
        for plan: BudgetPlan,
        through: Date,
        calendar: ReportingCalendar
    ) -> [BudgetPeriod] {
        let createdAt = plan.updatedAt
        switch plan.periodKind {
        case .custom:
            guard let endAt = plan.endAt, endAt > plan.startAt, plan.startAt <= through else { return [] }
            return [makePeriod(plan: plan, startAt: plan.startAt, endAt: endAt, createdAt: createdAt)]
        case .monthly:
            var result: [BudgetPeriod] = []
            var index = 0
            while index < 1_000_000 {
                let startAt = calendar.addingMonths(index, to: plan.startAt)
                if startAt > through { break }
                let endAt = calendar.addingMonths(index + 1, to: plan.startAt)
                guard endAt > startAt else { break }
                if let planEnd = plan.endAt, endAt > planEnd { break }
                result.append(makePeriod(plan: plan, startAt: startAt, endAt: endAt, createdAt: createdAt))
                index += 1
            }
            return result
        }
    }

    private static func makePeriod(
        plan: BudgetPlan,
        startAt: Date,
        endAt: Date,
        createdAt: Date
    ) -> BudgetPeriod {
        BudgetPeriod(
            id: BudgetPeriodKey.uuid(planID: plan.id, startAt: startAt),
            planID: plan.id,
            startAt: startAt,
            endAt: endAt,
            baseMinorSnapshot: plan.baseMinor,
            previousPeriodKey: nil,
            createdAt: createdAt
        )
    }

    private static func previousPeriodLink(
        for period: BudgetPeriod,
        among all: [BudgetPeriod],
        plansByID: [UUID: BudgetPlan]
    ) -> String? {
        // 同 plan 的相邻前驱优先（同一计划内 scope/币种/类型天然一致）。
        let samePlan = all.filter {
            $0.key != period.key && $0.planID == period.planID && $0.endAt == period.startAt
        }
        if let chosen = samePlan.sorted(by: preferredPredecessor).first {
            return chosen.key
        }
        // 跨 plan：要求同币种、同范围、同周期类型，且前驱计划存在。
        guard let plan = plansByID[period.planID] else { return nil }
        let crossPlan = all.filter { candidate in
            guard candidate.key != period.key, candidate.endAt == period.startAt else { return false }
            guard candidate.planID != period.planID, let candidatePlan = plansByID[candidate.planID] else { return false }
            return sameBudgetScope(plan, candidatePlan)
        }
        return crossPlan.sorted(by: preferredPredecessor).first?.key
    }

    /// 最近开始者优先；同开始时刻按 key 字典序稳定排序（确定性）。
    private static func preferredPredecessor(_ lhs: BudgetPeriod, _ rhs: BudgetPeriod) -> Bool {
        if lhs.startAt != rhs.startAt { return lhs.startAt > rhs.startAt }
        return lhs.key < rhs.key
    }

    static func periodSort(_ lhs: BudgetPeriod, _ rhs: BudgetPeriod) -> Bool {
        if lhs.startAt != rhs.startAt { return lhs.startAt < rhs.startAt }
        let l = lhs.planID.uuidString.lowercased()
        let r = rhs.planID.uuidString.lowercased()
        if l != r { return l < r }
        return lhs.key < rhs.key
    }

    // MARK: 视图与查询

    /// 所有可解析计划（`planID` 命中 `plans`）的周期视图，按 `(startAt, planID, key)` 升序。
    /// 计划已不存在的周期快照被跳过；重复 key 的周期只取输入中第一个。
    public func periodViews() throws -> [BudgetPeriodView] {
        try periodViews(filter: { _ in true })
    }

    /// 某个计划的历史周期视图（按开始时间升序）。
    public func periodViews(forPlanID planID: UUID) throws -> [BudgetPeriodView] {
        try periodViews(filter: { $0.planID == planID })
    }

    /// 与 `range` 有交集的周期视图：`period.startAt < range.end && range.start < period.endAt`。
    /// 非法范围（`start >= end`）返回空数组。
    public func periodViews(overlapping range: DateRange) throws -> [BudgetPeriodView] {
        guard range.isValid else { return [] }
        return try periodViews(filter: { $0.startAt < range.end && range.start < $0.endAt })
    }

    /// 完整落在 `range` 内的周期视图：`range.start <= period.startAt && period.endAt <= range.end`。
    /// 非法范围（`start >= end`）返回空数组。
    public func periodViews(containedIn range: DateRange) throws -> [BudgetPeriodView] {
        guard range.isValid else { return [] }
        return try periodViews(filter: { range.start <= $0.startAt && $0.endAt <= range.end })
    }

    /// 按 `BudgetPeriod.id` 查询单个周期视图。
    public func periodView(forPeriodID periodID: UUID) throws -> BudgetPeriodView? {
        guard let period = Self.uniqueSortedPeriods(periods).first(where: { $0.id == periodID }) else { return nil }
        var context = makeContext()
        return try buildView(for: period, context: &context)
    }

    /// 按 `BudgetPeriod.key`（`planID|startAtMillis`）查询单个周期视图。
    public func periodView(forKey key: String) throws -> BudgetPeriodView? {
        let context = makeContext()
        guard let period = context.periodsByKey[key] else { return nil }
        var mutableContext = context
        return try buildView(for: period, context: &mutableContext)
    }

    /// 查询某计划在指定时刻所属的周期视图（`startAt <= date < endAt`）。重叠的异常数据取
    /// 排序后的第一个周期。
    public func periodView(forPlanID planID: UUID, containing date: Date) throws -> BudgetPeriodView? {
        guard let period = Self.uniqueSortedPeriods(periods).first(where: {
            $0.planID == planID && $0.startAt <= date && date < $0.endAt
        }) else { return nil }
        var context = makeContext()
        return try buildView(for: period, context: &context)
    }

    /// 单独计算某周期的已使用金额；计划缺失时返回 nil。
    /// 等价于 `periodView(forPeriodID: period.id)?.usageMinor`。
    public func usageMinor(for period: BudgetPeriod) throws -> Int64? {
        guard let plan = plans.first(where: { $0.id == period.planID }) else { return nil }
        let parentMap = Self.categoryParentMap(categories)
        return try Self.expenseUsageMinor(
            plan: plan,
            period: period,
            transactions: transactions,
            parentMap: parentMap
        )
    }

    private func periodViews(
        filter: (BudgetPeriod) -> Bool
    ) throws -> [BudgetPeriodView] {
        let ordered = Self.uniqueSortedPeriods(periods).filter(filter)
        var context = makeContext()
        var result: [BudgetPeriodView] = []
        result.reserveCapacity(ordered.count)
        for period in ordered {
            if let view = try buildView(for: period, context: &context) {
                result.append(view)
            }
        }
        return result
    }

    // MARK: 重叠校验（存储层可调用）

    /// 两条计划是否冲突：同币种 + 同 `categoryID`（nil 仅与 nil 冲突）+ 同 `periodKind`
    /// 且各自实际周期覆盖范围重叠。父子分类（不同 categoryID）允许并存。
    ///
    /// 周期覆盖范围：
    /// - monthly 无 `endAt`：从 `startAt` 起无限延伸；
    /// - monthly 有 `endAt`：只覆盖完整落在 `endAt` 之前的月份（与物化一致，月末非整月不算）；
    /// - custom：`[startAt, endAt)`，两端不足则视为无有效周期（不产生冲突）。
    public static func overlapConflict(
        between lhs: BudgetPlan,
        and rhs: BudgetPlan,
        calendar: ReportingCalendar
    ) -> BudgetOverlapConflict? {
        guard lhs.currencyCode.uppercased() == rhs.currencyCode.uppercased() else { return nil }
        guard lhs.categoryID == rhs.categoryID else { return nil }
        guard lhs.periodKind == rhs.periodKind else { return nil }
        guard let left = coverage(of: lhs, calendar: calendar),
              let right = coverage(of: rhs, calendar: calendar),
              let overlap = left.overlap(with: right) else { return nil }
        return BudgetOverlapConflict(
            candidatePlanID: lhs.id,
            candidatePlanName: lhs.name,
            existingPlanID: rhs.id,
            existingPlanName: rhs.name,
            currencyCode: lhs.currencyCode.uppercased(),
            categoryID: lhs.categoryID,
            periodKind: lhs.periodKind,
            overlapStart: overlap.start,
            overlapEnd: overlap.end
        )
    }

    /// 校验候选计划与既有计划列表的冲突；与候选同 `id` 的计划视为自身，不报告；
    /// `ignoringPlanIDs` 供 store 在编辑场景排除被编辑的旧记录。结果按既有计划输入顺序返回。
    public static func overlapConflicts(
        for candidate: BudgetPlan,
        existingPlans: [BudgetPlan],
        ignoringPlanIDs: Set<UUID> = [],
        calendar: ReportingCalendar
    ) -> [BudgetOverlapConflict] {
        var result: [BudgetOverlapConflict] = []
        for existing in existingPlans {
            if existing.id == candidate.id || ignoringPlanIDs.contains(existing.id) { continue }
            if let conflict = overlapConflict(between: candidate, and: existing, calendar: calendar) {
                result.append(conflict)
            }
        }
        return result
    }

    /// 校验一组计划中两两是否存在冲突（i < j，候选视为较后者）；同 id 视为同一条记录跳过。
    public static func overlapConflicts(
        among plans: [BudgetPlan],
        calendar: ReportingCalendar
    ) -> [BudgetOverlapConflict] {
        guard plans.count > 1 else { return [] }
        var result: [BudgetOverlapConflict] = []
        for i in 0..<(plans.count - 1) {
            for j in (i + 1)..<plans.count where plans[i].id != plans[j].id {
                if let conflict = overlapConflict(between: plans[j], and: plans[i], calendar: calendar) {
                    result.append(conflict)
                }
            }
        }
        return result
    }

    /// 实例便捷入口：用引擎持有的计划列表校验候选计划。
    public func overlapConflicts(
        for candidate: BudgetPlan,
        ignoringPlanIDs: Set<UUID> = []
    ) -> [BudgetOverlapConflict] {
        Self.overlapConflicts(
            for: candidate,
            existingPlans: plans,
            ignoringPlanIDs: ignoringPlanIDs,
            calendar: calendar
        )
    }

    /// 没有重叠冲突时为 true，供 store 在保存前快速判断。
    public func canCreateBudget(_ candidate: BudgetPlan, ignoringPlanIDs: Set<UUID> = []) -> Bool {
        overlapConflicts(for: candidate, ignoringPlanIDs: ignoringPlanIDs).isEmpty
    }

    // MARK: 阈值（整数 basis points）

    /// 默认阈值：100%（10000 万分比）。与超额提醒共用同一 dedup 维度。
    public static let defaultThresholdBasisPoints: [Int] = [10000]

    /// 规范化阈值：仅保留正数、去重、升序；为空时回退默认 `[10000]`。
    public static func normalizedThresholds(_ thresholds: [Int]) -> [Int] {
        let positive = thresholds.filter { $0 > 0 }
        let source = positive.isEmpty ? defaultThresholdBasisPoints : positive
        return Array(Set(source)).sorted()
    }

    /// 单个阈值是否触达：`usage / available >= thresholdBasisPoints / 10000`，
    /// 即整数交叉相乘 `usage * 10000 >= available * thresholdBasisPoints`。
    ///
    /// 边界口径：
    /// - 可用额度 `> 0`、已使用 `<= 0`：未触达（负净支出不会触达阈值）。
    /// - 可用额度 `<= 0`、已使用 `> 0`：视为触达全部正阈值（超额）。
    /// - 可用额度 `<= 0`、已使用 `<= 0`：不触达（避免 0/0 产生无意义提醒）。
    /// - 非正阈值一律忽略。
    public static func meetsThreshold(
        usageMinor: Int64,
        availableMinor: Int64,
        thresholdBasisPoints: Int
    ) -> Bool {
        guard thresholdBasisPoints > 0 else { return false }
        guard availableMinor > 0 else { return usageMinor > 0 }
        guard usageMinor > 0 else { return false }
        let (lhs, lhsOverflow) = usageMinor.multipliedReportingOverflow(by: 10000)
        let (rhs, rhsOverflow) = availableMinor.multipliedReportingOverflow(by: Int64(thresholdBasisPoints))
        if !lhsOverflow && !rhsOverflow { return lhs >= rhs }
        // 乘 10000 溢出时退回精确十进制整数比较（Decimal 为十进制精确表示，非二进制浮点）。
        return Decimal(usageMinor) * 10000 >= Decimal(availableMinor) * Decimal(thresholdBasisPoints)
    }

    /// 返回已触达阈值（升序去重，仅包含传入/计划配置的正阈值；空则按默认 `[10000]`）。
    public static func reachedThresholds(
        usageMinor: Int64,
        availableMinor: Int64,
        thresholds: [Int] = [10000]
    ) -> [Int] {
        normalizedThresholds(thresholds).filter {
            meetsThreshold(usageMinor: usageMinor, availableMinor: availableMinor, thresholdBasisPoints: $0)
        }
    }

    /// 预算阈值通知幂等键：`预算 + 周期 + 阈值` 唯一；10000 与超额提醒共用。
    public static func thresholdDedupKey(
        planID: UUID,
        periodKey: String,
        thresholdBasisPoints: Int
    ) -> String {
        "budgetThreshold|\(planID.uuidString.lowercased())|\(periodKey)|\(thresholdBasisPoints)"
    }

    // MARK: 内部：上下文与计算

    private struct ViewContext {
        let plansByID: [UUID: BudgetPlan]
        let periodsByKey: [String: BudgetPeriod]
        let parentMap: [UUID: UUID]
        let successorsByPreviousKey: [String: [BudgetPeriod]]
        var cache: [String: BudgetPeriodView] = [:]
        var visiting: Set<String> = []
    }

    private func makeContext() -> ViewContext {
        let plansByID = Self.plansByID(plans)
        let ordered = Self.uniqueSortedPeriods(periods)
        var periodsByKey: [String: BudgetPeriod] = [:]
        var successors: [String: [BudgetPeriod]] = [:]
        for period in ordered {
            periodsByKey[period.key] = period
            if let previous = period.previousPeriodKey {
                successors[previous, default: []].append(period)
            }
        }
        return ViewContext(
            plansByID: plansByID,
            periodsByKey: periodsByKey,
            parentMap: Self.categoryParentMap(categories),
            successorsByPreviousKey: successors
        )
    }

    private func buildView(
        for period: BudgetPeriod,
        context: inout ViewContext
    ) throws -> BudgetPeriodView? {
        let canonicalPeriod = context.periodsByKey[period.key] ?? period
        if let cached = context.cache[canonicalPeriod.key] { return cached }
        guard let plan = context.plansByID[canonicalPeriod.planID] else { return nil }
        guard !context.visiting.contains(canonicalPeriod.key) else { return nil }
        context.visiting.insert(canonicalPeriod.key)
        defer { context.visiting.remove(canonicalPeriod.key) }

        let usage = try Self.expenseUsageMinor(
            plan: plan,
            period: canonicalPeriod,
            transactions: transactions,
            parentMap: context.parentMap
        )

        var rollover: Int64 = 0
        if let previousKey = canonicalPeriod.previousPeriodKey,
           !context.visiting.contains(previousKey),
           let previous = context.periodsByKey[previousKey],
           previous.endAt == canonicalPeriod.startAt,
           let previousPlan = context.plansByID[previous.planID],
           Self.sameBudgetScope(previousPlan, plan),
           previousPlan.rolloverEnabled {
            // 防重复结转：一个前驱周期最多只向一个后继结转（按同 plan 优先、开始时间早、key 升序选唯一承接者）。
            let successors = context.successorsByPreviousKey[previousKey] ?? []
            let canonicalSuccessor = Self.canonicalRolloverSuccessor(
                predecessor: previous,
                predecessorPlan: previousPlan,
                successors: successors,
                plansByID: context.plansByID
            )
            if canonicalSuccessor?.key == canonicalPeriod.key,
               let previousView = try buildView(for: previous, context: &context) {
                let cappedUsage = max(0, previousView.usageMinor)
                let leftover = try MoneyMath.subtract(previousView.availableMinor, cappedUsage)
                rollover = max(0, leftover)
            }
        }

        let available = try MoneyMath.add(canonicalPeriod.baseMinorSnapshot, rollover)
        let remaining = try MoneyMath.subtract(available, usage)
        let overage: Int64
        if remaining < 0 {
            overage = try MoneyMath.negate(remaining)
        } else {
            overage = 0
        }

        let view = BudgetPeriodView(
            period: canonicalPeriod,
            plan: plan,
            usageMinor: usage,
            rolloverInMinor: rollover,
            availableMinor: available,
            remainingMinor: remaining,
            overageMinor: overage
        )
        context.cache[canonicalPeriod.key] = view
        return view
    }

    /// 前驱周期唯一承接者选择：优先前驱所属 plan 的相邻后继；其次开始时间早者；再按 key。
    private static func canonicalRolloverSuccessor(
        predecessor: BudgetPeriod,
        predecessorPlan: BudgetPlan,
        successors: [BudgetPeriod],
        plansByID: [UUID: BudgetPlan]
    ) -> BudgetPeriod? {
        let valid = successors.filter { successor in
            guard successor.key != predecessor.key,
                  successor.startAt == predecessor.endAt,
                  successor.endAt > successor.startAt,
                  let successorPlan = plansByID[successor.planID] else { return false }
            return sameBudgetScope(predecessorPlan, successorPlan)
        }
        return valid.sorted { lhs, rhs in
            let leftSame = lhs.planID == predecessor.planID
            let rightSame = rhs.planID == predecessor.planID
            if leftSame != rightSame { return leftSame }
            if lhs.startAt != rhs.startAt { return lhs.startAt < rhs.startAt }
            return lhs.key < rhs.key
        }.first
    }

    /// 同币种（大小写不敏感）+ 同范围 + 同周期类型。
    static func sameBudgetScope(_ lhs: BudgetPlan, _ rhs: BudgetPlan) -> Bool {
        lhs.currencyCode.uppercased() == rhs.currencyCode.uppercased()
            && lhs.categoryID == rhs.categoryID
            && lhs.periodKind == rhs.periodKind
    }

    private static func plansByID(_ plans: [BudgetPlan]) -> [UUID: BudgetPlan] {
        var result: [UUID: BudgetPlan] = [:]
        result.reserveCapacity(plans.count)
        for plan in plans where result[plan.id] == nil {
            result[plan.id] = plan
        }
        return result
    }

    private static func uniqueSortedPeriods(_ periods: [BudgetPeriod]) -> [BudgetPeriod] {
        var seen = Set<String>()
        var unique: [BudgetPeriod] = []
        unique.reserveCapacity(periods.count)
        for period in periods where seen.insert(period.key).inserted {
            unique.append(period)
        }
        return unique.sorted(by: periodSort)
    }

    /// 分类父级映射；重复 id 取第一个。
    static func categoryParentMap(_ categories: [Category]) -> [UUID: UUID] {
        var result: [UUID: UUID] = [:]
        result.reserveCapacity(categories.count)
        for category in categories where result[category.id] == nil {
            result[category.id] = category.parentID
        }
        return result
    }

    /// 分配分类是否落在预算范围内：`scopeID == nil` 为总预算（全部）；否则沿父链向上找到
    /// scope（含自身，任意层级）。已归档分类不排除；父链缺失/成环时安全终止。
    static func categoryMatches(
        categoryID: UUID,
        scopeID: UUID?,
        parentMap: [UUID: UUID]
    ) -> Bool {
        guard let scopeID else { return true }
        var cursor: UUID? = categoryID
        var visited = Set<UUID>()
        while let current = cursor {
            if current == scopeID { return true }
            guard visited.insert(current).inserted else { break }
            cursor = parentMap[current]
        }
        return false
    }

    /// 预算已使用核心：对期间内有效交易中、符合币种/范围/纳入类型的 expense allocations 求和。
    ///
    /// 纳入的交易类型：
    /// - expense：正常支出（含拆分）；负额 expense allocation 视为冲回，照常计入；
    /// - refund：支出退款（expense 方向负额）；收入冲回是 income 方向，天然排除；
    /// - sharedExpense：仅本人份额以 expense allocation 记录，他人份额在应收/应付 posting 中，天然排除；
    /// - transfer：仅手续费作为独立 expense allocation 记录；转账本金无 allocation，天然排除。
    /// 明确排除 income / adjustment / sharedSettlement 等类型的任何分配（防御异常数据）。
    static func expenseUsageMinor(
        plan: BudgetPlan,
        period: BudgetPeriod,
        transactions: [TransactionAggregate],
        parentMap: [UUID: UUID]
    ) throws -> Int64 {
        let currency = plan.currencyCode.uppercased()
        var total: Int64 = 0
        for transaction in transactions {
            guard transaction.deletedAt == nil else { continue }
            guard transaction.occurredAt >= period.startAt, transaction.occurredAt < period.endAt else { continue }
            switch transaction.kind {
            case .expense, .refund, .sharedExpense, .transfer:
                break
            case .income, .adjustment, .sharedSettlement:
                continue
            }
            for allocation in transaction.allocations where allocation.direction == .expense {
                guard allocation.currencyCode.uppercased() == currency else { continue }
                guard categoryMatches(
                    categoryID: allocation.categoryID,
                    scopeID: plan.categoryID,
                    parentMap: parentMap
                ) else { continue }
                total = try MoneyMath.add(total, allocation.signedAmountMinor)
            }
        }
        return total
    }

    // MARK: 内部：计划覆盖范围与重叠

    private struct PlanCoverage {
        let start: Date
        let end: Date?

        func overlap(with other: PlanCoverage) -> (start: Date, end: Date?)? {
            let lower = max(start, other.start)
            let upper: Date?
            if let end, let otherEnd = other.end {
                upper = min(end, otherEnd)
            } else {
                upper = end ?? other.end
            }
            if let upper, !(lower < upper) { return nil }
            return (lower, upper)
        }
    }

    /// 计划实际覆盖范围（与物化口径一致）。无有效周期返回 nil。
    private static func coverage(of plan: BudgetPlan, calendar: ReportingCalendar) -> PlanCoverage? {
        switch plan.periodKind {
        case .custom:
            guard let endAt = plan.endAt, endAt > plan.startAt else { return nil }
            return PlanCoverage(start: plan.startAt, end: endAt)
        case .monthly:
            guard let endAt = plan.endAt else {
                return PlanCoverage(start: plan.startAt, end: nil)
            }
            guard endAt > plan.startAt else { return nil }
            var lastEnd: Date?
            var index = 1
            while index <= 1_000_000 {
                let boundary = calendar.addingMonths(index, to: plan.startAt)
                guard boundary > plan.startAt else { break }
                if boundary > endAt { break }
                lastEnd = boundary
                index += 1
            }
            guard let lastEnd else { return nil }
            return PlanCoverage(start: plan.startAt, end: lastEnd)
        }
    }
}
