import Foundation
import Testing
@testable import LedgerCore

private func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
}

@Suite("M1/M3 模板与周期规则的 Store 集成")
@MainActor
struct TemplateAndRecurringStoreTests {
    // MARK: - Templates

    private func sampleTemplate(accountID: UUID, foodID: UUID, name: String = "工作日午餐") -> TransactionTemplate {
        TransactionTemplate(
            name: name,
            defaultDraft: TransactionDraft(
                kind: .expense,
                amountMinor: 2_500,
                accountID: accountID,
                allocations: [AllocationDraft(categoryID: foodID, amountMinor: 2_500)]
            )
        )
    }

    @Test("模板保存预填字段，使用时只生成草稿不自动入账；停用/归档账户/失效分类提示修复")
    func templateCRUDAndUse() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        let foodID = try w.categoryID("餐饮")
        let template = try await w.store.createTemplate(sampleTemplate(accountID: cash.id, foodID: foodID))
        #expect(w.store.transactions.isEmpty) // 创建模板绝不计账
        #expect(w.store.activeTemplates.map(\.id) == [template.id])
        #expect(w.store.currentBalance(for: cash.id) == 100_000)

        let draft = try w.store.draftForUsingTemplate(id: template.id)
        #expect(draft.source == .template)
        #expect(draft.templateID == template.id)
        #expect(draft.occurredAt == w.now)
        #expect(draft.amountMinor == 2_500)
        #expect(w.store.transactions.isEmpty) // 使用模板只开草稿

        let saved = try await w.store.createTransaction(draft, requestID: UUID())
        #expect(saved.amountMinorForTest == 2_500)
        #expect(w.store.transactions.count == 1)
        #expect(w.store.currentBalance(for: cash.id) == 97_500)
        #expect(saved.source == .template)
        #expect(saved.templateID == template.id)

