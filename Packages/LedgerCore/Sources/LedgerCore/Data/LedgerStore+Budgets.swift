import Foundation

extension LedgerStore {
    // MARK: - Engine construction

    func makeBudgetEngine(
        plans: [BudgetPlan]? = nil,
        periods: [BudgetPeriod]? = nil,
        transactions: [TransactionAggregate]? = nil
    ) -> BudgetEngine {
        BudgetEngine(
            plans: plans ?? projection.budgetPlans,
            periods: periods ?? projection.budgetPeriods,
            transactions: transactions ?? projection.transactions,
            categories: projection.categories,
            accounts: projection.accounts,
            accountTypes: projection.accountTypes,
            calendar: projection.calendar
        )
    }

    /// 校验并规范化预算计划（不提交）。返回规范后的 candidate 与重叠冲突列表。
    private func normalizedBudgetPlan(_ input: BudgetPlan, existing: BudgetPlan?, now: Date) throws -> BudgetPlan {
        var candidate = input
        candidate.name = try validateName(candidate.name, label: "预算", maxLength: 50)
        guard CurrencyCatalog.currency(for: candidate.currencyCode) != nil else {
            throw LedgerStoreError.invalidInput("预算币种不受支持")
        }
        candidate.currencyCode = candidate.currencyCode.uppercased()
        guard candidate.baseMinor > 0 else {
            throw LedgerStoreError.invalidInput("预算基准金额必须大于 0")
        }
        if let categoryID = candidate.categoryID {
            guard let category = projection.categoriesByID[categoryID] else {
                throw LedgerStoreError.invalidInput("预算分类不存在")
            }
            guard category.direction == .expense else {
                throw LedgerStoreError.invalidInput("分类预算只能选择支出分类")
            }
            if category.archived && existing?.categoryID != categoryID {
                throw LedgerStoreError.invalidInput("分类“\(category.name)”已归档，不能新建预算")
            }
        }
        let calendar = projection.calendar
        switch candidate.periodKind {
        case .monthly:
            candidate.startAt = calendar.startOfMonth(containing: candidate.startAt)
            if let endAt = candidate.endAt {
                guard endAt > candidate.startAt else {
                    throw LedgerStoreError.invalidInput("预算结束时间必须晚于开始时间")
                }
            }
        case .custom:
            guard let endAt = candidate.endAt else {
                throw LedgerStoreError.invalidInput("自定义周期预算必须设置结束时间")
            }
            candidate.startAt = calendar.startOfDay(candidate.startAt)
            candidate.endAt = calendar.startOfDay(endAt)
            guard let end = candidate.endAt, end > candidate.startAt else {
                throw LedgerStoreError.invalidInput("自定义周期结束日期必须晚于开始日期")
            }
        }
        candidate.thresholdBasisPoints = BudgetEngine.normalizedThresholds(candidate.thresholdBasisPoints)
        if candidate.thresholdBasisPoints.contains(where: { $0 > 1_000_000 }) {
            throw LedgerStoreError.invalidInput("预算提醒阈值设置过大")
        }
        let eligibleExisting = projection.budgetPlans.filter { $0.id != existing?.id }
        let conflicts = BudgetEngine.overlapConflicts(
            for: candidate,
            existingPlans: eligibleExisting,
            ignoringPlanIDs: [],
            calendar: calendar
        )
        if let conflict = conflicts.first {
            throw LedgerStoreError.invalidInput(conflict.message)
        }
        if existing == nil && projection.budgetPlans.contains(where: { $0.id == candidate.id }) {
            throw LedgerStoreError.invalidInput("预算 ID 已存在，请重试")
        }
        candidate.createdAt = existing?.createdAt ?? now
        candidate.updatedAt = now
        return candidate
    }

    // MARK: - Plan CRUD

