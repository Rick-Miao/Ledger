import Foundation

extension LedgerStore {
    func makeSavingsEngine() -> SavingsEngine {
        SavingsEngine(
            goals: projection.savingsGoals,
            allocations: projection.savingsAllocations,
            accounts: projection.accounts,
            accountTypes: projection.accountTypes,
            transactions: projection.transactions,
            calendar: projection.calendar
        )
    }

    // MARK: - Views

    public func savingsGoalViews() throws -> [SavingsGoalView] {
        try makeSavingsEngine().goalViews()
    }

    public func savingsGoalView(id: UUID) throws -> SavingsGoalView? {
        try makeSavingsEngine().goalView(forGoalID: id)
    }

    public func savingsFundingShortfalls() throws -> [SavingsFundingShortfall] {
        try makeSavingsEngine().fundingShortfalls()
    }

    public func eligibleSavingsAccounts(forGoalID goalID: UUID) throws -> [SavingsEligibleAccount] {
        try makeSavingsEngine().eligibleAccounts(forGoalID: goalID)
    }

    public func savingsAccountEarmarks() throws -> [AccountEarmarkSummary] {
        try makeSavingsEngine().accountEarmarkSummaries()
    }

    // MARK: - Goal CRUD

    private func validateGoalName(_ raw: String) throws -> String {
        try validateName(raw, label: "储蓄目标", maxLength: 50)
    }

    @discardableResult
    public func createSavingsGoal(_ goal: SavingsGoal) async throws -> SavingsGoal {
        let now = nowProvider()
        var candidate = goal
        if candidate.id == UUID() { candidate.id = UUID() }
        if projection.savingsGoals.contains(where: { $0.id == candidate.id }) {
            throw LedgerStoreError.invalidInput("储蓄目标 ID 已存在，请重试")
        }
        candidate.name = try validateGoalName(candidate.name)
        guard CurrencyCatalog.currency(for: candidate.currencyCode) != nil else {
            throw LedgerStoreError.invalidInput("目标币种不受支持")
        }
        candidate.currencyCode = candidate.currencyCode.uppercased()
        guard candidate.targetMinor > 0 else {
            throw LedgerStoreError.invalidInput("目标金额必须大于 0")
        }
        candidate.icon = try validateIcon(candidate.icon)
        candidate.colorHex = try validateColorHex(candidate.colorHex, label: "目标颜色")
        candidate.status = .active
        candidate.note = candidate.note?.trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.note?.isEmpty == true { candidate.note = nil }
        candidate.createdAt = now
        candidate.updatedAt = now
        let record = try makeEntityRecord(entityType: .savingsGoal, logicalID: candidate.id, payload: candidate, now: now)
        try await commit(upserts: [record])
        return candidate
    }

