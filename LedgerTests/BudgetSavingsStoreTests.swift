import Foundation
import Testing
@testable import LedgerCore

@Suite("M3 预算与储蓄的 Store 集成（T15–T17/T20）")
@MainActor
struct BudgetSavingsStoreTests {
    private func monthStart(_ w: M1World, _ year: Int, _ month: Int) -> Date {
        w.date(year, month, 1, 0, 0)
    }

    @Test("T15 本期基准1000、净支出600、启用结转：本期剩余400，下一期基准1000可用1400")
    func t15_rollover() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 200_000)
        let plan = try await w.store.createBudgetPlan(BudgetPlan(
            name: "月度总预算",
            currencyCode: "CNY",
            baseMinor: 100_000,
            periodKind: .monthly,
            startAt: monthStart(w, 2026, 6),
            rolloverEnabled: true
        ))
        _ = try await w.addExpense(account: cash, amount: 60_000, category: "餐饮", at: w.date(2026, 6, 5))

        let june = try #require(w.store.currentBudgetPeriodViews().first(where: { $0.plan.id == plan.id && $0.period.startAt == monthStart(w, 2026, 6) }))
        #expect(june.baseMinorSnapshotForTest == 100_000)
        #expect(june.usageMinor == 60_000)
        #expect(june.rolloverInMinor == 0)
        #expect(june.availableMinor == 100_000)
        #expect(june.remainingMinor == 40_000)
        #expect(june.overageMinor == 0)
        #expect(june.isOverspent == false)
        #expect(june.rolloverOutMinor == 40_000)

        w.clock.now = w.date(2026, 7, 5)
        _ = try await w.store.materializeBudgetPeriods(through: w.clock.now)
        let july = try #require(w.store.currentBudgetPeriodViews().first(where: { $0.plan.id == plan.id && $0.period.startAt == monthStart(w, 2026, 7) }))
        #expect(july.period.baseMinorSnapshot == 100_000)
        #expect(july.rolloverInMinor == 40_000)
        #expect(july.availableMinor == 140_000)
        #expect(july.remainingMinor == 140_000)
        #expect(july.usageMinor == 0)
        #expect(w.store.currentBalance(for: cash.id) == 140_000)
    }

    @Test("T20 回填/修改历史支出后，后续结转链自动重算；删除后恢复")
    func t20_historicalEditRecalculatesRollover() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 200_000)
        let plan = try await w.store.createBudgetPlan(BudgetPlan(
            name: "月度总预算",
            currencyCode: "CNY",
            baseMinor: 100_000,
            startAt: monthStart(w, 2026, 6),
            rolloverEnabled: true
        ))
        let juneExpense = try await w.addExpense(account: cash, amount: 60_000, at: w.date(2026, 6, 5))
        w.clock.now = w.date(2026, 7, 5)
        _ = try await w.store.materializeBudgetPeriods(through: w.clock.now)

        func july() throws -> BudgetPeriodView {
            try #require(w.store.currentBudgetPeriodViews().first(where: { $0.plan.id == plan.id && $0.period.startAt == monthStart(w, 2026, 7) }))
        }
        #expect(try july().rolloverInMinor == 40_000)

        var edit = juneExpense.editDraft()
        edit.amountMinor = 80_000
        edit.allocations = [AllocationDraft(categoryID: try w.categoryID("餐饮"), amountMinor: 80_000)]
        _ = try await w.store.updateTransaction(id: juneExpense.logicalID, draft: edit, requestID: UUID())
        #expect(try july().rolloverInMinor == 20_000)
        #expect(try july().availableMinor == 120_000)
        #expect(try july().remainingMinor == 120_000)

        try await w.store.deleteTransaction(id: juneExpense.logicalID, requestID: UUID())
        #expect(try july().rolloverInMinor == 100_000)
        #expect(try july().availableMinor == 200_000)
        #expect(w.store.currentBalance(for: cash.id) == 200_000)
    }

    @Test("T16 总预算500与餐饮分类200并存、餐饮支出150：都显示已用150，不相加也不重复合计")
    func t16_totalAndCategoryBudgetsCoexist() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        let food = try w.categoryID("餐饮")
        let totalPlan = try await w.store.createBudgetPlan(BudgetPlan(
            name: "月度总预算", currencyCode: "CNY", categoryID: nil,
            baseMinor: 50_000, startAt: monthStart(w, 2026, 6)
        ))
        let foodPlan = try await w.store.createBudgetPlan(BudgetPlan(
            name: "餐饮预算", currencyCode: "CNY", categoryID: food,
            baseMinor: 20_000, startAt: monthStart(w, 2026, 6)
        ))
        _ = try await w.addExpense(account: cash, amount: 15_000, category: "午餐")

        let views = try w.store.currentBudgetPeriodViews()
        let total = try #require(views.first(where: { $0.plan.id == totalPlan.id }))
        let foodView = try #require(views.first(where: { $0.plan.id == foodPlan.id }))
        #expect(views.count == 2)
        #expect(total.usageMinor == 15_000)
        #expect(foodView.usageMinor == 15_000)
        #expect(total.remainingMinor == 35_000)
        #expect(foodView.remainingMinor == 5_000)
        #expect(total.plan.baseMinor == 50_000)
        #expect(foodView.plan.baseMinor == 20_000)
        // 父分类预算覆盖子分类，但不改变总预算或账户余额。
        #expect(w.store.currentBalance(for: cash.id) == 85_000)
    }

    @Test("重叠校验：同范围同币种同周期拒绝；父子分类、不同币种允许；预算改规则不影响既有快照，改本期需显式")
    func budgetOverlapSnapshotsAndAdjustment() async throws {
        let w = try await makeM1World()
        _ = try await w.addAccount(name: "现金", initial: 100_000)
        let food = try w.categoryID("餐饮")
        let breakfast = try w.categoryID("早餐")
        let totalPlan = try await w.store.createBudgetPlan(BudgetPlan(
            name: "总预算", currencyCode: "CNY", baseMinor: 100_000,
            startAt: monthStart(w, 2026, 6), rolloverEnabled: true
        ))
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.createBudgetPlan(BudgetPlan(
                name: "重复总预算", currencyCode: "CNY", baseMinor: 50_000, startAt: monthStart(w, 2026, 6)
            ))
        }
        // 父分类与子分类预算允许并存（分别展示、不求和）。
        let parentPlan = try await w.store.createBudgetPlan(BudgetPlan(
            name: "餐饮", currencyCode: "CNY", categoryID: food, baseMinor: 20_000, startAt: monthStart(w, 2026, 6)
        ))
        let childPlan = try await w.store.createBudgetPlan(BudgetPlan(
            name: "早餐", currencyCode: "CNY", categoryID: breakfast, baseMinor: 5_000, startAt: monthStart(w, 2026, 6)
        ))
        // 不同币种同范围允许。
        let audPlan = try await w.store.createBudgetPlan(BudgetPlan(
            name: "AUD 总预算", currencyCode: "AUD", baseMinor: 100_000, startAt: monthStart(w, 2026, 6)
        ))
        #expect(parentPlan.id != childPlan.id)
        #expect(audPlan.currencyCode == "AUD")

        // 已生成的本期快照不变；规则基准只影响之后物化的未来周期。
        var changed = totalPlan
        changed.baseMinor = 120_000
        changed.name = "总预算（新规则）"
        let updated = try await w.store.updateBudgetPlan(changed)
        #expect(updated.baseMinor == 120_000)
        let june = try #require(w.store.currentBudgetPeriodViews().first(where: { $0.plan.id == totalPlan.id && $0.period.startAt == monthStart(w, 2026, 6) }))
        #expect(june.period.baseMinorSnapshot == 100_000)
        w.clock.now = w.date(2026, 7, 5)
        _ = try await w.store.materializeBudgetPeriods(through: w.clock.now)
        let july = try #require(w.store.currentBudgetPeriodViews().first(where: { $0.plan.id == totalPlan.id && $0.period.startAt == monthStart(w, 2026, 7) }))
        #expect(july.period.baseMinorSnapshot == 120_000)

        // 显式调整本期基准：该期及后续结转重算，但不改计划未来规则。
        let adjusted = try await w.store.adjustBudgetPeriodBase(periodID: june.period.id, newBaseMinor: 110_000)
        #expect(adjusted.period.baseMinorSnapshot == 110_000)
        #expect(adjusted.availableMinor == 110_000)
        #expect(w.store.projection.budgetPlans.first(where: { $0.id == totalPlan.id })?.baseMinor == 120_000)
        let julyAfter = try #require(w.store.budgetPeriodViews().first(where: { $0.plan.id == totalPlan.id && $0.period.startAt == monthStart(w, 2026, 7) }))
        #expect(julyAfter.period.baseMinorSnapshot == 120_000)
        // 上一期可用=110,000、使用=0 => 正结转 110,000；当前期 7 月应承接。
        #expect(julyAfter.rolloverInMinor == 110_000)

        // 有历史周期不能物理删除；停用保留历史且不再物化未来。
        await #expect(throws: LedgerStoreError.self) {
            try await w.store.deleteBudgetPlan(id: totalPlan.id)
        }
        try await w.store.setBudgetPlanActive(id: totalPlan.id, active: false)
        #expect(w.store.projection.budgetPlans.first(where: { $0.id == totalPlan.id })?.active == false)
        #expect(w.store.projection.budgetPeriods.contains(where: { $0.planID == totalPlan.id }))
        w.clock.now = w.date(2026, 8, 5)
        _ = try await w.store.materializeBudgetPeriods(through: w.clock.now)
        #expect(!w.store.projection.budgetPeriods.contains(where: { $0.planID == totalPlan.id && $0.startAt == monthStart(w, 2026, 8) }))

        // 无历史周期的未来停用计划可删除。
        let future = try await w.store.createBudgetPlan(BudgetPlan(
            name: "未来计划", currencyCode: "USD", baseMinor: 30_000, startAt: monthStart(w, 2026, 10), active: false
        ))
        try await w.store.deleteBudgetPlan(id: future.id)
        #expect(!w.store.projection.budgetPlans.contains(where: { $0.id == future.id }))
    }

    @Test("预算阈值与负净支出：阈值去重键以预算+周期+阈值为准；退款月不产生负结转")
    func budgetThresholdsAndNegativeUsage() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 200_000)
        let plan = try await w.store.createBudgetPlan(BudgetPlan(
            name: "餐费预算", currencyCode: "CNY", categoryID: try w.categoryID("餐饮"),
            baseMinor: 100_000, startAt: monthStart(w, 2026, 6), rolloverEnabled: true,
            thresholdBasisPoints: [8000, 10000]
        ))
        let may = try await w.addExpense(account: cash, amount: 10_000, at: w.date(2026, 5, 15))
        _ = try await w.addExpense(account: cash, amount: 85_000, at: w.date(2026, 6, 5))
        let reached = try w.store.reachedBudgetThresholds(through: w.date(2026, 6, 15))
        #expect(reached.count == 1)
        #expect(reached[0].thresholdBasisPoints == 8_000)
        #expect(reached[0].dedupKey == BudgetEngine.thresholdDedupKey(planID: plan.id, periodKey: reached[0].view.period.key, thresholdBasisPoints: 8_000))
        _ = try await w.addExpense(account: cash, amount: 15_000, at: w.date(2026, 6, 6))
        let reachedBoth = try w.store.reachedBudgetThresholds(through: w.date(2026, 6, 15))
        #expect(reachedBoth.map(\.thresholdBasisPoints) == [8_000, 10_000])
        let juneView = try #require(reachedBoth.first?.view)
        #expect(juneView.usageMinor == 100_000)
        #expect(juneView.remainingMinor == 0)
        #expect(juneView.isOverspent == false)

        // 下一月先消费后全额退款：净支出 -5,000，不放大结转；前月剩余 0，故可用仅 100,000。
        w.clock.now = w.date(2026, 7, 5)
        _ = try await w.store.materializeBudgetPeriods(through: w.clock.now)
        let june = try #require(w.store.currentBudgetPeriodViews().first(where: { $0.plan.id == plan.id && $0.period.startAt == monthStart(w, 2026, 6) }))
        #expect(june.rolloverOutMinor == 0)
        _ = may
        let julyExpense = try await w.addExpense(account: cash, amount: 20_000, at: w.date(2026, 7, 2))
        let refund = try await w.store.createTransaction(
            TransactionDraft(
                kind: .refund, occurredAt: w.date(2026, 7, 3), amountMinor: 5_000, accountID: cash.id,
                refundOriginalTransactionID: julyExpense.logicalID,
                refundLines: [RefundLineDraft(originalAllocationID: try #require(julyExpense.allocations.first?.id), amountMinor: 5_000)]
            ),
            requestID: UUID()
        )
        #expect(refund.kind == .refund)
        let july = try #require(w.store.currentBudgetPeriodViews().first(where: { $0.plan.id == plan.id && $0.period.startAt == monthStart(w, 2026, 7) }))
        #expect(july.usageMinor == 15_000)
        #expect(july.availableMinor == 100_000)
        #expect(july.remainingMinor == 85_000)
    }

    @Test("T17 储蓄分配200释放50：进度150/1000，账户真实余额与收支不变；超额分配/释放被拒绝")
    func t17_savingsEarmark() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        let goal = try await w.store.createSavingsGoal(SavingsGoal(name: "旅行基金", currencyCode: "CNY", targetMinor: 100_000))
        var view = try #require(try w.store.savingsGoalView(id: goal.id))
        #expect(view.netAllocatedMinor == 0)
        #expect(view.remainingMinor == 100_000)

        let requestID = UUID()
        _ = try await w.store.allocateToSavingsGoal(goalID: goal.id, accountID: cash.id, amountMinor: 20_000, requestID: requestID)
        _ = try await w.store.allocateToSavingsGoal(goalID: goal.id, accountID: cash.id, amountMinor: 20_000, requestID: requestID)
        #expect(w.store.projection.savingsAllocations.count == 1) // 同 requestID 幂等
        _ = try await w.store.releaseFromSavingsGoal(goalID: goal.id, accountID: cash.id, amountMinor: 5_000)

        view = try #require(try w.store.savingsGoalView(id: goal.id))
        #expect(view.netAllocatedMinor == 15_000)
        #expect(view.targetMinor == 100_000)
        #expect(view.remainingMinor == 85_000)
        #expect(view.isReached == false)
        #expect(view.progressBasisPoints == 1_500)
        #expect(w.store.currentBalance(for: cash.id) == 100_000)
        #expect(w.store.transactions.isEmpty)
        #expect(w.store.projection.savingsAllocations.map(\.signedAmountMinor).sorted() == [-5_000, 20_000])

        // 可分配 = 100,000 - 15,000 = 85,000；90,000 超出拒绝；85,000 可成功。
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.allocateToSavingsGoal(goalID: goal.id, accountID: cash.id, amountMinor: 90_000)
        }
        _ = try await w.store.allocateToSavingsGoal(goalID: goal.id, accountID: cash.id, amountMinor: 85_000)
        view = try #require(try w.store.savingsGoalView(id: goal.id))
        #expect(view.netAllocatedMinor == 100_000)
        #expect(view.isReached)
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.releaseFromSavingsGoal(goalID: goal.id, accountID: cash.id, amountMinor: 100_001)
        }
        #expect(w.store.currentBalance(for: cash.id) == 100_000)
        #expect(w.store.transactions.isEmpty)
    }

    @Test("储蓄关闭处置：释放清零、保留 earmark；多目标共享额度；余额下降 shortfall 不自动改历史")
    func savingsCloseRetainAndShortfall() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        let goalA = try await w.store.createSavingsGoal(SavingsGoal(name: "目标A", currencyCode: "CNY", targetMinor: 60_000))
        let goalB = try await w.store.createSavingsGoal(SavingsGoal(name: "目标B", currencyCode: "CNY", targetMinor: 50_000))
        _ = try await w.store.allocateToSavingsGoal(goalID: goalA.id, accountID: cash.id, amountMinor: 60_000)
        // 账户只剩 40,000 可分配，目标B 要求 50,000 被拒。
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.allocateToSavingsGoal(goalID: goalB.id, accountID: cash.id, amountMinor: 50_000)
        }
        _ = try await w.store.allocateToSavingsGoal(goalID: goalB.id, accountID: cash.id, amountMinor: 40_000)
        #expect(try #require(try w.store.savingsGoalView(id: goalB.id)).allocatableMinor == 0)

        // 后续真实支出导致余额不足：现金 100,000 - 30,000 = 70,000，earmark 100,000，缺口 30,000。
        _ = try await w.addExpense(account: cash, amount: 30_000)
        let shortfalls = try w.store.savingsFundingShortfalls()
        #expect(shortfalls.count == 1)
        #expect(shortfalls.first?.shortfallMinor == 30_000)
        #expect(try #require(try w.store.savingsGoalView(id: goalA.id)).hasFundingShortfall)
        #expect(w.store.currentBalance(for: cash.id) == 70_000)
        #expect(w.store.projection.savingsAllocations.reduce(0) { $0 + $1.signedAmountMinor } == 100_000) // 不自动释放历史分配
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.allocateToSavingsGoal(goalID: goalA.id, accountID: cash.id, amountMinor: 1)
        }

        // 目标A 取消并释放：净额归零，不影响账户余额/交易；目标B 保留。
        _ = try await w.store.closeSavingsGoal(id: goalA.id, to: .cancelled, disposition: .release)
        let closedA = try #require(try w.store.savingsGoalView(id: goalA.id))
        #expect(closedA.goal.status == .cancelled)
        #expect(closedA.netAllocatedMinor == 0)
        #expect(try #require(try w.store.savingsGoalView(id: goalB.id)).netAllocatedMinor == 40_000)
        #expect(w.store.currentBalance(for: cash.id) == 70_000)
        #expect(w.store.transactions.count == 1)
        #expect(try w.store.savingsFundingShortfalls().isEmpty)

        // 目标B 归档并保留分配；仍有分配时不能物理删除。
        _ = try await w.store.closeSavingsGoal(id: goalB.id, to: .archived, disposition: .retain)
        let archivedB = try #require(try w.store.savingsGoalView(id: goalB.id))
        #expect(archivedB.goal.status == .archived)
        #expect(archivedB.netAllocatedMinor == 40_000)
        await #expect(throws: LedgerStoreError.self) {
            try await w.store.deleteSavingsGoal(id: goalB.id)
        }
        // 已关闭目标不能继续分配。
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.allocateToSavingsGoal(goalID: goalB.id, accountID: cash.id, amountMinor: 1)
        }
    }

    @Test("储蓄账户资格与跨币种/负债拒绝；超额达成如实显示；无分配目标可删除")
    func savingsEligibilityAndOverTarget() async throws {
        let w = try await makeM1World()
        let cnyCash = try await w.addAccount(name: "CNY现金", initial: 100_000)
        let audCash = try await w.addAccount(name: "AUD现金", currency: "AUD", initial: 100_000, typeName: "银行卡")
        let card = try await w.addAccount(name: "信用卡", initial: 0, typeName: "信用卡", creditLimit: 200_000)
        let goal = try await w.store.createSavingsGoal(SavingsGoal(name: "应急金", currencyCode: "CNY", targetMinor: 20_000))
        let eligible = try w.store.eligibleSavingsAccounts(forGoalID: goal.id)
        #expect(eligible.map(\.accountID) == [cnyCash.id])
        #expect(!eligible.contains(where: { $0.accountID == audCash.id }))
        #expect(!eligible.contains(where: { $0.accountID == card.id }))

        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.allocateToSavingsGoal(goalID: goal.id, accountID: audCash.id, amountMinor: 10_000)
        }
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.allocateToSavingsGoal(goalID: goal.id, accountID: card.id, amountMinor: 10_000)
        }
        _ = try await w.store.allocateToSavingsGoal(goalID: goal.id, accountID: cnyCash.id, amountMinor: 30_000)
        let view = try #require(try w.store.savingsGoalView(id: goal.id))
        #expect(view.isReached)
        #expect(view.isOverTarget)
        #expect(view.netAllocatedMinor == 30_000)
        #expect(view.excessMinor == 10_000)
        #expect(view.fundingShortfallAccountIDs.isEmpty)
        #expect(w.store.currentBalance(for: cnyCash.id) == 100_000)
        #expect(w.store.currentBalance(for: audCash.id) == 100_000)

        let unused = try await w.store.createSavingsGoal(SavingsGoal(name: "空目标", currencyCode: "CNY", targetMinor: 10_000))
        try await w.store.deleteSavingsGoal(id: unused.id)
        #expect(!w.store.projection.savingsGoals.contains(where: { $0.id == unused.id }))
    }
}

private extension BudgetPeriodView {
    var baseMinorSnapshotForTest: Int64 { period.baseMinorSnapshot }
}