    @discardableResult
    public func createBudgetPlan(_ plan: BudgetPlan) async throws -> BudgetPlan {
        let now = nowProvider()
        var candidate = plan
        if candidate.id == UUID() { candidate.id = UUID() }
        candidate = try normalizedBudgetPlan(candidate, existing: nil, now: now)
        let record = try makeEntityRecord(entityType: .budgetPlan, logicalID: candidate.id, payload: candidate, now: now)
        try await commit(upserts: [record])
        // 物化截至本期的周期；后续周期随日期推进或显式物化生成。
        _ = try await materializeBudgetPeriods(through: now)
        return candidate
    }

    /// 编辑预算计划：仅影响尚未物化的未来周期与规则；既有周期的基础金额快照保持不变。
    /// 修改某一期基准请显式调用 adjustBudgetPeriodBase。
    @discardableResult
    public func updateBudgetPlan(_ updated: BudgetPlan) async throws -> BudgetPlan {
        guard let existing = projection.budgetPlans.first(where: { $0.id == updated.id }) else {
            throw LedgerStoreError.notFound("预算计划")
        }
        let now = nowProvider()
        let hasPeriods = projection.budgetPeriods.contains { $0.planID == existing.id }
        var candidate = updated
        candidate.id = existing.id
        if hasPeriods {
            if candidate.currencyCode.uppercased() != existing.currencyCode {
                throw LedgerStoreError.notAllowed("预算已有历史周期，不能变更币种；请停用后新建预算")
            }
            if candidate.categoryID != existing.categoryID {
                throw LedgerStoreError.notAllowed("预算已有历史周期，不能变更分类范围；请停用后新建预算")
            }
            if candidate.periodKind != existing.periodKind {
                throw LedgerStoreError.notAllowed("预算已有历史周期，不能变更周期类型；请停用后新建预算")
            }
            if candidate.startAt != existing.startAt {
                throw LedgerStoreError.notAllowed("预算已有历史周期，不能移动起始日；可调整结束日以仅影响未来")
            }
        }
        candidate = try normalizedBudgetPlan(candidate, existing: existing, now: now)
        if hasPeriods {
            // 保持原 startAt（已校验相等，规范化可能因同日零点相同而一致）
            candidate.startAt = existing.startAt
        }
        let record = try makeEntityRecord(entityType: .budgetPlan, logicalID: candidate.id, payload: candidate, now: now)
        try await commit(upserts: [record])
        if candidate.active {
            _ = try await materializeBudgetPeriods(through: now)
        }
        return candidate
    }

    public func setBudgetPlanActive(id: UUID, active: Bool) async throws {
        guard var plan = projection.budgetPlans.first(where: { $0.id == id }) else {
            throw LedgerStoreError.notFound("预算计划")
        }
        guard plan.active != active else { return }
        let now = nowProvider()
        if active {
            let conflicts = BudgetEngine.overlapConflicts(
                for: plan,
                existingPlans: projection.budgetPlans.filter { $0.id != id },
                ignoringPlanIDs: [],
                calendar: projection.calendar
            )
            if let conflict = conflicts.first {
                throw LedgerStoreError.invalidInput(conflict.message)
            }
        }
        plan.active = active
        plan.updatedAt = now
        let record = try makeEntityRecord(entityType: .budgetPlan, logicalID: id, payload: plan, now: now)
        try await commit(upserts: [record])
        if active {
            _ = try await materializeBudgetPeriods(through: now)
        }
    }