        // 重复模板名称拒绝，且不清空原模板。
        await #expect(throws: LedgerStoreError.duplicateName("工作日午餐")) {
            _ = try await w.store.createTemplate(sampleTemplate(accountID: cash.id, foodID: foodID))
        }

        // 编辑：金额可选。
        var amountOptional = sampleTemplate(accountID: cash.id, foodID: foodID, name: "金额待填模板")
        amountOptional.defaultDraft.amountMinor = nil
        amountOptional.defaultDraft.allocations = [AllocationDraft(categoryID: foodID, amountMinor: nil)]
        let optionalTemplate = try await w.store.createTemplate(amountOptional)
        var optionalDraft = try w.store.draftForUsingTemplate(id: optionalTemplate.id)
        #expect(optionalDraft.amountMinor == nil)
        await #expect(throws: TransactionValidationError.amountRequired("交易")) {
            _ = try await w.store.createTransaction(optionalDraft, requestID: UUID())
        }
        #expect(w.store.transactions.count == 1) // 失败不改账
        optionalDraft.amountMinor = 3_000
        optionalDraft.allocations = [AllocationDraft(categoryID: foodID, amountMinor: 3_000)]
        _ = try await w.store.createTransaction(optionalDraft, requestID: UUID())
        #expect(w.store.currentBalance(for: cash.id) == 94_500)

        // 停用后不出现在开启模板，不可使用，但已入账保留。
        try await w.store.setTemplateArchived(id: template.id, archived: true)
        #expect(w.store.activeTemplates.map(\.id) == [optionalTemplate.id])
        await #expect(throws: LedgerStoreError.self) {
            _ = try w.store.draftForUsingTemplate(id: template.id)
        }

        // 归档账户后使用引用它的模板：明确报错且不替换账户。
        try await w.store.setAccountArchived(id: cash.id, archived: true, confirmNonZero: true)
        await #expect(throws: LedgerStoreError.self) {
            _ = try w.store.draftForUsingTemplate(id: optionalTemplate.id)
        }
        #expect(w.store.transactions.count == 2)
        #expect(w.store.currentBalance(for: cash.id) == 94_500)
        try await w.store.setAccountArchived(id: cash.id, archived: false)

        // 排序、启用与删除。
        try await w.store.setTemplateArchived(id: template.id, archived: false)
        try await w.store.reorderTemplates([template.id, optionalTemplate.id])
        let ordered = w.store.projection.templates.sorted { $0.sortOrder < $1.sortOrder }.map(\.id)
        #expect(ordered == [template.id, optionalTemplate.id])
        try await w.store.deleteTemplate(id: template.id)
        #expect(!w.store.projection.templates.contains(where: { $0.id == template.id }))
        #expect(w.store.transactions.count == 2)
    }

    @Test("模板校验：错误分类方向、转账两端/手续费及空金额模板均按规则处理")
    func templateValidationEdges() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        let bank = try await w.addAccount(name: "银行", initial: 100_000, typeName: "银行卡")
        let foodID = try w.categoryID("餐饮")
        let incomeID = try w.categoryID("工资", direction: .income)

        let wrongDirection = TransactionTemplate(
            name: "错方向",
            defaultDraft: TransactionDraft(kind: .expense, amountMinor: 1_000, accountID: cash.id, allocations: [AllocationDraft(categoryID: incomeID, amountMinor: 1_000)])
        )
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.createTemplate(wrongDirection)
        }
        let mismatch = TransactionTemplate(
            name: "拆分不等",
            defaultDraft: TransactionDraft(kind: .expense, amountMinor: 1_000, accountID: cash.id, allocations: [AllocationDraft(categoryID: foodID, amountMinor: 800)])
        )
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.createTemplate(mismatch)
        }
        let transferTemplate = try await w.store.createTemplate(TransactionTemplate(
            name: "跨币种转账模板",
            defaultDraft: TransactionDraft(kind: .transfer, amountMinor: 10_000, accountID: cash.id, targetAccountID: bank.id, targetAmountMinor: 10_000, fee: TransferFeeDraft(accountID: cash.id, amountMinor: 500, categoryID: try w.categoryID("未分类")))
        ))
        let draft = try w.store.draftForUsingTemplate(id: transferTemplate.id)
        #expect(draft.kind == .transfer)
        #expect(draft.amountMinor == 10_000)
        #expect(draft.targetAmountMinor == 10_000)
        #expect(draft.fee?.amountMinor == 500)
        let saved = try await w.store.createTransaction(draft, requestID: UUID())
        #expect(saved.transferDetails?.fee?.amountMinor == 500)
        #expect(w.store.currentBalance(for: cash.id) == 89_500)
        #expect(w.store.currentBalance(for: bank.id) == 110_000)
    }

    // MARK: - Recurring store integration

    private func monthlyRule(
        name: String = "房租",
        anchor: Date = utcDate(2026, 1, 31, 9),
        mode: RecurrenceMode = .automatic,
        accountID: UUID,
        categoryID: UUID,
        amount: Int64 = 10_000
    ) -> RecurringRule {
        RecurringRule(
            name: name,
            templateSnapshot: TransactionDraft(
                kind: .expense,
                amountMinor: amount,
                accountID: accountID,
                allocations: [AllocationDraft(categoryID: categoryID, amountMinor: amount)]
            ),
            frequency: .monthly,
            interval: 1,
            anchorDate: anchor,
            timeZoneID: "UTC",
            mode: mode
        )
    }

    @Test("T14 每月31日：二月取月底、三月回31日；重放不重复；跳过不再复活")
    func t14_recurringMonthly31IdempotentAndSkip() async throws {
        let w = try await makeM1World(now: utcDate(2026, 2, 10))
        let cash = try await w.addAccount(name: "付款卡", initial: 100_000, typeName: "银行卡")
        let rent = try w.categoryID("房租")
        let rule = try await w.store.createRecurringRule(monthlyRule(accountID: cash.id, categoryID: rent))
        #expect(w.store.transactions.isEmpty)

        var runs = try await w.store.processRecurringDue()
        #expect(runs.count == 1)
        #expect(runs[0].createdCount == 1)
        #expect(runs[0].processedFrom == utcDate(2026, 1, 31, 9))
        #expect(w.store.transactions.count == 1)
        #expect(w.store.transactions.first?.occurredAt == utcDate(2026, 1, 31, 9))
        #expect(w.store.currentBalance(for: cash.id) == 90_000)

        // 跳过下一次（2月28日）并推进时间；补算只生成 3月31日，2月实例保持 skipped。
        let skipped = try await w.store.skipNextRecurringOccurrence(ruleID: rule.id)
        #expect(skipped.status == .skipped)
        #expect(skipped.scheduledAt == utcDate(2026, 2, 28, 9))
        w.clock.now = utcDate(2026, 3, 31, 12)
        runs = try await w.store.processRecurringDue()
        #expect(runs[0].createdCount == 1)
        #expect(runs[0].skippedCount == 1)
        #expect(w.store.transactions.count == 2)
        #expect(w.store.transactions.map(\.occurredAt).sorted() == [utcDate(2026, 1, 31, 9), utcDate(2026, 3, 31, 9)])
        #expect(w.store.currentBalance(for: cash.id) == 80_000)

        // 重放：已生成实例都进入 alreadyProcessed；不再创建交易，也不再复活跳过的 2 月实例。
        let beforeTxCount = w.store.transactions.count
        let beforeOccurrenceEvents = w.store.projection.occurrenceEvents.count
        runs = try await w.store.processRecurringDue()
        #expect(runs[0].createdCount == 0)
        #expect(runs[0].pendingCount == 0)
        #expect(runs[0].remainingCount == 0)
        #expect(w.store.transactions.count == beforeTxCount)
        #expect(w.store.projection.occurrenceEvents.count == beforeOccurrenceEvents)
        let views = w.store.occurrenceViews(ruleID: rule.id)
        #expect(views.map(\.scheduledAt) == [utcDate(2026, 1, 31, 9), utcDate(2026, 2, 28, 9), utcDate(2026, 3, 31, 9)])
        #expect(views.map(\.status) == [.autoGenerated, .skipped, .autoGenerated])
        #expect(w.store.currentBalance(for: cash.id) == 80_000)
    }

    @Test("仅提醒模式：到期只产生待确认，不生成交易；确认入账、跳过阻止生成")
    func recurringRemindModeConfirmAndSkip() async throws {
        let w = try await makeM1World(now: utcDate(2026, 2, 10))
        let cash = try await w.addAccount(name: "付款卡", initial: 100_000, typeName: "银行卡")
        let rent = try w.categoryID("房租")
        let rule = try await w.store.createRecurringRule(monthlyRule(mode: .remind, accountID: cash.id, categoryID: rent))

        var runs = try await w.store.processRecurringDue()
        #expect(runs[0].createdCount == 0)
        #expect(runs[0].pendingCount == 1)
        #expect(w.store.transactions.isEmpty)
        #expect(w.store.currentBalance(for: cash.id) == 100_000)
        let pending = w.store.pendingRecurringOccurrences
        #expect(pending.count == 1)
        let first = try #require(pending.first)
        #expect(first.scheduledAt == utcDate(2026, 1, 31, 9))
        let confirmed = try await w.store.confirmPendingOccurrence(occurrenceKey: first.occurrenceKey)
        #expect(confirmed.occurredAt == utcDate(2026, 1, 31, 9))
        #expect(confirmed.source == .recurring)
        #expect(confirmed.occurringRuleIDForTest == rule.id)
        #expect(w.store.transactions.count == 1)
        #expect(w.store.currentBalance(for: cash.id) == 90_000)
        #expect(w.store.pendingRecurringOccurrences.isEmpty)
        #expect(w.store.occurrenceViews(ruleID: rule.id).first?.status == .confirmed)

        // 重复确认返回同一笔，不重复入账。
        let again = try await w.store.confirmPendingOccurrence(occurrenceKey: first.occurrenceKey)
        #expect(again.logicalID == confirmed.logicalID)
        #expect(w.store.transactions.count == 1)

        // 跳过下一次；推进后 3 月实例只创建一个 pending，不自动入账。
        let skipped = try await w.store.skipNextRecurringOccurrence(ruleID: rule.id)
        #expect(skipped.scheduledAt == utcDate(2026, 2, 28, 9))
        w.clock.now = utcDate(2026, 3, 31, 12)
        runs = try await w.store.processRecurringDue()
        #expect(runs[0].createdCount == 0)
        #expect(runs[0].pendingCount == 1)
        #expect(runs[0].skippedCount == 1)
        #expect(w.store.transactions.count == 1)
        let nextPending = w.store.pendingRecurringOccurrences
        #expect(nextPending.count == 1)
        #expect(nextPending.first?.scheduledAt == utcDate(2026, 3, 31, 9))
        // 再次补算不会重复 pending。
        _ = try await w.store.processRecurringDue()
        #expect(w.store.pendingRecurringOccurrences.count == 1)
        #expect(w.store.currentBalance(for: cash.id) == 90_000)
    }

    @Test("归档账户使规则进入错误状态；规则修复后重试生成，不静默换账户")
    func recurringErrorAndExplicitRetry() async throws {
        let w = try await makeM1World(now: utcDate(2026, 2, 10))
        let account = try await w.addAccount(name: "规则账户", initial: 0)
        let rent = try w.categoryID("房租")
        let rule = try await w.store.createRecurringRule(monthlyRule(accountID: account.id, categoryID: rent))
        try await w.store.setAccountArchived(id: account.id, archived: true)
        var runs = try await w.store.processRecurringDue()
        #expect(runs[0].createdCount == 0)
        #expect(runs[0].errorCount == 1)
        #expect(w.store.transactions.isEmpty)
        #expect(w.store.occurrenceViews(ruleID: rule.id).first?.status == .error)
        #expect(w.store.occurrenceViews(ruleID: rule.id).first?.message?.contains("归档") == true)

        // 重新补算不会悄悄自动重试，也不会改用其他账户。
        _ = try await w.store.processRecurringDue()
        let errorAfterReplay = try #require(w.store.occurrenceViews(ruleID: rule.id).first)
        #expect(errorAfterReplay.status == .error)
        #expect(w.store.transactions.isEmpty)

        try await w.store.setAccountArchived(id: account.id, archived: false)
        runs = try await w.store.retryFailedRecurringOccurrences(ruleID: rule.id)
        #expect(runs[0].createdCount == 1)
        #expect(w.store.transactions.count == 1)
        #expect(w.store.transactions.first?.postings.first?.accountID == account.id)
        #expect(w.store.occurrenceViews(ruleID: rule.id).first?.status == .autoGenerated)
        #expect(w.store.currentBalance(for: account.id) == -10_000)
    }

    @Test("周期规则校验：金额必填、分类金额合计、编辑未来不影响历史；停用/删除保留历史")
    func recurringRuleValidationAndHistory() async throws {
        let w = try await makeM1World(now: utcDate(2026, 2, 10))
        let cash = try await w.addAccount(name: "付款卡", initial: 100_000, typeName: "银行卡")
        let rent = try w.categoryID("房租")
        let food = try w.categoryID("餐饮")

        let missingAmount = RecurringRule(
            name: "无金额",
            templateSnapshot: TransactionDraft(kind: .expense, accountID: cash.id, allocations: [AllocationDraft(categoryID: rent, amountMinor: nil)]),
            frequency: .monthly,
            anchorDate: utcDate(2026, 1, 31, 9),
            timeZoneID: "UTC"
        )
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.createRecurringRule(missingAmount)
        }
        let mismatch = RecurringRule(
            name: "合计错",
            templateSnapshot: TransactionDraft(kind: .expense, amountMinor: 10_000, accountID: cash.id, allocations: [AllocationDraft(categoryID: rent, amountMinor: 9_000)]),
            frequency: .monthly,
            anchorDate: utcDate(2026, 1, 31, 9),
            timeZoneID: "UTC"
        )
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.createRecurringRule(mismatch)
        }
        let badEnd = RecurringRule(
            name: "结束早于开始",
            templateSnapshot: TransactionDraft(kind: .expense, amountMinor: 10_000, accountID: cash.id, allocations: [AllocationDraft(categoryID: rent, amountMinor: 10_000)]),
            frequency: .monthly,
            anchorDate: utcDate(2026, 1, 31, 9),
            timeZoneID: "UTC",
            endDate: utcDate(2026, 1, 1, 9)
        )
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.createRecurringRule(badEnd)
        }

        var rule = try await w.store.createRecurringRule(monthlyRule(accountID: cash.id, categoryID: rent))
        _ = try await w.store.processRecurringDue()
        #expect(w.store.transactions.count == 1)
        let historical = try #require(w.store.transactions.first)
        #expect(historical.allocations.first?.categoryID == rent)
        #expect(w.store.currentBalance(for: cash.id) == 90_000)

        // 编辑规则：改未来金额/分类，不修改既往实例（键由 anchor/ruleID 决定，历史交易不重算）。
        rule.templateSnapshot.amountMinor = 20_000
        rule.templateSnapshot.allocations = [AllocationDraft(categoryID: food, amountMinor: 20_000)]
        let updatedRule = try await w.store.updateRecurringRule(rule)
        #expect(updatedRule.templateSnapshot.amountMinor == 20_000)
        w.clock.now = utcDate(2026, 2, 28, 12)
        _ = try await w.store.processRecurringDue()
        #expect(w.store.transactions.count == 2)
        let oldAfter = try #require(w.store.transactions.first(where: { $0.logicalID == historical.logicalID }))
        #expect(oldAfter.allocations.first?.categoryID == rent)
        #expect(oldAfter.allocations.first?.signedAmountMinor == 10_000)
        let newAfter = try #require(w.store.transactions.first(where: { $0.logicalID != historical.logicalID }))
        #expect(newAfter.allocations.first?.categoryID == food)
        #expect(newAfter.allocations.first?.signedAmountMinor == 20_000)

        // 停用不产生新交易，保留历史。
        try await w.store.setRecurringRuleEnabled(id: rule.id, enabled: false)
        w.clock.now = utcDate(2026, 3, 31, 12)
        _ = try await w.store.processRecurringDue()
        #expect(w.store.transactions.count == 2)

        // 删除保留历史交易与事件，但不再执行。
        try await w.store.deleteRecurringRule(id: rule.id)
        #expect(w.store.projection.recurringRules.isEmpty)
        #expect(w.store.transactions.count == 2)
        #expect(!w.store.occurrenceViews(ruleID: rule.id).isEmpty)
        _ = try await w.store.processRecurringDue()
        #expect(w.store.transactions.count == 2)
    }
}

private extension TransactionAggregate {
    var amountMinorForTest: Int64 {
        allocations.filter { $0.direction == .expense }.reduce(0) { $0 + $1.signedAmountMinor }
    }

    var occurringRuleIDForTest: UUID? { recurringRuleID }
}