    @discardableResult
    public func updateSavingsGoal(_ goal: SavingsGoal) async throws -> SavingsGoal {
        guard let existing = projection.savingsGoals.first(where: { $0.id == goal.id }) else {
            throw LedgerStoreError.notFound("储蓄目标")
        }
        let now = nowProvider()
        var candidate = goal
        candidate.name = try validateGoalName(candidate.name)
        guard CurrencyCatalog.currency(for: candidate.currencyCode) != nil else {
            throw LedgerStoreError.invalidInput("目标币种不受支持")
        }
        candidate.currencyCode = candidate.currencyCode.uppercased()
        guard candidate.targetMinor > 0 else {
            throw LedgerStoreError.invalidInput("目标金额必须大于 0")
        }
        let hasAllocations = projection.savingsAllocations.contains { $0.goalID == existing.id }
        if hasAllocations && candidate.currencyCode != existing.currencyCode {
            throw LedgerStoreError.notAllowed("目标已有分配记录，不能变更币种；请释放并新建目标")
        }
        candidate.icon = try validateIcon(candidate.icon)
        candidate.colorHex = try validateColorHex(candidate.colorHex, label: "目标颜色")
        candidate.status = existing.status
        candidate.createdAt = existing.createdAt
        candidate.updatedAt = now
        if candidate.note?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            candidate.note = nil
        }
        let record = try makeEntityRecord(entityType: .savingsGoal, logicalID: candidate.id, payload: candidate, now: now)
        try await commit(upserts: [record])
        return candidate
    }

    /// 删除目标：存在分配记录时禁止物理删除（保留账务标记）；请通过完成/归档/取消选择保留或释放。
    public func deleteSavingsGoal(id: UUID) async throws {
        guard let goal = projection.savingsGoals.first(where: { $0.id == id }) else {
            throw LedgerStoreError.notFound("储蓄目标")
        }
        if projection.savingsAllocations.contains(where: { $0.goalID == id }) {
            throw LedgerStoreError.accountHasReferences("储蓄目标“\(goal.name)”已有分配记录，不能直接删除；请完成/归档/取消并明确保留或释放分配。")
        }
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .savingsGoal, logicalID: id, payload: goal, now: now, deletedAt: now)
        try await commit(upserts: [record])
    }

    // MARK: - Earmark allocation / release

    /// 标记资金已为目标保留（不改变账户真实余额与收支）；同 requestID 重试幂等。
    @discardableResult
    public func allocateToSavingsGoal(
        goalID: UUID,
        accountID: UUID,
        amountMinor: Int64,
        requestID: UUID = UUID(),
        occurredAt: Date? = nil,
        note: String? = nil
    ) async throws -> SavingsAllocation {
        let allocationID = DeterministicID.uuid("savingsAllocation|allocate|\(requestID.uuidString)")
        if let existing = projection.savingsAllocations.first(where: { $0.id == allocationID }) {
            return existing
        }
        let now = nowProvider()
        let time = occurredAt ?? now
        guard time <= now else { throw LedgerStoreError.invalidInput("分配时间不能晚于当前时间") }
        let validation = try makeSavingsEngine().validateNewAllocation(goalID: goalID, accountID: accountID, amountMinor: amountMinor)
        guard validation.isAllowed else {
            throw LedgerStoreError.invalidInput(validation.error?.localizedDescription ?? "不能分配该金额")
        }
        let trimmedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let allocation = SavingsAllocation(
            id: allocationID,
            goalID: goalID,
            accountID: accountID,
            signedAmountMinor: amountMinor,
            occurredAt: time,
            note: trimmedNote?.isEmpty == true ? nil : trimmedNote
        )
        let record = try makeEntityRecord(entityType: .savingsAllocation, logicalID: allocation.id, payload: allocation, now: now)
        try await commit(upserts: [record])
        return allocation
    }

    /// 释放部分已保留资金（保存为负额分配）；同 requestID 重试幂等。
    @discardableResult
    public func releaseFromSavingsGoal(
        goalID: UUID,
        accountID: UUID,
        amountMinor: Int64,
        requestID: UUID = UUID(),
        occurredAt: Date? = nil,
        note: String? = nil
    ) async throws -> SavingsAllocation {
        let allocationID = DeterministicID.uuid("savingsAllocation|release|\(requestID.uuidString)")
        if let existing = projection.savingsAllocations.first(where: { $0.id == allocationID }) {
            return existing
        }
        let now = nowProvider()
        let time = occurredAt ?? now
        guard time <= now else { throw LedgerStoreError.invalidInput("释放时间不能晚于当前时间") }
        let validation = try makeSavingsEngine().validateRelease(goalID: goalID, accountID: accountID, amountMinor: amountMinor)
        guard validation.isAllowed else {
            throw LedgerStoreError.invalidInput(validation.error?.localizedDescription ?? "不能释放该金额")
        }
        let trimmedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let allocation = SavingsAllocation(
            id: allocationID,
            goalID: goalID,
            accountID: accountID,
            signedAmountMinor: -amountMinor,
            occurredAt: time,
            note: trimmedNote?.isEmpty == true ? nil : trimmedNote
        )
        let record = try makeEntityRecord(entityType: .savingsAllocation, logicalID: allocation.id, payload: allocation, now: now)
        try await commit(upserts: [record])
        return allocation
    }

    /// 完成/归档/取消目标：必须明确选择保留还是释放全部净 earmark；一次原子写入。
    @discardableResult
    public func closeSavingsGoal(
        id: UUID,
        to status: SavingsGoalStatus,
        disposition: SavingsDisposition,
        requestID: UUID? = nil
    ) async throws -> SavingsGoal {
        _ = requestID
        guard let existing = projection.savingsGoals.first(where: { $0.id == id }) else {
            throw LedgerStoreError.notFound("储蓄目标")
        }
        guard status == .completed || status == .archived || status == .cancelled else {
            throw LedgerStoreError.invalidInput("关闭目标只能选择完成、归档或取消")
        }
        guard existing.status == .active else {
            throw LedgerStoreError.notAllowed("目标已为“\(existing.status.title)”，不能重复关闭")
        }
        let now = nowProvider()
        let engine = makeSavingsEngine()
        guard let plan = try engine.releasePlan(forGoalID: id, disposition: disposition, occurredAt: now) else {
            throw LedgerStoreError.notFound("储蓄目标")
        }
        var goal = existing
        goal.status = status
        goal.updatedAt = now
        var records: [StoredRecord] = []
        records.append(try makeEntityRecord(entityType: .savingsGoal, logicalID: id, payload: goal, now: now))
        for allocation in plan.allocations {
            records.append(try makeEntityRecord(entityType: .savingsAllocation, logicalID: allocation.id, payload: allocation, now: now))
        }
        try await commit(upserts: records)
        return goal
    }
}