    /// 删除预算：已有历史周期时须保留历史，只能停用。无历史时可删除计划。
    public func deleteBudgetPlan(id: UUID) async throws {
        guard let plan = projection.budgetPlans.first(where: { $0.id == id }) else {
            throw LedgerStoreError.notFound("预算计划")
        }
        let hasPeriods = projection.budgetPeriods.contains { $0.planID == id }
        if hasPeriods {
            throw LedgerStoreError.accountHasReferences("预算“\(plan.name)”已有历史周期；请停用并保留历史，不能物理删除。")
        }
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .budgetPlan, logicalID: id, payload: plan, now: now, deletedAt: now)
        try await commit(upserts: [record])
    }

    /// 显式调整某一期的基础金额快照（仅影响该期及后续结转链）；不修改计划未来规则。
    @discardableResult
    public func adjustBudgetPeriodBase(periodID: UUID, newBaseMinor: Int64, requestID: UUID? = nil) async throws -> BudgetPeriodView {
        guard newBaseMinor > 0 else {
            throw LedgerStoreError.invalidInput("周期基础金额必须大于 0")
        }
        _ = requestID
        guard var period = projection.budgetPeriods.first(where: { $0.id == periodID }) else {
            throw LedgerStoreError.notFound("预算周期，请先刷新周期")
        }
        guard projection.budgetPlans.contains(where: { $0.id == period.planID }) else {
            throw LedgerStoreError.notFound("预算计划")
        }
        guard period.baseMinorSnapshot != newBaseMinor else {
            if let view = try budgetPeriodViews().first(where: { $0.period.id == periodID }) { return view }
            throw LedgerStoreError.notFound("预算周期")
        }
        let now = nowProvider()
        period.baseMinorSnapshot = newBaseMinor
        period.createdAt = now
        let record = try makeEntityRecord(entityType: .budgetPeriod, logicalID: period.id, payload: period, now: now)
        try await commit(upserts: [record])
        guard let view = try budgetPeriodViews().first(where: { $0.period.id == periodID }) else {
            throw LedgerStoreError.notFound("预算周期")
        }
        return view
    }

    // MARK: - Period materialization and views

    /// 将截至 through 的缺失周期物化为快照并原子落库；已有周期不被覆盖或改写。
    @discardableResult
    public func materializeBudgetPeriods(through: Date? = nil) async throws -> [BudgetPeriod] {
        let now = nowProvider()
        let target = through ?? now
        let engine = makeBudgetEngine()
        let materialized = engine.materialize(through: target)
        let existingKeys = Set(projection.budgetPeriods.map(\.key))
        let newPeriods = materialized.filter { !existingKeys.contains($0.key) }
        guard !newPeriods.isEmpty else { return [] }
        let records = try newPeriods.map { period in
            try makeEntityRecord(entityType: .budgetPeriod, logicalID: period.id, payload: period, now: now)
        }
        try await commit(upserts: records)
        return newPeriods
    }

    /// 视图始终基于当前有效交易事实重算；默认物化到当前时刻（仅内存补齐，未保存的可随后调用 materializeBudgetPeriods）。
    public func budgetPeriodViews(through: Date? = nil) throws -> [BudgetPeriodView] {
        let target = through ?? nowProvider()
        let engine = makeBudgetEngine()
        let periods = engine.materialize(through: target)
        let viewEngine = makeBudgetEngine(periods: periods)
        return try viewEngine.periodViews()
    }

    public func budgetPeriodViews(forPlanID planID: UUID, through: Date? = nil) throws -> [BudgetPeriodView] {
        try budgetPeriodViews(through: through).filter { $0.plan.id == planID }
    }

    /// 当前应展示给用户的预算周期（截至当前时刻，包含已过去的周期与本期）。
    public func currentBudgetPeriodViews() throws -> [BudgetPeriodView] {
        try budgetPeriodViews(through: nowProvider())
    }

    public func budgetPeriodView(planID: UUID, containing date: Date? = nil) throws -> BudgetPeriodView? {
        let target = date ?? nowProvider()
        let engine = makeBudgetEngine()
        let periods = engine.materialize(through: target)
        let viewEngine = makeBudgetEngine(periods: periods)
        return try viewEngine.periodView(forPlanID: planID, containing: target)
    }

    /// 已触达的预算阈值（用于应用内提醒与通知去重）。
    public func reachedBudgetThresholds(through: Date? = nil) throws -> [(view: BudgetPeriodView, thresholdBasisPoints: Int, dedupKey: String)] {
        let views = try budgetPeriodViews(through: through)
        var result: [(BudgetPeriodView, Int, String)] = []
        for view in views where view.reachedThresholds.isEmpty == false {
            for threshold in view.reachedThresholds {
                let key = BudgetEngine.thresholdDedupKey(planID: view.plan.id, periodKey: view.period.key, thresholdBasisPoints: threshold)
                result.append((view, threshold, key))
            }
        }
        return result
    }
}
