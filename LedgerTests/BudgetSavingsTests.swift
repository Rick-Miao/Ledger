import Foundation
import Testing
@testable import LedgerCore

// MARK: - 测试夹具

private let testCalendar: ReportingCalendar = {
    try! ReportingCalendar(timeZoneID: "Asia/Shanghai", firstWeekday: 2)
}()

/// 报表时区（Asia/Shanghai）下的本地时刻。
private func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
    testCalendar.date(year: year, month: month, day: day, hour: hour, minute: minute)!
}

private let foodID = DeterministicID.uuid("category.expense.food")
private let breakfastID = DeterministicID.uuid("category.expense.food.breakfast")
private let lunchID = DeterministicID.uuid("category.expense.food.lunch")
private let transitID = DeterministicID.uuid("category.expense.transit")
private let publicTransitID = DeterministicID.uuid("category.expense.transit.public")
private let salaryID = DeterministicID.uuid("category.income.salary")

private let dummyAccountID = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!
private let cashTypeID = DeterministicID.uuid("accountType.cash")
private let savingsTypeID = DeterministicID.uuid("accountType.savings")
private let creditCardTypeID = LedgerBootstrap.creditCardTypeID

// MARK: 预算夹具

private func makeMonthlyPlan(
    name: String = "月度预算",
    currency: String = "CNY",
    categoryID: UUID? = nil,
    base: Int64,
    startAt: Date,
    endAt: Date? = nil,
    rolloverEnabled: Bool = false,
    thresholds: [Int] = [10000],
    active: Bool = true,
    id: UUID = UUID()
) -> BudgetPlan {
    BudgetPlan(
        id: id,
        name: name,
        currencyCode: currency,
        categoryID: categoryID,
        baseMinor: base,
        periodKind: .monthly,
        startAt: startAt,
        endAt: endAt,
        rolloverEnabled: rolloverEnabled,
        thresholdBasisPoints: thresholds,
        active: active
    )
}

private func makeCustomPlan(
    name: String = "自定义预算",
    currency: String = "CNY",
    categoryID: UUID? = nil,
    base: Int64,
    startAt: Date,
    endAt: Date,
    rolloverEnabled: Bool = false,
    thresholds: [Int] = [10000],
    active: Bool = true,
    id: UUID = UUID()
) -> BudgetPlan {
    BudgetPlan(
        id: id,
        name: name,
        currencyCode: currency,
        categoryID: categoryID,
        baseMinor: base,
        periodKind: .custom,
        startAt: startAt,
        endAt: endAt,
        rolloverEnabled: rolloverEnabled,
        thresholdBasisPoints: thresholds,
        active: active
    )
}

private func makeBudgetEngine(
    plans: [BudgetPlan],
    periods: [BudgetPeriod],
    transactions: [TransactionAggregate] = []
) -> BudgetEngine {
    BudgetEngine(
        plans: plans,
        periods: periods,
        transactions: transactions,
        categories: LedgerBootstrap.defaultCategories(),
        accounts: [],
        accountTypes: [],
        calendar: testCalendar
    )
}

private func materialize(
    _ plans: [BudgetPlan],
    through: Date,
    existing: [BudgetPeriod] = []
) -> [BudgetPeriod] {
    BudgetEngine.materialize(
        plans: plans,
        existingPeriods: existing,
        through: through,
        calendar: testCalendar
    )
}

private func budgetView(
    _ engine: BudgetEngine,
    _ plan: BudgetPlan,
    at startAt: Date
) throws -> BudgetPeriodView {
    let key = BudgetPeriodKey.make(planID: plan.id, startAt: startAt)
    let view = try engine.periodView(forKey: key)
    return try #require(view)
}

// MARK: 交易夹具

private func allocation(
    _ categoryID: UUID,
    _ amount: Int64,
    direction: CategoryDirection = .expense,
    currency: String = "CNY"
) -> Allocation {
    Allocation(
        categoryID: categoryID,
        direction: direction,
        currencyCode: currency,
        signedAmountMinor: amount
    )
}

private func makeTransaction(
    kind: TransactionKind,
    at when: Date,
    allocations: [Allocation] = [],
    postings: [Posting] = [],
    transferDetails: TransferDetails? = nil,
    refundDetails: RefundDetails? = nil,
    sharedExpenseDetails: SharedExpenseDetails? = nil,
    settlementDetails: SharedSettlementDetails? = nil,
    deletedAt: Date? = nil
) -> TransactionAggregate {
    TransactionAggregate(
        kind: kind,
        occurredAt: when,
        eventTimeZoneID: "Asia/Shanghai",
        postings: postings,
        allocations: allocations,
        transferDetails: transferDetails,
        refundDetails: refundDetails,
        sharedExpenseDetails: sharedExpenseDetails,
        settlementDetails: settlementDetails,
        deletedAt: deletedAt
    )
}

private func expenseTx(
    _ amount: Int64,
    category: UUID,
    at when: Date,
    currency: String = "CNY",
    accountID: UUID = dummyAccountID,
    deletedAt: Date? = nil
) -> TransactionAggregate {
    makeTransaction(
        kind: .expense,
        at: when,
        allocations: [allocation(category, amount, direction: .expense, currency: currency)],
        postings: [Posting(accountID: accountID, currencyCode: currency, signedAmountMinor: -amount)],
        deletedAt: deletedAt
    )
}

/// 拆分支出：`pairs` 合计即交易总额，账户只变动一次（-总额）。
private func expenseTx(
    _ pairs: [(category: UUID, amount: Int64)],
    at when: Date,
    currency: String = "CNY",
    accountID: UUID = dummyAccountID
) -> TransactionAggregate {
    let total = pairs.reduce(Int64(0)) { $0 + $1.amount }
    return makeTransaction(
        kind: .expense,
        at: when,
        allocations: pairs.map { allocation($0.category, $0.amount, direction: .expense, currency: currency) },
        postings: [Posting(accountID: accountID, currencyCode: currency, signedAmountMinor: -total)]
    )
}

/// 支出退款：expense 方向负额 allocation，账户增加；按退款发生期间计入。
private func refundTx(
    _ amount: Int64,
    category: UUID,
    at when: Date,
    currency: String = "CNY",
    originalTransactionID: UUID = UUID(),
    accountID: UUID = dummyAccountID
) -> TransactionAggregate {
    let details = RefundDetails(
        originalTransactionID: originalTransactionID,
        originalKind: .expense,
        lines: [RefundLine(
            originalAllocationID: UUID(),
            categoryID: category,
            amountMinor: amount
        )]
    )
    return makeTransaction(
        kind: .refund,
        at: when,
        allocations: [allocation(category, -amount, direction: .expense, currency: currency)],
        postings: [Posting(accountID: accountID, currencyCode: currency, signedAmountMinor: amount)],
        refundDetails: details
    )
}

/// 个人分账：只有本人份额进入 expense allocation；他人份额只在应收/应付 posting 中。
private func sharedExpenseTx(
    own: Int64,
    others: Int64,
    category: UUID,
    at when: Date,
    payerKind: SharePayerKind = .iPaid,
    currency: String = "CNY"
) -> TransactionAggregate {
    let total = own + others
    let participant = ShareParticipant(counterpartyID: UUID(), allocatedMinor: others)
    let postings: [Posting]
    switch payerKind {
    case .iPaid:
        postings = [
            Posting(accountID: dummyAccountID, currencyCode: currency, signedAmountMinor: -total),
            Posting(
                accountID: DeterministicID.systemAccountID(kind: .receivable, currencyCode: currency),
                currencyCode: currency,
                signedAmountMinor: others,
                role: .receivable
            )
        ]
    case .otherPaid:
        postings = [
            Posting(
                accountID: DeterministicID.systemAccountID(kind: .payable, currencyCode: currency),
                currencyCode: currency,
                signedAmountMinor: -own,
                role: .payable
            )
        ]
    }
    let details = SharedExpenseDetails(
        payerKind: payerKind,
        payerAccountID: payerKind == .iPaid ? dummyAccountID : nil,
        payerCounterpartyID: payerKind == .otherPaid ? UUID() : nil,
        totalMinor: total,
        ownMinor: own,
        participants: [participant],
        currencyCode: currency
    )
    return makeTransaction(
        kind: .sharedExpense,
        at: when,
        allocations: [allocation(category, own, direction: .expense, currency: currency)],
        postings: postings,
        sharedExpenseDetails: details
    )
}

/// 转账：本金无 allocation（不计预算）；手续费是同一聚合中的独立 expense allocation（计入预算）。
private func transferWithFeeTx(
    sourceAmount: Int64,
    targetAmount: Int64? = nil,
    fee: Int64,
    feeCategory: UUID,
    at when: Date,
    sourceCurrency: String = "CNY",
    targetCurrency: String = "CNY"
) -> TransactionAggregate {
    let target = targetAmount ?? sourceAmount
    let sourceAccount = UUID()
    let targetAccount = UUID()
    var postings: [Posting] = [
        Posting(accountID: sourceAccount, currencyCode: sourceCurrency, signedAmountMinor: -sourceAmount),
        Posting(accountID: targetAccount, currencyCode: targetCurrency, signedAmountMinor: target)
    ]
    if fee > 0 {
        postings.append(Posting(accountID: sourceAccount, currencyCode: sourceCurrency, signedAmountMinor: -fee, role: .fee))
    }
    let feeDetails: TransferFeeDetails? = fee > 0
        ? TransferFeeDetails(accountID: sourceAccount, currencyCode: sourceCurrency, amountMinor: fee, categoryID: feeCategory)
        : nil
    let details = TransferDetails(
        sourceAccountID: sourceAccount,
        targetAccountID: targetAccount,
        sourceAmountMinor: sourceAmount,
        targetAmountMinor: target,
        sourceCurrencyCode: sourceCurrency,
        targetCurrencyCode: targetCurrency,
        fee: feeDetails
    )
    let allocations: [Allocation] = fee > 0
        ? [allocation(feeCategory, fee, direction: .expense, currency: sourceCurrency)]
        : []
    return makeTransaction(
        kind: .transfer,
        at: when,
        allocations: allocations,
        postings: postings,
        transferDetails: details
    )
}

private func incomeTx(
    _ amount: Int64,
    category: UUID,
    at when: Date,
    currency: String = "CNY"
) -> TransactionAggregate {
    makeTransaction(
        kind: .income,
        at: when,
        allocations: [allocation(category, amount, direction: .income, currency: currency)],
        postings: [Posting(accountID: dummyAccountID, currencyCode: currency, signedAmountMinor: amount)]
    )
}

private func adjustmentTx(
    difference: Int64,
    at when: Date,
    currency: String = "CNY"
) -> TransactionAggregate {
    makeTransaction(
        kind: .adjustment,
        at: when,
        postings: [Posting(accountID: dummyAccountID, currencyCode: currency, signedAmountMinor: difference)]
    )
}

private func settlementTx(
    amount: Int64,
    at when: Date,
    currency: String = "CNY"
) -> TransactionAggregate {
    makeTransaction(
        kind: .sharedSettlement,
        at: when,
        postings: [
            Posting(accountID: dummyAccountID, currencyCode: currency, signedAmountMinor: amount),
            Posting(
                accountID: DeterministicID.systemAccountID(kind: .receivable, currencyCode: currency),
                currencyCode: currency,
                signedAmountMinor: -amount,
                role: .receivable
            )
        ]
    )
}

// MARK: 储蓄夹具

private func makeAssetAccount(
    name: String = "现金",
    currency: String = "CNY",
    initial: Int64 = 1000,
    openingDate: Date = at(2026, 1, 1),
    isArchived: Bool = false,
    isHidden: Bool = false,
    typeID: UUID = cashTypeID,
    systemKind: SystemAccountKind? = nil,
    id: UUID = UUID()
) -> Account {
    Account(
        id: id,
        name: name,
        typeID: typeID,
        currencyCode: currency,
        initialBalanceMinor: initial,
        openingDate: openingDate,
        isHidden: isHidden,
        isArchived: isArchived,
        systemKind: systemKind
    )
}

private func makeSavingsGoal(
    name: String = "旅行基金",
    currency: String = "CNY",
    target: Int64 = 1000,
    status: SavingsGoalStatus = .active,
    id: UUID = UUID()
) -> SavingsGoal {
    SavingsGoal(
        id: id,
        name: name,
        currencyCode: currency,
        targetMinor: target,
        status: status
    )
}

private func makeSavingsEngine(
    goals: [SavingsGoal],
    allocations: [SavingsAllocation] = [],
    accounts: [Account],
    accountTypes: [AccountType] = LedgerBootstrap.defaultAccountTypes(),
    transactions: [TransactionAggregate] = []
) -> SavingsEngine {
    SavingsEngine(
        goals: goals,
        allocations: allocations,
        accounts: accounts,
        accountTypes: accountTypes,
        transactions: transactions,
        calendar: testCalendar
    )
}

private func savingsGoalView(_ engine: SavingsEngine, _ goalID: UUID) throws -> SavingsGoalView {
    let view = try engine.goalView(forGoalID: goalID)
    return try #require(view)
}

private func earmarkSummary(_ engine: SavingsEngine, _ accountID: UUID) throws -> AccountEarmarkSummary {
    let summary = try engine.accountEarmarkSummary(forAccountID: accountID)
    return try #require(summary)
}

// MARK: - Budget 测试（T15 / T16 / T20 等）

@Suite("BudgetEngine 预算、结转与阈值")
struct BudgetEngineTests {

    @Test("Budget T15：1000 基准、净支出 600 -> 本期剩余 400，下期基准 1000 可用 1400")
    func budgetT15BasicRollover() throws {
        let plan = makeMonthlyPlan(name: "月度总预算", base: 1000, startAt: at(2026, 1, 1), rolloverEnabled: true)
        let periods = materialize([plan], through: at(2026, 3, 15))
        #expect(periods.count == 3)

        let jan = try #require(periods.first { $0.startAt == at(2026, 1, 1) })
        let feb = try #require(periods.first { $0.startAt == at(2026, 2, 1) })
        let mar = try #require(periods.first { $0.startAt == at(2026, 3, 1) })

        // 确定性 ID / key 与相邻链接
        #expect(jan.id == BudgetPeriodKey.uuid(planID: plan.id, startAt: at(2026, 1, 1)))
        #expect(jan.key == BudgetPeriodKey.make(planID: plan.id, startAt: at(2026, 1, 1)))
        #expect(jan.startAt == at(2026, 1, 1))
        #expect(jan.endAt == at(2026, 2, 1))
        #expect(jan.baseMinorSnapshot == 1000)
        #expect(jan.previousPeriodKey == nil)
        #expect(feb.endAt == at(2026, 3, 1))
        #expect(feb.previousPeriodKey == jan.key)
        #expect(mar.previousPeriodKey == feb.key)
        #expect(mar.endAt == at(2026, 4, 1))

        let janExpense = expenseTx(600, category: foodID, at: at(2026, 1, 10))
        let engine = makeBudgetEngine(plans: [plan], periods: periods, transactions: [janExpense])

        // 本期：1000 基准，600 净支出 -> 剩余 400
        let janView = try budgetView(engine, plan, at: at(2026, 1, 1))
        #expect(janView.period == jan)
        #expect(janView.plan == plan)
        #expect(janView.usageMinor == 600)
        #expect(janView.rolloverInMinor == 0)
        #expect(janView.availableMinor == 1000)
        #expect(janView.remainingMinor == 400)
        #expect(janView.overageMinor == 0)
        #expect(janView.isOverspent == false)
        #expect(janView.isNegativeUsage == false)
        #expect(janView.rolloverOutMinor == 400)

        // 下一期：基准 1000 + 结转 400 = 可用 1400
        let febView = try budgetView(engine, plan, at: at(2026, 2, 1))
        #expect(febView.usageMinor == 0)
        #expect(febView.rolloverInMinor == 400)
        #expect(febView.availableMinor == 1400)
        #expect(febView.remainingMinor == 1400)
        #expect(febView.overageMinor == 0)
        // 2 月无支出 -> 3 月带入的是 2 月可用额度 1400（400 只结转一次，不是 400 + 1400）
        let marView = try budgetView(engine, plan, at: at(2026, 3, 1))
        #expect(marView.rolloverInMinor == 1400)
        #expect(marView.availableMinor == 2400)
        #expect(marView.remainingMinor == 2400)

        // 同一事实重复读取不重复结转；视图稳定
        let repeated = try engine.periodViews()
        #expect(repeated == [janView, febView, marView])

        // 物化幂等：已有周期原样保留、不重复生成；同输入重算完全一致
        let again = materialize([plan], through: at(2026, 3, 15), existing: periods)
        #expect(again == periods)
        let fromScratch = materialize([plan], through: at(2026, 3, 15))
        #expect(fromScratch == periods)

        // through 含边界：through = 2/28 23:59 -> 1、2 月；through = 3/1 00:00 -> 含 3 月
        #expect(materialize([plan], through: at(2026, 2, 28, 23, 59)).count == 2)
        #expect(materialize([plan], through: at(2026, 3, 1)).count == 3)
        // through 早于 startAt -> 不生成
        #expect(materialize([plan], through: at(2025, 12, 31, 23, 59)).isEmpty)
    }

    @Test("Budget T15/T20：跨月回填、修改、删除历史支出后结转链自动重算且不重复结转")
    func budgetT15HistoryEditRecalculatesChain() throws {
        let plan = makeMonthlyPlan(base: 1000, startAt: at(2026, 1, 1), rolloverEnabled: true)
        let periods = materialize([plan], through: at(2026, 3, 31, 23, 59))

        let jan600 = expenseTx(600, category: foodID, at: at(2026, 1, 10))
        let feb1200 = expenseTx(1200, category: foodID, at: at(2026, 2, 10))

        func snapshot(_ transactions: [TransactionAggregate]) throws -> (jan: BudgetPeriodView, feb: BudgetPeriodView, mar: BudgetPeriodView) {
            let engine = makeBudgetEngine(plans: [plan], periods: periods, transactions: transactions)
            return (
                try budgetView(engine, plan, at: at(2026, 1, 1)),
                try budgetView(engine, plan, at: at(2026, 2, 1)),
                try budgetView(engine, plan, at: at(2026, 3, 1))
            )
        }

        // 基线：1 月用 600 剩 400；2 月可用 1400、用 1200 剩 200；3 月用 1000 + 结转 200 = 1200
        let base = try snapshot([jan600, feb1200])
        #expect(base.jan.usageMinor == 600)
        #expect(base.jan.remainingMinor == 400)
        #expect(base.feb.rolloverInMinor == 400)
        #expect(base.feb.availableMinor == 1400)
        #expect(base.feb.usageMinor == 1200)
        #expect(base.feb.remainingMinor == 200)
        #expect(base.mar.rolloverInMinor == 200)
        #expect(base.mar.availableMinor == 1200)
        #expect(base.mar.remainingMinor == 1200)

        // 回填 1 月一笔 200：1 月剩 200 -> 2 月可用 1200、用 1200 剩 0 -> 3 月无结转，仅 1000
        let janExtra = expenseTx(200, category: foodID, at: at(2026, 1, 20))
        let backfilled = try snapshot([jan600, feb1200, janExtra])
        #expect(backfilled.jan.usageMinor == 800)
        #expect(backfilled.jan.remainingMinor == 200)
        #expect(backfilled.feb.rolloverInMinor == 200)
        #expect(backfilled.feb.availableMinor == 1200)
        #expect(backfilled.feb.remainingMinor == 0)
        #expect(backfilled.feb.overageMinor == 0)
        #expect(backfilled.feb.rolloverOutMinor == 0)
        #expect(backfilled.mar.rolloverInMinor == 0)
        #expect(backfilled.mar.availableMinor == 1000)

        // 修改 1 月原支出 600 -> 900：1 月剩 100；2 月可用 1100 < 支出 1200 -> 超额 100、结转 0；3 月仍 1000
        let jan900 = expenseTx(900, category: foodID, at: at(2026, 1, 10))
        let modified = try snapshot([jan900, feb1200])
        #expect(modified.jan.usageMinor == 900)
        #expect(modified.jan.remainingMinor == 100)
        #expect(modified.feb.rolloverInMinor == 100)
        #expect(modified.feb.availableMinor == 1100)
        #expect(modified.feb.usageMinor == 1200)
        #expect(modified.feb.remainingMinor == -100)
        #expect(modified.feb.overageMinor == 100)
        #expect(modified.feb.isOverspent)
        #expect(modified.feb.rolloverOutMinor == 0)
        #expect(modified.mar.rolloverInMinor == 0)
        #expect(modified.mar.availableMinor == 1000)

        // 删除 1 月全部支出：1 月可用 1000 全数结转 -> 2 月可用 2000、用 1200 剩 800 -> 3 月 1000 + 800 = 1800
        let deleted = try snapshot([feb1200])
        #expect(deleted.jan.usageMinor == 0)
        #expect(deleted.jan.remainingMinor == 1000)
        #expect(deleted.feb.rolloverInMinor == 1000)
        #expect(deleted.feb.availableMinor == 2000)
        #expect(deleted.feb.remainingMinor == 800)
        #expect(deleted.mar.rolloverInMinor == 800)
        #expect(deleted.mar.availableMinor == 1800)

        // 恢复原事实后结果与基线完全一致（重算无残留）
        let restored = try snapshot([jan600, feb1200])
        #expect(restored.jan == base.jan)
        #expect(restored.feb == base.feb)
        #expect(restored.mar == base.mar)

        // 回填 1 月退款也不会把结转“越滚越大”（见负净支出用例）
        let janRefund = refundTx(500, category: foodID, at: at(2026, 1, 25))
        let refunded = try snapshot([jan600, feb1200, janRefund])
        #expect(refunded.jan.usageMinor == 100)
        #expect(refunded.jan.remainingMinor == 900)
        #expect(refunded.feb.rolloverInMinor == 900)
        #expect(refunded.feb.availableMinor == 1900)
        #expect(refunded.feb.remainingMinor == 700)
        #expect(refunded.mar.rolloverInMinor == 700)
        #expect(refunded.mar.availableMinor == 1700)
    }

    @Test("Budget：结转公式只滚正剩余，超额/负净支出都不放大下期可用")
    func budgetRolloverFormulaPositiveRemainderOnly() throws {
        let plan = makeMonthlyPlan(base: 1000, startAt: at(2026, 1, 1), rolloverEnabled: true)
        let periods = materialize([plan], through: at(2026, 3, 1))

        // 1 月超额 1300：结转 0 -> 2 月 1000；2 月用 100 -> 3 月 900
        let jan1300 = expenseTx(1300, category: foodID, at: at(2026, 1, 10))
        let feb100 = expenseTx(100, category: foodID, at: at(2026, 2, 10))
        let overEngine = makeBudgetEngine(plans: [plan], periods: periods, transactions: [jan1300, feb100])
        let jan = try budgetView(overEngine, plan, at: at(2026, 1, 1))
        #expect(jan.usageMinor == 1300)
        #expect(jan.availableMinor == 1000)
        #expect(jan.remainingMinor == -300)
        #expect(jan.overageMinor == 300)
        #expect(jan.rolloverOutMinor == 0)
        let feb = try budgetView(overEngine, plan, at: at(2026, 2, 1))
        #expect(feb.rolloverInMinor == 0)
        #expect(feb.availableMinor == 1000)
        #expect(feb.remainingMinor == 900)
        #expect(feb.rolloverOutMinor == 900)
        let mar = try budgetView(overEngine, plan, at: at(2026, 3, 1))
        #expect(mar.rolloverInMinor == 900)
        #expect(mar.availableMinor == 1900)

        // 纯退款月：1 月净支出 -200（无消费），可用 1000 -> 结转只按 max(0, 可用) = 1000，而不是 1200
        let refund = refundTx(200, category: foodID, at: at(2026, 1, 15))
        let refundEngine = makeBudgetEngine(plans: [plan], periods: periods, transactions: [refund])
        let negJan = try budgetView(refundEngine, plan, at: at(2026, 1, 1))
        #expect(negJan.usageMinor == -200)
        #expect(negJan.availableMinor == 1000)
        #expect(negJan.remainingMinor == 1200)
        #expect(negJan.overageMinor == 0)
        #expect(negJan.isNegativeUsage)
        #expect(negJan.isOverspent == false)
        #expect(negJan.rolloverOutMinor == 1000)
        #expect(negJan.clampedProgressRatio == 0)
        #expect(negJan.progressBasisPoints == -2000)
        #expect(negJan.reachedThresholds.isEmpty)
        let negFeb = try budgetView(refundEngine, plan, at: at(2026, 2, 1))
        #expect(negFeb.rolloverInMinor == 1000)
        #expect(negFeb.availableMinor == 2000)
        #expect(negFeb.remainingMinor == 2000)
    }

    @Test("Budget T16：总预算 500 与餐饮预算 200 并存，餐饮 150 分别展示、不求和")
    func budgetT16TotalAndCategoryCoexist() throws {
        let totalPlan = makeMonthlyPlan(name: "月度总预算", base: 500, startAt: at(2026, 1, 1))
        let foodPlan = makeMonthlyPlan(name: "餐饮预算", categoryID: foodID, base: 200, startAt: at(2026, 1, 1))
        // 总预算与分类预算同周期并存不冲突（不同范围）
        #expect(BudgetEngine.overlapConflict(between: foodPlan, and: totalPlan, calendar: testCalendar) == nil)

        let periods = materialize([totalPlan, foodPlan], through: at(2026, 1, 31, 23, 59))
        #expect(periods.count == 2)

        let lunch150 = expenseTx(150, category: lunchID, at: at(2026, 1, 12))
        let engine = makeBudgetEngine(plans: [totalPlan, foodPlan], periods: periods, transactions: [lunch150])
        let views = try engine.periodViews()
        #expect(views.count == 2)

        let totalView = try #require(views.first { $0.plan.id == totalPlan.id })
        let foodView = try #require(views.first { $0.plan.id == foodPlan.id })

        // 各自按自己的范围/基准计算：总预算消费 150，餐饮消费 150；绝不把 150 + 150 当总消费，也不把 500 + 200 当总预算
        #expect(totalView.usageMinor == 150)
        #expect(totalView.availableMinor == 500)
        #expect(totalView.remainingMinor == 350)
        #expect(totalView.overageMinor == 0)
        #expect(foodView.usageMinor == 150)
        #expect(foodView.availableMinor == 200)
        #expect(foodView.remainingMinor == 50)
        #expect(foodView.overageMinor == 0)
        #expect(totalView.plan.baseMinor == 500)
        #expect(foodView.plan.baseMinor == 200)
        #expect(totalView.period.id != foodView.period.id)

        // 存储层可调用的实例校验：两者并存合法
        #expect(engine.canCreateBudget(foodPlan))
        #expect(engine.overlapConflicts(for: foodPlan).isEmpty)
    }

    @Test("Budget：一级分类预算覆盖全部子分类（含已归档历史）；子分类预算不含父级与兄弟")
    func budgetParentCategoryCoversDescendants() throws {
        var categories = LedgerBootstrap.defaultCategories()
        // 归档早餐子分类：历史分配仍须计入一级餐饮预算
        if let index = categories.firstIndex(where: { $0.id == breakfastID }) {
            categories[index].archived = true
        }
        let foodPlan = makeMonthlyPlan(name: "餐饮", categoryID: foodID, base: 1000, startAt: at(2026, 1, 1))
        let lunchPlan = makeMonthlyPlan(name: "午餐", categoryID: lunchID, base: 300, startAt: at(2026, 1, 1))
        // 父子分类预算允许并存、各自独立
        #expect(BudgetEngine.overlapConflict(between: lunchPlan, and: foodPlan, calendar: testCalendar) == nil)

        let periods = materialize([foodPlan, lunchPlan], through: at(2026, 1, 31, 23, 59))
        let transactions: [TransactionAggregate] = [
            expenseTx(100, category: lunchID, at: at(2026, 1, 5)),          // 子分类（午餐）
            expenseTx(40, category: breakfastID, at: at(2026, 1, 6)),       // 已归档子分类（早餐）
            expenseTx(20, category: foodID, at: at(2026, 1, 7)),            // 父分类本身
            expenseTx(30, category: publicTransitID, at: at(2026, 1, 8)),   // 其它一级分类（交通子类）
            expenseTx(70, category: foodID, at: at(2026, 2, 1)),            // 下个周期，不计入 1 月
        ]
        // 直接构造（此处需要传入归档后的 categories；避免在测试文件里写与 ObjC runtime 同名的类型名）
        let engine = BudgetEngine(
            plans: [foodPlan, lunchPlan],
            periods: periods,
            transactions: transactions,
            categories: categories,
            accounts: [],
            accountTypes: [],
            calendar: testCalendar
        )

        let foodView = try budgetView(engine, foodPlan, at: at(2026, 1, 1))
        #expect(foodView.usageMinor == 160) // 100 + 40 + 20；不含交通 30 与 2 月 70
        #expect(foodView.remainingMinor == 840)
        #expect(foodView.availableMinor == 1000)

        // 子分类预算只算自己：100；不含父级直接支出、兄弟早餐、交通
        let lunchView = try budgetView(engine, lunchPlan, at: at(2026, 1, 1))
        #expect(lunchView.usageMinor == 100)
        #expect(lunchView.remainingMinor == 200)
        #expect(lunchView.availableMinor == 300)

        // 两个预算分别展示，各自阈值/进度独立（不把 160 与 100 相加）
        #expect(foodView.progressBasisPoints == 1600)
        #expect(lunchView.progressBasisPoints == 3333) // 100/300 向零截断
    }

    @Test("Budget：已使用口径 = 本人支出净额（分账本人份额、手续费、退款），排除转账/校准/收入/结算/他币种/删除")
    func budgetUsageComposition() throws {
        let plan = makeMonthlyPlan(name: "总预算", base: 1000, startAt: at(2026, 1, 1))
        let periods = materialize([plan], through: at(2026, 1, 31, 23, 59))

        let transactions: [TransactionAggregate] = [
            expenseTx(100, category: foodID, at: at(2026, 1, 2)),
            expenseTx([(category: lunchID, amount: 30), (category: transitID, amount: 20)], at: at(2026, 1, 3)), // 拆分 50
            sharedExpenseTx(own: 100, others: 200, category: foodID, at: at(2026, 1, 4), payerKind: .iPaid),
            sharedExpenseTx(own: 60, others: 140, category: foodID, at: at(2026, 1, 5), payerKind: .otherPaid),
            transferWithFeeTx(sourceAmount: 500, fee: 5, feeCategory: foodID, at: at(2026, 1, 6)),
            transferWithFeeTx(
                sourceAmount: 500,
                targetAmount: 105,
                fee: 5,
                feeCategory: transitID,
                at: at(2026, 1, 7),
                sourceCurrency: "CNY",
                targetCurrency: "AUD"
            ),
            adjustmentTx(difference: 20, at: at(2026, 1, 8)),
            incomeTx(5000, category: salaryID, at: at(2026, 1, 9)),
            settlementTx(amount: 200, at: at(2026, 1, 10)),
            expenseTx(50, category: foodID, at: at(2026, 1, 11), currency: "USD"), // 他币种
            expenseTx(70, category: foodID, at: at(2026, 1, 12), deletedAt: at(2026, 1, 13)), // 已删除
            expenseTx(1, category: foodID, at: at(2026, 2, 1)), // 下周期
            // 异常数据防御：被排除的交易类型即使携带 expense allocation 也不计入
            makeTransaction(kind: .adjustment, at: at(2026, 1, 14), allocations: [allocation(foodID, 11)]),
            makeTransaction(kind: .sharedSettlement, at: at(2026, 1, 15), allocations: [allocation(foodID, 13)]),
            makeTransaction(kind: .income, at: at(2026, 1, 16), allocations: [allocation(foodID, 17)])
        ]

        let engine = makeBudgetEngine(plans: [plan], periods: periods, transactions: transactions)
        let view = try budgetView(engine, plan, at: at(2026, 1, 1))
        // 100（支出）+ 50（拆分）+ 100（我先付本人份额）+ 60（别人先付本人份额）+ 5（同币种转账手续费）+ 5（跨币种转账手续费）= 320
        #expect(view.usageMinor == 320)
        #expect(view.availableMinor == 1000)
        #expect(view.remainingMinor == 680)
        #expect(view.overageMinor == 0)
        #expect(view.progressBasisPoints == 3200)
        #expect(view.reachedThresholds.isEmpty)
        #expect(view.isNegativeUsage == false)
    }

    @Test("Budget：退款冲减发生期间；负净支出如实显示；原交易在往月不重复计入")
    func budgetRefundNetsInRefundPeriod() throws {
        let plan = makeMonthlyPlan(base: 1000, startAt: at(2026, 1, 1), rolloverEnabled: true)
        let periods = materialize([plan], through: at(2026, 2, 28, 23, 59))

        // 上月消费 500，本月退款 200：1 月净支出 -200（不把上月 500 算进 1 月）
        let december = expenseTx(500, category: foodID, at: at(2025, 12, 20))
        let janRefund = refundTx(200, category: foodID, at: at(2026, 1, 5), originalTransactionID: december.id)
        let crossMonth = makeBudgetEngine(plans: [plan], periods: periods, transactions: [december, janRefund])
        let jan = try budgetView(crossMonth, plan, at: at(2026, 1, 1))
        #expect(jan.usageMinor == -200)
        #expect(jan.remainingMinor == 1200)
        #expect(jan.isNegativeUsage)
        let feb = try budgetView(crossMonth, plan, at: at(2026, 2, 1))
        #expect(feb.rolloverInMinor == 1000) // 不因退货制造 1200 的结转
        #expect(feb.availableMinor == 2000)

        // 同月消费 500、部分退款 200 -> 净支出 300
        let janOriginal = expenseTx(500, category: foodID, at: at(2026, 1, 10))
        let janPartialRefund = refundTx(200, category: foodID, at: at(2026, 1, 15), originalTransactionID: janOriginal.id)
        let sameMonth = makeBudgetEngine(plans: [plan], periods: periods, transactions: [janOriginal, janPartialRefund])
        let jan2 = try budgetView(sameMonth, plan, at: at(2026, 1, 1))
        #expect(jan2.usageMinor == 300)
        #expect(jan2.remainingMinor == 700)
        #expect(jan2.rolloverInMinor == 0)

        // 全额退款 -> 净支出 0；超额退款仅按入账负额如实展示（引擎不负责拒绝累计超退，由校验层拦截）
        let fullRefund = refundTx(500, category: foodID, at: at(2026, 1, 16), originalTransactionID: janOriginal.id)
        let fullEngine = makeBudgetEngine(plans: [plan], periods: periods, transactions: [janOriginal, fullRefund])
        let fullJan = try budgetView(fullEngine, plan, at: at(2026, 1, 1))
        #expect(fullJan.usageMinor == 0)
        #expect(fullJan.remainingMinor == 1000)
        #expect(fullJan.overageMinor == 0)
    }

    @Test("Budget：超额展示绝对金额与裁剪进度；默认 100% 阈值触达")
    func budgetOverageAndDefaultThreshold() throws {
        let plan = makeMonthlyPlan(base: 1000, startAt: at(2026, 1, 1))
        let periods = materialize([plan], through: at(2026, 1, 31, 23, 59))
        let engine = makeBudgetEngine(
            plans: [plan],
            periods: periods,
            transactions: [expenseTx(1500, category: foodID, at: at(2026, 1, 10))]
        )
        let view = try budgetView(engine, plan, at: at(2026, 1, 1))
        #expect(view.usageMinor == 1500)
        #expect(view.availableMinor == 1000)
        #expect(view.remainingMinor == -500)
        #expect(view.overageMinor == 500)
        #expect(view.isOverspent)
        #expect(view.clampedProgressRatio == 1)
        #expect(view.progressRatio == Decimal(1500) / Decimal(1000))
        #expect(view.progressBasisPoints == 15000)
        #expect(view.thresholdBasisPoints == [10000])
        #expect(view.reachedThresholds == [10000])
        #expect(view.reachedThresholdDedupKeys.count == 1)

        // 刚好用满：不超额，但 100% 阈值触达
        let exact = makeBudgetEngine(
            plans: [plan],
            periods: periods,
            transactions: [expenseTx(1000, category: foodID, at: at(2026, 1, 10))]
        )
        let exactView = try budgetView(exact, plan, at: at(2026, 1, 1))
        #expect(exactView.remainingMinor == 0)
        #expect(exactView.overageMinor == 0)
        #expect(exactView.isOverspent == false)
        #expect(exactView.reachedThresholds == [10000])
        #expect(exactView.clampedProgressRatio == 1)
        #expect(exactView.progressBasisPoints == 10000)
    }

    @Test("Budget：阈值以可用额度为基准、整数 basis points 边界（含结转），默认 [10000]，去重与通知幂等键")
    func budgetThresholdBasisPoints() throws {
        // 精度边界：available=300（3.00），threshold=3333（33.33%）-> 阈值金额 99.99
        #expect(BudgetEngine.meetsThreshold(usageMinor: 99, availableMinor: 300, thresholdBasisPoints: 3333) == false)
        #expect(BudgetEngine.meetsThreshold(usageMinor: 100, availableMinor: 300, thresholdBasisPoints: 3333) == true)
        #expect(BudgetEngine.reachedThresholds(usageMinor: 99, availableMinor: 300, thresholds: [3333]) == [])
        #expect(BudgetEngine.reachedThresholds(usageMinor: 100, availableMinor: 300, thresholds: [3333]) == [3333])
        // 精确 100%（999/1000 不触达，1000/1000 触达，1200/1000 也触达）
        #expect(BudgetEngine.reachedThresholds(usageMinor: 999, availableMinor: 1000) == [])
        #expect(BudgetEngine.reachedThresholds(usageMinor: 1000, availableMinor: 1000) == [10000])
        #expect(BudgetEngine.reachedThresholds(usageMinor: 1200, availableMinor: 1000) == [10000])
        // 负净支出不触达任何阈值
        #expect(BudgetEngine.reachedThresholds(usageMinor: -50, availableMinor: 1000) == [])
        #expect(BudgetEngine.reachedThresholds(usageMinor: -50, availableMinor: 1000, thresholds: [1, 8000, 10000]) == [])
        // 去重、升序、忽略非正阈值；空配置回退默认 [10000]
        #expect(BudgetEngine.normalizedThresholds([10000, 8000, 8000, -5, 0]) == [8000, 10000])
        #expect(BudgetEngine.normalizedThresholds([]) == [10000])
        #expect(BudgetEngine.reachedThresholds(usageMinor: 1000, availableMinor: 1000, thresholds: [10000, 8000, 8000, -5, 0]) == [8000, 10000])
        #expect(BudgetEngine.reachedThresholds(usageMinor: 1000, availableMinor: 1000, thresholds: []) == [10000])
        // 可用额度 <= 0 边界：0/0 不提醒；有支出则视为全部触达；负净支出不触达
        #expect(BudgetEngine.reachedThresholds(usageMinor: 0, availableMinor: 0) == [])
        #expect(BudgetEngine.reachedThresholds(usageMinor: 1, availableMinor: 0) == [10000])
        #expect(BudgetEngine.reachedThresholds(usageMinor: -1, availableMinor: 0) == [])
        #expect(BudgetEngine.meetsThreshold(usageMinor: 1, availableMinor: -10, thresholdBasisPoints: 8000) == true)
        #expect(BudgetEngine.meetsThreshold(usageMinor: 1, availableMinor: 100, thresholdBasisPoints: 0) == false)

        // 以可用额度为基准（含结转）：1 月 1000 用 600 -> 2 月可用 1400；2 月用 1120 = 1400 的 80%（= 基准 1000 的 112%）
        // -> 只应触达 80%，不应触达 100%。若错误地以基准 1000 判断会误触达 100%。
        let plan = makeMonthlyPlan(base: 1000, startAt: at(2026, 1, 1), rolloverEnabled: true, thresholds: [8000, 10000])
        let periods = materialize([plan], through: at(2026, 2, 28, 23, 59))
        let jan600 = expenseTx(600, category: foodID, at: at(2026, 1, 10))
        let feb1120 = expenseTx(1120, category: foodID, at: at(2026, 2, 10))
        let engine = makeBudgetEngine(plans: [plan], periods: periods, transactions: [jan600, feb1120])

        let jan = try budgetView(engine, plan, at: at(2026, 1, 1))
        #expect(jan.availableMinor == 1000)
        #expect(jan.usageMinor == 600)
        #expect(jan.progressBasisPoints == 6000)
        #expect(jan.thresholdBasisPoints == [8000, 10000])
        #expect(jan.reachedThresholds.isEmpty)

        let feb = try budgetView(engine, plan, at: at(2026, 2, 1))
        #expect(feb.availableMinor == 1400)
        #expect(feb.usageMinor == 1120)
        #expect(feb.progressBasisPoints == 8000)
        #expect(feb.reachedThresholds == [8000]) // 80% 刚好触达；100% 未触达
        #expect(feb.reachedThresholdDedupKeys == [
            BudgetEngine.thresholdDedupKey(planID: plan.id, periodKey: feb.period.key, thresholdBasisPoints: 8000)
        ])

        // 2 月用满可用额度 1400 -> 80% 与 100% 均触达
        let feb1400 = expenseTx(1400, category: foodID, at: at(2026, 2, 10))
        let fullEngine = makeBudgetEngine(plans: [plan], periods: periods, transactions: [jan600, feb1400])
        let fullFeb = try budgetView(fullEngine, plan, at: at(2026, 2, 1))
        #expect(fullFeb.availableMinor == 1400)
        #expect(fullFeb.usageMinor == 1400)
        #expect(fullFeb.reachedThresholds == [8000, 10000])

        // 幂等键：同预算+周期+阈值稳定；不同阈值/周期不同
        let key8000 = BudgetEngine.thresholdDedupKey(planID: plan.id, periodKey: feb.period.key, thresholdBasisPoints: 8000)
        let key8000Again = BudgetEngine.thresholdDedupKey(planID: plan.id, periodKey: feb.period.key, thresholdBasisPoints: 8000)
        let key10000 = BudgetEngine.thresholdDedupKey(planID: plan.id, periodKey: feb.period.key, thresholdBasisPoints: 10000)
        let keyOtherPeriod = BudgetEngine.thresholdDedupKey(planID: plan.id, periodKey: jan.period.key, thresholdBasisPoints: 8000)
        #expect(key8000 == key8000Again)
        #expect(key8000 != key10000)
        #expect(key8000 != keyOtherPeriod)
        #expect(fullFeb.reachedThresholdDedupKeys.count == 2)
        #expect(Set(fullFeb.reachedThresholdDedupKeys).count == 2)
    }

    @Test("Budget：同币种+同范围+同周期类型重叠拒绝；父子/不同币种/不同类型/相邻不冲突")
    func budgetOverlapValidation() throws {
        // A：总预算，2026-01-01 起，2 月底结束 -> 覆盖 1、2 月
        let janPlan = makeMonthlyPlan(name: "总预算A", base: 500, startAt: at(2026, 1, 1), endAt: at(2026, 3, 1))
        // B：总预算，2026-02-01 起，2 月底结束 -> 与 A 在 2 月重叠
        let dup = makeMonthlyPlan(name: "总预算B", base: 500, startAt: at(2026, 2, 1), endAt: at(2026, 3, 1))

        let conflict = try #require(BudgetEngine.overlapConflict(between: dup, and: janPlan, calendar: testCalendar))
        #expect(conflict.candidatePlanID == dup.id)
        #expect(conflict.candidatePlanName == "总预算B")
        #expect(conflict.existingPlanID == janPlan.id)
        #expect(conflict.existingPlanName == "总预算A")
        #expect(conflict.currencyCode == "CNY")
        #expect(conflict.categoryID == nil)
        #expect(conflict.periodKind == .monthly)
        #expect(conflict.overlapStart == at(2026, 2, 1))
        #expect(conflict.overlapEnd == at(2026, 3, 1))
        #expect(conflict.message.contains("总预算B"))
        #expect(conflict.message.contains("重叠"))
        #expect(BudgetEngine.overlapConflicts(for: dup, existingPlans: [janPlan], calendar: testCalendar) == [conflict])

        // 同范围分类预算重叠 -> 拒绝
        let foodJan = makeMonthlyPlan(name: "餐饮A", categoryID: foodID, base: 200, startAt: at(2026, 1, 1), endAt: at(2026, 3, 1))
        let foodFeb = makeMonthlyPlan(name: "餐饮B", categoryID: foodID, base: 200, startAt: at(2026, 2, 1))
        #expect(BudgetEngine.overlapConflict(between: foodFeb, and: foodJan, calendar: testCalendar) != nil)

        // 父子不同分类允许并存（分别展示、不求和）
        let lunchPlan = makeMonthlyPlan(name: "午餐", categoryID: lunchID, base: 100, startAt: at(2026, 2, 1))
        let foodPlan = makeMonthlyPlan(name: "餐饮总", categoryID: foodID, base: 200, startAt: at(2026, 2, 1))
        #expect(BudgetEngine.overlapConflict(between: lunchPlan, and: foodPlan, calendar: testCalendar) == nil)
        #expect(BudgetEngine.overlapConflict(between: foodJan, and: lunchPlan, calendar: testCalendar) == nil)

        // 不同币种同范围不冲突
        let usdPlan = makeMonthlyPlan(name: "USD总预算", currency: "USD", base: 100, startAt: at(2026, 1, 1))
        #expect(BudgetEngine.overlapConflict(between: usdPlan, and: janPlan, calendar: testCalendar) == nil)

        // 不同周期类型同区间不冲突（monthly vs custom）
        let customPlan = makeCustomPlan(name: "自定义", base: 300, startAt: at(2026, 2, 1), endAt: at(2026, 2, 20))
        #expect(BudgetEngine.overlapConflict(between: customPlan, and: janPlan, calendar: testCalendar) == nil)

        // 相邻不重叠：A 到 3/1，C 从 3/1 开始
        let marchPlan = makeMonthlyPlan(name: "总预算C", base: 500, startAt: at(2026, 3, 1), endAt: at(2026, 4, 1))
        #expect(BudgetEngine.overlapConflict(between: marchPlan, and: janPlan, calendar: testCalendar) == nil)

        // 月末非整月不算覆盖：D 只覆盖 1、2 月（endAt 3/15），E 从 3/1 开始不冲突
        let partialEndPlan = makeMonthlyPlan(name: "总预算D", base: 500, startAt: at(2026, 1, 1), endAt: at(2026, 3, 15))
        let marchOpen = makeMonthlyPlan(name: "总预算E", base: 500, startAt: at(2026, 3, 1))
        #expect(BudgetEngine.overlapConflict(between: marchOpen, and: partialEndPlan, calendar: testCalendar) == nil)
        // E 与 C 都从 3/1 开始（C 到 4/1）-> 重叠
        #expect(BudgetEngine.overlapConflict(between: marchOpen, and: marchPlan, calendar: testCalendar) != nil)

        // 开放上界重叠：两者都无 endAt -> overlapEnd == nil
        let openA = makeMonthlyPlan(name: "长期A", base: 500, startAt: at(2026, 1, 1))
        let openB = makeMonthlyPlan(name: "长期B", base: 500, startAt: at(2026, 5, 1))
        let openConflict = try #require(BudgetEngine.overlapConflict(between: openB, and: openA, calendar: testCalendar))
        #expect(openConflict.overlapStart == at(2026, 5, 1))
        #expect(openConflict.overlapEnd == nil)

        // 自定义 vs 自定义：同范围重叠拒绝；相邻不冲突
        let customA = makeCustomPlan(name: "自定义A", categoryID: transitID, base: 100, startAt: at(2026, 4, 1), endAt: at(2026, 4, 20))
        let customB = makeCustomPlan(name: "自定义B", categoryID: transitID, base: 100, startAt: at(2026, 4, 15), endAt: at(2026, 5, 1))
        let customAdjacent = makeCustomPlan(name: "自定义C", categoryID: transitID, base: 100, startAt: at(2026, 4, 20), endAt: at(2026, 5, 1))
        let customConflict = try #require(BudgetEngine.overlapConflict(between: customB, and: customA, calendar: testCalendar))
        #expect(customConflict.periodKind == .custom)
        #expect(customConflict.overlapStart == at(2026, 4, 15))
        #expect(customConflict.overlapEnd == at(2026, 4, 20))
        #expect(BudgetEngine.overlapConflict(between: customAdjacent, and: customA, calendar: testCalendar) == nil)
        // custom 与 monthly 同区间不冲突
        let customMonthly = makeMonthlyPlan(name: "月度D", categoryID: transitID, base: 100, startAt: at(2026, 4, 1), endAt: at(2026, 5, 1))
        #expect(BudgetEngine.overlapConflict(between: customMonthly, and: customA, calendar: testCalendar) == nil)

        // 编辑自身：同 id 自动忽略；ignoringPlanIDs 显式排除既有记录
        var editedJan = janPlan
        editedJan.name = "总预算A（改名）"
        let forEdit = BudgetEngine.overlapConflicts(for: editedJan, existingPlans: [janPlan, dup], calendar: testCalendar)
        #expect(forEdit.map(\.existingPlanID) == [dup.id])
        #expect(BudgetEngine.overlapConflicts(for: dup, existingPlans: [janPlan], ignoringPlanIDs: [janPlan.id], calendar: testCalendar).isEmpty)
        #expect(BudgetEngine.overlapConflicts(for: dup, existingPlans: [janPlan], calendar: testCalendar).count == 1)

        // 批量两两校验
        let among = BudgetEngine.overlapConflicts(
            among: [janPlan, dup, marchPlan, foodPlan, lunchPlan],
            calendar: testCalendar
        )
        #expect(among.count == 1)
        #expect(among.first?.candidatePlanID == dup.id)
        #expect(among.first?.existingPlanID == janPlan.id)

        // 实例入口（存储层校验）
        let validationEngine = makeBudgetEngine(plans: [janPlan, marchPlan], periods: [])
        #expect(validationEngine.canCreateBudget(dup) == false)
        #expect(validationEngine.canCreateBudget(foodPlan) == true)
        #expect(validationEngine.overlapConflicts(for: janPlan).isEmpty)
    }

    @Test("Budget：自定义周期边界 [start, end)、单周期；跨 plan 相邻链接并结转；断档不结转")
    func budgetCustomPeriodBoundaries() throws {
        let jan1 = at(2026, 1, 1)
        let jan15 = at(2026, 1, 15)
        let feb1 = at(2026, 2, 1)
        let feb10 = at(2026, 2, 10)
        let mar1 = at(2026, 3, 1)

        let custom = makeCustomPlan(
            name: "春节预算",
            base: 300,
            startAt: jan15,
            endAt: feb10,
            rolloverEnabled: true
        )
        // through 早于 startAt 不物化；through == startAt 含起点 -> 单周期
        #expect(materialize([custom], through: at(2026, 1, 14, 23, 59)).isEmpty)
        let periods = materialize([custom], through: jan15)
        #expect(periods.count == 1)
        let period = try #require(periods.first)
        #expect(period.id == BudgetPeriodKey.uuid(planID: custom.id, startAt: jan15))
        #expect(period.key == BudgetPeriodKey.make(planID: custom.id, startAt: jan15))
        #expect(period.startAt == jan15)
        #expect(period.endAt == feb10)
        #expect(period.baseMinorSnapshot == 300)
        #expect(period.previousPeriodKey == nil)
        #expect(period.createdAt == custom.updatedAt)
        // 再次物化（through 已越过终点）仍只有单周期，不重复
        #expect(materialize([custom], through: mar1, existing: periods).count == 1)
        #expect(materialize([custom], through: mar1).count == 1)

        let transactions: [TransactionAggregate] = [
            expenseTx(100, category: foodID, at: at(2026, 1, 14, 23, 59)), // 起点前：不计
            expenseTx(40, category: foodID, at: jan15),                    // 起点：计入（左闭）
            expenseTx(60, category: foodID, at: at(2026, 2, 9, 23, 59)),   // 终点前：计入
            expenseTx(50, category: foodID, at: feb10),                    // 终点：不计（右开）；归下一相邻周期
            expenseTx(30, category: foodID, at: at(2026, 3, 5))            // 两个周期之后：不计
        ]
        let engine = makeBudgetEngine(plans: [custom], periods: periods, transactions: transactions)
        let view = try budgetView(engine, custom, at: jan15)
        #expect(view.usageMinor == 100) // 40 + 60
        #expect(view.availableMinor == 300)
        #expect(view.remainingMinor == 200)
        #expect(view.overageMinor == 0)
        // 查询“所属周期”：起点与终点前的时刻命中；终点时刻不命中
        let atStart = try engine.periodView(forPlanID: custom.id, containing: jan15)
        #expect(atStart?.period.key == period.key)
        let beforeEnd = try engine.periodView(forPlanID: custom.id, containing: at(2026, 2, 9, 23, 59))
        #expect(beforeEnd?.period.key == period.key)
        let atEnd = try engine.periodView(forPlanID: custom.id, containing: feb10)
        #expect(atEnd == nil)

        // 相邻的另一个 custom 计划（同币种、同范围、同周期类型）承接前周期结转：即使新计划自身关闭结转
        let next = makeCustomPlan(
            name: "节后预算",
            base: 100,
            startAt: feb10,
            endAt: mar1,
            rolloverEnabled: false
        )
        let chainPeriods = materialize([custom, next], through: mar1, existing: periods)
        #expect(chainPeriods.count == 2)
        let nextPeriod = try #require(chainPeriods.first { $0.planID == next.id })
        #expect(nextPeriod.previousPeriodKey == period.key)
        let chainEngine = makeBudgetEngine(plans: [custom, next], periods: chainPeriods, transactions: transactions)
        let nextView = try budgetView(chainEngine, next, at: feb10)
        #expect(nextView.rolloverInMinor == 200) // 前周期（启用结转）可用 300 - 支出 100 = 200
        #expect(nextView.availableMinor == 300)  // 100 + 200
        #expect(nextView.usageMinor == 50)       // 2/10 及之后的交易归下一周期
        #expect(nextView.remainingMinor == 250)
        #expect(nextView.period.previousPeriodKey == period.key)
        // 新计划自身关闭结转：不给后继（这里没有后继）——rolloverOut 为 0
        #expect(nextView.rolloverOutMinor == 0)

        // 断档：另一个从 2/11 开始的同范围 custom 计划，与前周期 endAt 2/10 不相邻 -> 无链接、不结转
        let gap = makeCustomPlan(name: "断档预算", base: 100, startAt: at(2026, 2, 11), endAt: mar1)
        let gapPeriods = materialize([custom, gap], through: mar1, existing: periods)
        let gapPeriod = try #require(gapPeriods.first { $0.planID == gap.id })
        #expect(gapPeriod.previousPeriodKey == nil)
        let gapEngine = makeBudgetEngine(plans: [custom, gap], periods: gapPeriods, transactions: transactions)
        let gapView = try budgetView(gapEngine, gap, at: at(2026, 2, 11))
        #expect(gapView.rolloverInMinor == 0)
        #expect(gapView.availableMinor == 100)
    }

    @Test("Budget：未启用结转、无后继、非相邻、范围/币种/周期类型不一致均不结转")
    func budgetRolloverDisabledAndNonAdjacent() throws {
        // 1) rolloverEnabled = false：剩余不结转（但链接仍记录相邻关系）
        let disabled = makeMonthlyPlan(name: "关闭结转", base: 1000, startAt: at(2026, 1, 1), rolloverEnabled: false)
        let disabledPeriods = materialize([disabled], through: at(2026, 2, 28, 23, 59))
        let jan600 = expenseTx(600, category: foodID, at: at(2026, 1, 10))
        let disabledEngine = makeBudgetEngine(plans: [disabled], periods: disabledPeriods, transactions: [jan600])
        let disabledJan = try budgetView(disabledEngine, disabled, at: at(2026, 1, 1))
        #expect(disabledJan.remainingMinor == 400)
        #expect(disabledJan.rolloverOutMinor == 0)
        let disabledFeb = try budgetView(disabledEngine, disabled, at: at(2026, 2, 1))
        #expect(disabledFeb.period.previousPeriodKey == disabledJan.period.key)
        #expect(disabledFeb.rolloverInMinor == 0)
        #expect(disabledFeb.availableMinor == 1000)
        #expect(disabledFeb.remainingMinor == 1000)

        // 2) 启用结转但只有一个周期：没有下一周期，不产生负债式结转或额外周期
        let enabled = makeMonthlyPlan(name: "启用结转", base: 1000, startAt: at(2026, 1, 1), rolloverEnabled: true)
        let onePeriod = materialize([enabled], through: at(2026, 1, 31, 23, 59))
        #expect(onePeriod.count == 1)
        let onlyEngine = makeBudgetEngine(plans: [enabled], periods: onePeriod, transactions: [jan600])
        let onlyJan = try budgetView(onlyEngine, enabled, at: at(2026, 1, 1))
        #expect(onlyJan.remainingMinor == 400)
        #expect(onlyJan.rolloverOutMinor == 400) // 仅表示“若存在下一相邻周期可带入 400”
        #expect(try onlyEngine.periodViews().count == 1)

        // 3) 非相邻：手动把 3 月周期的 previousPeriodKey 指向 1 月（1 月 endAt 2/1 != 3/1）-> 0
        let periods = materialize([enabled], through: at(2026, 3, 31, 23, 59))
        var broken = periods
        let janKey = BudgetPeriodKey.make(planID: enabled.id, startAt: at(2026, 1, 1))
        let marchIndex = try #require(broken.firstIndex { $0.startAt == at(2026, 3, 1) })
        broken[marchIndex].previousPeriodKey = janKey
        let brokenEngine = makeBudgetEngine(plans: [enabled], periods: broken, transactions: [jan600])
        let brokenMarch = try budgetView(brokenEngine, enabled, at: at(2026, 3, 1))
        #expect(brokenMarch.period.previousPeriodKey == janKey)
        #expect(brokenMarch.rolloverInMinor == 0)
        #expect(brokenMarch.availableMinor == 1000)

        // 4) 范围不一致：交通预算 2 月周期被错误链接到餐饮 1 月周期 -> 0（即使餐饮启用结转、有剩余）
        let foodPlan = makeMonthlyPlan(name: "餐饮", categoryID: foodID, base: 1000, startAt: at(2026, 1, 1), rolloverEnabled: true)
        let transitPlan = makeMonthlyPlan(name: "交通", categoryID: transitID, base: 500, startAt: at(2026, 2, 1), rolloverEnabled: true)
        let foodPeriods = materialize([foodPlan], through: at(2026, 1, 31, 23, 59))
        let transitPeriods = materialize([transitPlan], through: at(2026, 2, 28, 23, 59))
        let foodPeriod = try #require(foodPeriods.first)
        let transitPeriod = try #require(transitPeriods.first)
        var crossScope = foodPeriods + transitPeriods
        let transitIndex = try #require(crossScope.firstIndex { $0.key == transitPeriod.key })
        crossScope[transitIndex].previousPeriodKey = foodPeriod.key
        let scopeEngine = makeBudgetEngine(
            plans: [foodPlan, transitPlan],
            periods: crossScope,
            transactions: [expenseTx(600, category: foodID, at: at(2026, 1, 10))]
        )
        let transitView = try budgetView(scopeEngine, transitPlan, at: at(2026, 2, 1))
        #expect(transitView.rolloverInMinor == 0)
        #expect(transitView.availableMinor == 500)
        // 同 plan 的餐饮 1 月仍正常剩余 400
        let foodView = try budgetView(scopeEngine, foodPlan, at: at(2026, 1, 1))
        #expect(foodView.remainingMinor == 400)

        // 5) 周期类型不一致：月度总预算 1 月 -> 自定义总预算 [2/1, 3/1) 错误链接 -> 0
        let customNext = makeCustomPlan(name: "自定义总预算", base: 800, startAt: at(2026, 2, 1), endAt: at(2026, 3, 1))
        let customPeriods = materialize([customNext], through: at(2026, 3, 1))
        let customPeriod = try #require(customPeriods.first)
        let totalPlan = makeMonthlyPlan(name: "月度总预算", base: 1000, startAt: at(2026, 1, 1), rolloverEnabled: true)
        let totalJan = try #require(materialize([totalPlan], through: at(2026, 1, 31, 23, 59)).first)
        var kindMismatch = [totalJan, customPeriod]
        let customIndex = try #require(kindMismatch.firstIndex { $0.key == customPeriod.key })
        kindMismatch[customIndex].previousPeriodKey = totalJan.key
        let kindEngine = makeBudgetEngine(
            plans: [totalPlan, customNext],
            periods: kindMismatch,
            transactions: [expenseTx(600, category: foodID, at: at(2026, 1, 10))]
        )
        let customView = try budgetView(kindEngine, customNext, at: at(2026, 2, 1))
        #expect(customView.rolloverInMinor == 0)
        #expect(customView.availableMinor == 800)

        // 6) 币种不一致：USD 总预算 2 月周期被错误链接到 CNY 1 月周期 -> 0
        let usdPlan = makeMonthlyPlan(name: "USD总预算", currency: "USD", base: 400, startAt: at(2026, 2, 1), rolloverEnabled: true)
        let usdPeriod = try #require(materialize([usdPlan], through: at(2026, 2, 28, 23, 59)).first)
        var currencyMismatch = [totalJan, usdPeriod]
        let usdIndex = try #require(currencyMismatch.firstIndex { $0.key == usdPeriod.key })
        currencyMismatch[usdIndex].previousPeriodKey = totalJan.key
        let currencyEngine = makeBudgetEngine(
            plans: [totalPlan, usdPlan],
            periods: currencyMismatch,
            transactions: [expenseTx(600, category: foodID, at: at(2026, 1, 10))]
        )
        let usdView = try budgetView(currencyEngine, usdPlan, at: at(2026, 2, 1))
        #expect(usdView.rolloverInMinor == 0)
        #expect(usdView.availableMinor == 400)
    }

    @Test("Budget：新周期链接优先同 plan；同 plan 与跨 plan 候选同时存在时不误取他计划结转")
    func budgetPreviousLinkPrefersSamePlan() throws {
        let planP = makeMonthlyPlan(name: "主预算", base: 1000, startAt: at(2026, 1, 1), rolloverEnabled: true)
        let planQ = makeMonthlyPlan(name: "并行的他计划", base: 100, startAt: at(2026, 2, 1), endAt: at(2026, 3, 1))

        // 已物化：P 的 1、2 月；Q 的 2 月（与 P 的 2 月重叠，属异常数据，仅用于验证链接优先级）
        let pPeriods = materialize([planP], through: at(2026, 2, 28, 23, 59))
        let qPeriods = materialize([planQ], through: at(2026, 2, 28, 23, 59))
        let existing = pPeriods + qPeriods
        let pFeb = try #require(existing.first { $0.planID == planP.id && $0.startAt == at(2026, 2, 1) })
        let qFeb = try #require(existing.first { $0.planID == planQ.id })
        #expect(pFeb.endAt == at(2026, 3, 1))
        #expect(qFeb.endAt == at(2026, 3, 1))

        // 生成 P 的 3 月：候选前驱有 P 的 2 月（同 plan）与 Q 的 2 月（跨 plan）；必须优先同 plan 的 P 2 月
        let materialized = materialize([planP, planQ], through: at(2026, 3, 15), existing: existing)
        let pMar = try #require(materialized.first { $0.planID == planP.id && $0.startAt == at(2026, 3, 1) })
        #expect(pMar.previousPeriodKey == pFeb.key)
        #expect(pMar.previousPeriodKey != qFeb.key)

        // 事实：1 月用 600（P 2 月 avail 1400），2 月用 500 -> P 2 月剩 900；Q 2 月无支出 -> 剩 100。
        // 若误取 Q 2 月，P 3 月只会得到 100。
        let transactions = [
            expenseTx(600, category: foodID, at: at(2026, 1, 10)),
            expenseTx(500, category: foodID, at: at(2026, 2, 10))
        ]
        let engine = makeBudgetEngine(plans: [planP, planQ], periods: materialized, transactions: transactions)
        let pMarView = try budgetView(engine, planP, at: at(2026, 3, 1))
        #expect(pMarView.rolloverInMinor == 900)
        #expect(pMarView.availableMinor == 1900)
        let qFebView = try budgetView(engine, planQ, at: at(2026, 2, 1))
        #expect(qFebView.rolloverInMinor == 0) // Q 的 2 月是既有周期（无 previousPeriodKey），不参与链接
        #expect(qFebView.usageMinor == 500)    // Q 也是总预算，2 月 500 支出同样计入
        #expect(qFebView.remainingMinor == -400) // Q 基准 100 -> 若误取 Q 作前驱，P 的 3 月不会得到 900
    }

    @Test("Budget：防重复结转——同一前驱即使被多个后继指向也只向一个后继结转")
    func budgetNoDoubleRolloverForSharedPredecessor() throws {
        let planA = makeMonthlyPlan(name: "前驱计划", base: 1000, startAt: at(2026, 1, 1), endAt: at(2026, 2, 1), rolloverEnabled: true)
        let planB = makeMonthlyPlan(name: "后继计划B", base: 500, startAt: at(2026, 2, 1), rolloverEnabled: true)
        let planC = makeMonthlyPlan(name: "后继计划C", base: 500, startAt: at(2026, 2, 1), rolloverEnabled: true)

        let aPeriods = materialize([planA], through: at(2026, 1, 31, 23, 59))
        let bPeriods = materialize([planB], through: at(2026, 2, 28, 23, 59))
        let cPeriods = materialize([planC], through: at(2026, 2, 28, 23, 59))
        let aJan = try #require(aPeriods.first)
        let bFeb = try #require(bPeriods.first)
        let cFeb = try #require(cPeriods.first)
        // 异常数据：两个同范围/同币种/同类型的后继都指向前驱（正常会被重叠校验拦截）
        var corrupted = [aJan, bFeb, cFeb]
        for index in corrupted.indices where corrupted[index].planID != planA.id {
            corrupted[index].previousPeriodKey = aJan.key
        }

        let transactions = [expenseTx(600, category: foodID, at: at(2026, 1, 10))]
        let engine = makeBudgetEngine(plans: [planA, planB, planC], periods: corrupted, transactions: transactions)
        let aJanView = try budgetView(engine, planA, at: at(2026, 1, 1))
        #expect(aJanView.remainingMinor == 400)
        #expect(aJanView.rolloverOutMinor == 400)
        let bView = try budgetView(engine, planB, at: at(2026, 2, 1))
        let cView = try budgetView(engine, planC, at: at(2026, 2, 1))
        // 唯一承接者：同 plan 优先（A 无同 plan 后继）-> 开始时间早者，再按 key 字典序；
        // 关键是 400 只出现一次，不会 B、C 各得 400。
        let rollovers = [bView.rolloverInMinor, cView.rolloverInMinor].sorted()
        #expect(rollovers == [0, 400])
        #expect(bView.rolloverInMinor + cView.rolloverInMinor == 400)
        #expect(bView.availableMinor == 500 + bView.rolloverInMinor)
        #expect(cView.availableMinor == 500 + cView.rolloverInMinor)
    }

    @Test("Budget：计划编辑不改历史基础金额快照；显式调整某期基础金额后重新计算视图与后续结转")
    func budgetBaseSnapshotImmutableAndExplicitAdjustment() throws {
        var plan = makeMonthlyPlan(name: "月度总预算", base: 1000, startAt: at(2026, 1, 1), rolloverEnabled: true)
        let janExisting = materialize([plan], through: at(2026, 2, 28, 23, 59)) // 编辑前已物化 1、2 月
        let janPeriod = try #require(janExisting.first)

        // 计划编辑：基准 1000 -> 2000，并推进 updatedAt；已物化的 1 月快照不得改变
        plan.baseMinor = 2000
        plan.updatedAt = at(2026, 2, 1)
        let periods = materialize([plan], through: at(2026, 3, 15), existing: janExisting)
        #expect(periods.count == 3)
        let jan = try #require(periods.first { $0.startAt == at(2026, 1, 1) })
        let feb = try #require(periods.first { $0.startAt == at(2026, 2, 1) })
        let mar = try #require(periods.first { $0.startAt == at(2026, 3, 1) })
        #expect(jan == janPeriod) // 已有周期完全原样保留（ID、基础金额快照、链接、createdAt）
        #expect(jan.baseMinorSnapshot == 1000)
        #expect(feb.baseMinorSnapshot == 1000) // 2 月也在编辑前已物化
        #expect(mar.baseMinorSnapshot == 2000) // 新周期使用编辑后的基准
        #expect(feb.previousPeriodKey == jan.key)
        #expect(mar.previousPeriodKey == feb.key)

        let janExpense = expenseTx(600, category: foodID, at: at(2026, 1, 10))
        let beforeAdjust = makeBudgetEngine(plans: [plan], periods: periods, transactions: [janExpense])
        let janView = try budgetView(beforeAdjust, plan, at: at(2026, 1, 1))
        let febView = try budgetView(beforeAdjust, plan, at: at(2026, 2, 1))
        let marView = try budgetView(beforeAdjust, plan, at: at(2026, 3, 1))
        #expect(janView.availableMinor == 1000)
        #expect(janView.remainingMinor == 400)
        #expect(febView.availableMinor == 1400) // 1000 快照 + 400
        #expect(febView.rolloverInMinor == 400)
        #expect(febView.remainingMinor == 1400)
        #expect(marView.rolloverInMinor == 1400) // 2 月无支出，整笔 1400 带入
        #expect(marView.availableMinor == 3400)  // 2000 + 1400

        // 显式调整某期基础金额（store 操作）：把 2 月快照改为 1500，重新构造引擎即可重算后续链
        var adjustedPeriods = periods
        let febIndex = try #require(adjustedPeriods.firstIndex { $0.key == feb.key })
        adjustedPeriods[febIndex].baseMinorSnapshot = 1500
        let adjustedEngine = makeBudgetEngine(plans: [plan], periods: adjustedPeriods, transactions: [janExpense])
        let adjJan = try budgetView(adjustedEngine, plan, at: at(2026, 1, 1))
        let adjFeb = try budgetView(adjustedEngine, plan, at: at(2026, 2, 1))
        let adjMar = try budgetView(adjustedEngine, plan, at: at(2026, 3, 1))
        #expect(adjJan.remainingMinor == 400)
        #expect(adjFeb.period.baseMinorSnapshot == 1500)
        #expect(adjFeb.availableMinor == 1900) // 1500 + 400
        #expect(adjFeb.remainingMinor == 1900)
        #expect(adjMar.rolloverInMinor == 1900)
        #expect(adjMar.availableMinor == 3900) // 2000 + 1900
        #expect(adjMar.remainingMinor == 3900)

        // 引擎是纯函数：不改传入的数组与计划；原快照仍是 1000
        #expect(periods[febIndex].baseMinorSnapshot == 1000)
        #expect(plan.baseMinor == 2000)
        #expect(try beforeAdjust.periodViews() == [janView, febView, marView])
        #expect(try budgetView(beforeAdjust, plan, at: at(2026, 2, 1)).availableMinor == 1400)
    }

    @Test("Budget：周期视图范围查询（重叠/包含/按计划/按日期/按 ID 与 key），未知计划安全跳过")
    func budgetViewQueries() throws {
        let planA = makeMonthlyPlan(name: "总预算A", base: 1000, startAt: at(2026, 1, 1), endAt: at(2026, 4, 1), rolloverEnabled: true)
        let planB = makeMonthlyPlan(name: "餐饮B", categoryID: foodID, base: 200, startAt: at(2026, 2, 1), endAt: at(2026, 4, 1))
        let periods = materialize([planA, planB], through: at(2026, 3, 31, 23, 59))
        #expect(periods.count == 5) // A: 1/2/3 月；B: 2/3 月

        let transactions = [expenseTx(100, category: foodID, at: at(2026, 2, 15))]
        let engine = makeBudgetEngine(plans: [planA, planB], periods: periods, transactions: transactions)

        let all = try engine.periodViews()
        #expect(all.count == 5)
        let starts = all.map(\.period.startAt)
        #expect(starts == starts.sorted())

        // 与查询范围 [2/15, 3/10) 有交集的周期：A 2 月、B 2 月、A 3 月、B 3 月 = 4
        let overlapping = try engine.periodViews(overlapping: DateRange(start: at(2026, 2, 15), end: at(2026, 3, 10)))
        #expect(overlapping.count == 4)
        // 完全落在 [2/1, 3/1) 内的周期：A 2 月、B 2 月 = 2
        let contained = try engine.periodViews(containedIn: DateRange(start: at(2026, 2, 1), end: at(2026, 3, 1)))
        #expect(contained.count == 2)
        #expect(contained.allSatisfy { $0.period.startAt == at(2026, 2, 1) })
        // 非法范围 -> 空（不崩溃）
        let invalidRange = DateRange(start: at(2026, 3, 1), end: at(2026, 2, 1))
        #expect(try engine.periodViews(overlapping: invalidRange).isEmpty)
        #expect(try engine.periodViews(containedIn: invalidRange).isEmpty)

        // 按计划查询
        let aViews = try engine.periodViews(forPlanID: planA.id)
        #expect(aViews.count == 3)
        #expect(aViews.map(\.usageMinor) == [0, 100, 0])
        let bViews = try engine.periodViews(forPlanID: planB.id)
        #expect(bViews.count == 2)
        #expect(bViews.map(\.usageMinor) == [100, 0])
        #expect(try engine.periodViews(forPlanID: UUID()).isEmpty)

        // 按日期定位所属周期（左闭右开）
        let febA = try #require(try engine.periodView(forPlanID: planA.id, containing: at(2026, 2, 15)))
        #expect(febA.period.startAt == at(2026, 2, 1))
        #expect(febA.plan.id == planA.id)
        let onBoundary = try #require(try engine.periodView(forPlanID: planA.id, containing: at(2026, 2, 1)))
        #expect(onBoundary.period.startAt == at(2026, 2, 1))
        let onEnd = try engine.periodView(forPlanID: planA.id, containing: at(2026, 4, 1))
        #expect(onEnd == nil)

        // 按 period.id / period.key 查询
        let first = aViews[0]
        #expect(try engine.periodView(forPeriodID: first.period.id) == first)
        #expect(try engine.periodView(forKey: first.period.key) == first)
        let missingByKey = try engine.periodView(forKey: "not-a-key")
        #expect(missingByKey == nil)
        let missingByID = try engine.periodView(forPeriodID: UUID())
        #expect(missingByID == nil)
        #expect(try engine.usageMinor(for: first.period) == 0)
        let febAPeriod = try #require(periods.first { $0.planID == planA.id && $0.startAt == at(2026, 2, 1) })
        #expect(try engine.usageMinor(for: febAPeriod) == 100)

        // 计划已不存在的周期快照：视图跳过（不崩溃）；物化时原样保留
        let ghostPeriod = BudgetPeriod(
            planID: UUID(),
            startAt: at(2026, 1, 1),
            endAt: at(2026, 2, 1),
            baseMinorSnapshot: 999
        )
        let ghostEngine = makeBudgetEngine(plans: [planA, planB], periods: periods + [ghostPeriod], transactions: transactions)
        #expect(try ghostEngine.periodViews().count == 5)
        let ghostView = try ghostEngine.periodView(forKey: ghostPeriod.key)
        #expect(ghostView == nil)
        #expect(try ghostEngine.usageMinor(for: ghostPeriod) == nil)
        let rematerialized = materialize([planA], through: at(2026, 3, 31, 23, 59), existing: periods + [ghostPeriod])
        #expect(rematerialized.contains(ghostPeriod))
        #expect(rematerialized.count == 6)
    }

    @Test("Budget：夏令时报表时区下月度边界按日历月推进（不按固定秒数），链接/归属/跨度正确")
    func budgetDSTMonthlyBoundaries() throws {
        let ny = try ReportingCalendar(timeZoneID: "America/New_York", firstWeekday: 1)
        func nyDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
            ny.date(year: year, month: month, day: day, hour: hour, minute: minute)!
        }
        let plan = makeMonthlyPlan(name: "纽约月度预算", base: 1000, startAt: nyDate(2026, 3, 1), rolloverEnabled: true)
        let periods = BudgetEngine.materialize(plans: [plan], existingPeriods: [], through: nyDate(2026, 5, 1), calendar: ny)
        // 3/1 00:00 EST、4/1 00:00 EDT、5/1 00:00 EDT：各月起点都是本地零点，跨越 3/8 春季夏令时切换
        #expect(periods.count == 3)
        #expect(periods[0].startAt == nyDate(2026, 3, 1))
        #expect(periods[0].endAt == nyDate(2026, 4, 1))
        #expect(periods[1].startAt == nyDate(2026, 4, 1))
        #expect(periods[1].endAt == nyDate(2026, 5, 1))
        #expect(periods[2].startAt == nyDate(2026, 5, 1))
        // 3 月含 DST 切换，物理时长 31 天 - 1 小时；4 月 30 天
        #expect(periods[0].endAt.timeIntervalSince(periods[0].startAt) == TimeInterval(31 * 24 * 3600 - 3600))
        #expect(periods[1].endAt.timeIntervalSince(periods[1].startAt) == TimeInterval(30 * 24 * 3600))
        #expect(periods[1].previousPeriodKey == periods[0].key)
        #expect(periods[2].previousPeriodKey == periods[1].key)

        let transactions = [
            expenseTx(300, category: foodID, at: nyDate(2026, 3, 31, 23, 30)), // 3 月本地深夜
            expenseTx(200, category: foodID, at: nyDate(2026, 4, 1, 0, 0)),    // 4 月左闭边界
            expenseTx(100, category: foodID, at: nyDate(2026, 5, 1, 0, 0))     // 5 月左闭边界
        ]
        let engine = BudgetEngine(
            plans: [plan],
            periods: periods,
            transactions: transactions,
            categories: LedgerBootstrap.defaultCategories(),
            accounts: [],
            accountTypes: [],
            calendar: ny
        )
        let march = try budgetView(engine, plan, at: nyDate(2026, 3, 1))
        let april = try budgetView(engine, plan, at: nyDate(2026, 4, 1))
        let may = try budgetView(engine, plan, at: nyDate(2026, 5, 1))
        #expect(march.usageMinor == 300)
        #expect(march.remainingMinor == 700)
        #expect(april.usageMinor == 200)
        #expect(april.rolloverInMinor == 700)
        #expect(april.availableMinor == 1700)
        #expect(april.remainingMinor == 1500)
        #expect(may.usageMinor == 100)
        #expect(may.rolloverInMinor == 1500)
        #expect(may.availableMinor == 2500)
        #expect(ny.dayKey(for: march.period.endAt) == "2026-04-01")
    }

    @Test("Budget：非 active 计划不生成新周期；已有历史周期仍可查看与作为前驱")
    func budgetInactivePlanAndExistingPeriods() throws {
        let plan = makeMonthlyPlan(name: "暂停的计划", base: 1000, startAt: at(2026, 1, 1), rolloverEnabled: true)
        let existing = materialize([plan], through: at(2026, 1, 31, 23, 59))
        #expect(existing.count == 1)

        var paused = plan
        paused.active = false
        // 暂停后不再生成 2、3 月新周期
        let afterPause = materialize([paused], through: at(2026, 3, 31, 23, 59), existing: existing)
        #expect(afterPause.count == 1)
        #expect(afterPause.first?.key == existing.first?.key)

        // 历史周期仍可查看（即使计划当前 inactive）
        let engine = makeBudgetEngine(
            plans: [paused],
            periods: existing,
            transactions: [expenseTx(600, category: foodID, at: at(2026, 1, 10))]
        )
        let jan = try budgetView(engine, paused, at: at(2026, 1, 1))
        #expect(jan.usageMinor == 600)
        #expect(jan.remainingMinor == 400)
        #expect(jan.availableMinor == 1000)

        // 新计划（同为总预算/CNY/monthly）从 2 月开始：可以链接到已暂停计划的 1 月历史周期并承接结转
        let successor = makeMonthlyPlan(name: "新总预算", base: 800, startAt: at(2026, 2, 1), endAt: at(2026, 3, 1))
        let nextPeriods = materialize([paused, successor], through: at(2026, 2, 28, 23, 59), existing: existing)
        #expect(nextPeriods.count == 2)
        let feb = try #require(nextPeriods.first { $0.planID == successor.id })
        #expect(feb.previousPeriodKey == existing[0].key)
        let nextEngine = makeBudgetEngine(
            plans: [paused, successor],
            periods: nextPeriods,
            transactions: [expenseTx(600, category: foodID, at: at(2026, 1, 10))]
        )
        let febView = try budgetView(nextEngine, successor, at: at(2026, 2, 1))
        #expect(febView.rolloverInMinor == 400) // 前驱计划启用了结转
        #expect(febView.availableMinor == 1200) // 800 + 400
        // 新计划未启用结转：3 月没有（endAt 3/1），且本周期不会向外结转
        #expect(febView.rolloverOutMinor == 0)
    }

    @Test("Budget：活跃计划在 endAt 处只生成完整月份；endAt 非月末的月份不生成")
    func budgetMonthlyEndAtOnlyFullMonths() throws {
        let plan = makeMonthlyPlan(name: "季度预算", base: 900, startAt: at(2026, 1, 1), endAt: at(2026, 3, 15))
        let periods = materialize([plan], through: at(2026, 12, 31, 23, 59))
        #expect(periods.count == 2) // 1 月、2 月；3 月不完整（endAt 3/15）不生成
        #expect(periods.map(\.startAt) == [at(2026, 1, 1), at(2026, 2, 1)])
        #expect(periods.last?.endAt == at(2026, 3, 1))
        #expect(periods.allSatisfy { $0.endAt <= at(2026, 3, 15) })

        // endAt 恰为月末边界：包含到该月为止
        let exact = makeMonthlyPlan(name: "整月预算", base: 900, startAt: at(2026, 1, 1), endAt: at(2026, 3, 1))
        let exactPeriods = materialize([exact], through: at(2026, 12, 31, 23, 59))
        #expect(exactPeriods.count == 2)
        #expect(exactPeriods.last?.endAt == at(2026, 3, 1))

        // endAt 早于或等于 startAt：无有效周期（不崩溃、不生成）
        let empty = makeMonthlyPlan(name: "无效预算", base: 900, startAt: at(2026, 1, 1), endAt: at(2026, 1, 1))
        #expect(materialize([empty], through: at(2026, 12, 31)).isEmpty)
    }
}

// MARK: - Savings 测试（T17 等）

@Suite("SavingsEngine 储蓄目标 earmark")
struct SavingsEngineTests {

    @Test("Savings T17：分配 200、释放 50 -> 进度 150/1000；账户真实余额与收支不变；可分配额 = 正余额 - 净 earmark")
    func savingsT17AllocateAndReleaseKeepBalanceAndCashFlow() throws {
        let account = makeAssetAccount(name: "储蓄卡", initial: 1000)
        let goal = makeSavingsGoal(name: "旅行基金", target: 1000)
        let allocation200 = SavingsAllocation(
            goalID: goal.id,
            accountID: account.id,
            signedAmountMinor: 200,
            occurredAt: at(2026, 1, 10)
        )
        let release50 = SavingsAllocation(
            goalID: goal.id,
            accountID: account.id,
            signedAmountMinor: -50,
            occurredAt: at(2026, 1, 15)
        )
        let engine = makeSavingsEngine(
            goals: [goal],
            allocations: [allocation200, release50],
            accounts: [account]
        )

        let view = try savingsGoalView(engine, goal.id)
        #expect(view.netAllocatedMinor == 150)
        #expect(view.targetMinor == 1000)
        #expect(view.remainingMinor == 850)
        #expect(view.excessMinor == 0)
        #expect(view.isReached == false)
        #expect(view.isOverTarget == false)
        #expect(view.hasFundingShortfall == false)
        #expect(view.progressRatio == Decimal(150) / Decimal(1000))
        #expect(view.progressBasisPoints == 1500)
        #expect(view.clampedProgressRatio == Decimal(150) / Decimal(1000))
        #expect(view.accountEarmarks.count == 1)
        #expect(view.accountEarmarks.first?.accountID == account.id)
        #expect(view.accountEarmarks.first?.netAllocatedMinor == 150)
        #expect(view.accountEarmarks.first?.accountCurrentBalanceMinor == 1000)
        #expect(view.accountEarmarks.first?.accountAvailableMinor == 850)
        #expect(view.allocatableMinor == 850)

        let summary = try earmarkSummary(engine, account.id)
        #expect(summary.currentBalanceMinor == 1000)
        #expect(summary.positiveBalanceMinor == 1000)
        #expect(summary.earmarkedMinor == 150)
        #expect(summary.availableMinor == 850)
        #expect(summary.fundingShortfallMinor == 0)
        #expect(summary.hasFundingShortfall == false)
        #expect(summary.goalIDs == [goal.id])

        // earmark 不产生 posting / allocation：账户真实余额仍 1000，收支仍为 0（与 BalanceEngine 同一投影）
        #expect(engine.transactions.isEmpty)
        let realBalance = try BalanceEngine.currentBalance(for: account, transactions: engine.transactions, now: at(2026, 1, 20))
        #expect(realBalance == 1000)
        let balances = try BalanceEngine.balances(accounts: [account], transactions: engine.transactions, at: at(2026, 1, 20))
        #expect(balances[account.id] == 1000)
        #expect(account.initialBalanceMinor == 1000)

        // 尝试超额分配：可分配 850；850 通过，851 被拒
        let allowed = try engine.validateNewAllocation(goalID: goal.id, accountID: account.id, amountMinor: 850)
        #expect(allowed == .allowed(limitMinor: 850))
        #expect(allowed.isAllowed)
        #expect(allowed.error == nil)
        #expect(allowed.limitMinor == 850)
        let rejected = try engine.validateNewAllocation(goalID: goal.id, accountID: account.id, amountMinor: 851)
        #expect(rejected == .rejected(.exceedsAvailable(requestedMinor: 851, availableMinor: 850)))
        #expect(rejected.isAllowed == false)
        #expect(rejected.error == .exceedsAvailable(requestedMinor: 851, availableMinor: 850))
        #expect(rejected.limitMinor == nil)
        // 分配后再释放 50 的校验：<= (goal,account) 净额 150
        #expect(try engine.validateRelease(goalID: goal.id, accountID: account.id, amountMinor: 150) == .allowed(limitMinor: 150))
        #expect(try engine.validateRelease(goalID: goal.id, accountID: account.id, amountMinor: 151) == .rejected(.exceedsEarmarked(requestedMinor: 151, earmarkedMinor: 150)))
    }

    @Test("Savings：新分配/释放校验覆盖金额、币种、账户资格（资产/非系统/未归档）、目标状态与额度上限")
    func savingsAllocationValidationRejectsInvalidRequests() throws {
        let cnyAccount = makeAssetAccount(name: "现金", currency: "CNY", initial: 1000)
        let usdAccount = makeAssetAccount(name: "美元储蓄", currency: "USD", initial: 1000, typeID: savingsTypeID)
        let liabilityAccount = makeAssetAccount(name: "信用卡", currency: "CNY", initial: 0, typeID: creditCardTypeID)
        let archivedAccount = makeAssetAccount(name: "旧卡", currency: "CNY", initial: 1000, isArchived: true)
        let hiddenAccount = makeAssetAccount(name: "隐藏账户", currency: "CNY", initial: 300, isHidden: true)
        let systemAccount = makeAssetAccount(name: "分账应收", currency: "CNY", initial: 0, systemKind: .receivable)
        let unknownTypeAccount = makeAssetAccount(name: "未知类型", currency: "CNY", initial: 100, typeID: UUID())
        let accounts = [cnyAccount, usdAccount, liabilityAccount, archivedAccount, hiddenAccount, systemAccount, unknownTypeAccount]

        let goal = makeSavingsGoal(name: "旅行", target: 1000)
        let completedGoal = makeSavingsGoal(name: "已完成目标", target: 500, status: .completed)
        let missingGoalID = UUID()
        let missingAccountID = UUID()

        // 已有 400 分配在 cnyAccount -> 可分配 600
        let existing = SavingsAllocation(
            goalID: goal.id,
            accountID: cnyAccount.id,
            signedAmountMinor: 400,
            occurredAt: at(2026, 1, 10)
        )
        let engine = makeSavingsEngine(goals: [goal, completedGoal], allocations: [existing], accounts: accounts)

        // 新分配：金额
        #expect(try engine.validateNewAllocation(goalID: goal.id, accountID: cnyAccount.id, amountMinor: 0) == .rejected(.nonPositiveAmount))
        #expect(try engine.validateNewAllocation(goalID: goal.id, accountID: cnyAccount.id, amountMinor: -1) == .rejected(.nonPositiveAmount))
        // 引用
        #expect(try engine.validateNewAllocation(goalID: missingGoalID, accountID: cnyAccount.id, amountMinor: 10) == .rejected(.goalNotFound(missingGoalID)))
        #expect(try engine.validateNewAllocation(goalID: goal.id, accountID: missingAccountID, amountMinor: 10) == .rejected(.accountNotFound(missingAccountID)))
        // 目标状态（completed/archived/cancelled 不能新增）
        #expect(try engine.validateNewAllocation(goalID: completedGoal.id, accountID: cnyAccount.id, amountMinor: 10) == .rejected(.goalNotActive(.completed)))
        // 币种
        #expect(try engine.validateNewAllocation(goalID: goal.id, accountID: usdAccount.id, amountMinor: 10) == .rejected(.currencyMismatch(goalCurrency: "CNY", accountCurrency: "USD")))
        // 账户资格
        #expect(try engine.validateNewAllocation(goalID: goal.id, accountID: liabilityAccount.id, amountMinor: 10) == .rejected(.accountNotAsset("信用卡")))
        #expect(try engine.validateNewAllocation(goalID: goal.id, accountID: systemAccount.id, amountMinor: 10) == .rejected(.accountIsSystem("分账应收")))
        #expect(try engine.validateNewAllocation(goalID: goal.id, accountID: archivedAccount.id, amountMinor: 10) == .rejected(.accountArchived("旧卡")))
        #expect(try engine.validateNewAllocation(goalID: goal.id, accountID: unknownTypeAccount.id, amountMinor: 10) == .rejected(.accountNotAsset("未知类型")))
        // 隐藏但未归档的资产账户允许（Q-06 默认仅排除归档）
        #expect(try engine.validateNewAllocation(goalID: goal.id, accountID: hiddenAccount.id, amountMinor: 300) == .allowed(limitMinor: 300))
        #expect(try engine.validateNewAllocation(goalID: goal.id, accountID: hiddenAccount.id, amountMinor: 301) == .rejected(.exceedsAvailable(requestedMinor: 301, availableMinor: 300)))
        // 额度上限：600 可，601 拒绝
        #expect(try engine.validateNewAllocation(goalID: goal.id, accountID: cnyAccount.id, amountMinor: 600) == .allowed(limitMinor: 600))
        #expect(try engine.validateNewAllocation(goalID: goal.id, accountID: cnyAccount.id, amountMinor: 601) == .rejected(.exceedsAvailable(requestedMinor: 601, availableMinor: 600)))

        // 可新增分配的账户列表：仅 cny（CNY 资产）与 hidden（CNY 资产、隐藏未归档）；排除 USD（币种不符）、
        // 信用卡（负债）、归档、系统、未知类型
        let eligible = try engine.eligibleAccounts(forGoalID: goal.id)
        #expect(eligible.map(\.accountID) == [cnyAccount.id, hiddenAccount.id])
        #expect(eligible[0].availableMinor == 600)
        #expect(eligible[0].allocatableMinor == 600)
        #expect(eligible[1].availableMinor == 300)
        #expect(eligible[1].allocatableMinor == 300)
        #expect(try engine.eligibleAccounts(forGoalID: missingGoalID).isEmpty)

        // 账户汇总的资格标记
        let summaries = try engine.accountEarmarkSummaries()
        #expect(summaries.count == accounts.count)
        let byID = Dictionary(uniqueKeysWithValues: summaries.map { ($0.accountID, $0) })
        #expect(byID[cnyAccount.id]?.isEligibleForNewAllocation == true)
        #expect(byID[usdAccount.id]?.isEligibleForNewAllocation == true) // 结构上合格，币种按目标校验
        #expect(byID[liabilityAccount.id]?.isEligibleForNewAllocation == false)
        #expect(byID[liabilityAccount.id]?.nature == .liability)
        #expect(byID[archivedAccount.id]?.isEligibleForNewAllocation == false)
        #expect(byID[archivedAccount.id]?.isArchived == true)
        #expect(byID[systemAccount.id]?.isEligibleForNewAllocation == false)
        #expect(byID[systemAccount.id]?.isSystem == true)
        #expect(byID[unknownTypeAccount.id]?.isEligibleForNewAllocation == false)
        #expect(byID[cnyAccount.id]?.earmarkedMinor == 400)
        #expect(byID[cnyAccount.id]?.availableMinor == 600)
        #expect(byID[usdAccount.id]?.earmarkedMinor == 0)

        // 释放校验：上限为该 (goal, account) 的净已分配额 400
        #expect(try engine.validateRelease(goalID: goal.id, accountID: cnyAccount.id, amountMinor: 0) == .rejected(.nonPositiveAmount))
        #expect(try engine.validateRelease(goalID: goal.id, accountID: cnyAccount.id, amountMinor: -5) == .rejected(.nonPositiveAmount))
        #expect(try engine.validateRelease(goalID: goal.id, accountID: cnyAccount.id, amountMinor: 400) == .allowed(limitMinor: 400))
        #expect(try engine.validateRelease(goalID: goal.id, accountID: cnyAccount.id, amountMinor: 401) == .rejected(.exceedsEarmarked(requestedMinor: 401, earmarkedMinor: 400)))
        #expect(try engine.validateRelease(goalID: goal.id, accountID: usdAccount.id, amountMinor: 1) == .rejected(.exceedsEarmarked(requestedMinor: 1, earmarkedMinor: 0)))
        #expect(try engine.validateRelease(goalID: missingGoalID, accountID: cnyAccount.id, amountMinor: 1) == .rejected(.goalNotFound(missingGoalID)))
        #expect(try engine.validateRelease(goalID: goal.id, accountID: missingAccountID, amountMinor: 1) == .rejected(.accountNotFound(missingAccountID)))

        // 已关闭目标 / 已归档账户的历史 earmark 仍可释放（释放只受净额约束，不受状态/归档限制）
        let closedAllocations = [
            SavingsAllocation(goalID: completedGoal.id, accountID: cnyAccount.id, signedAmountMinor: 100, occurredAt: at(2026, 1, 11)),
            SavingsAllocation(goalID: completedGoal.id, accountID: archivedAccount.id, signedAmountMinor: 50, occurredAt: at(2026, 1, 12))
        ]
        let closedEngine = makeSavingsEngine(goals: [completedGoal], allocations: closedAllocations, accounts: [cnyAccount, archivedAccount])
        #expect(try closedEngine.validateNewAllocation(goalID: completedGoal.id, accountID: cnyAccount.id, amountMinor: 1) == .rejected(.goalNotActive(.completed)))
        #expect(try closedEngine.validateRelease(goalID: completedGoal.id, accountID: cnyAccount.id, amountMinor: 100) == .allowed(limitMinor: 100))
        #expect(try closedEngine.validateRelease(goalID: completedGoal.id, accountID: archivedAccount.id, amountMinor: 50) == .allowed(limitMinor: 50))
    }

    @Test("Savings：同一账户多目标共享可分配额；合计不得超正余额；按目标跨账户汇总；超目标不封顶")
    func savingsMultipleGoalsShareAccountCapacity() throws {
        let account = makeAssetAccount(name: "现金", currency: "CNY", initial: 1000)
        let second = makeAssetAccount(name: "储蓄卡", currency: "CNY", initial: 500, typeID: savingsTypeID)
        let goalA = makeSavingsGoal(name: "旅行", target: 600)
        let goalB = makeSavingsGoal(name: "应急金", target: 500)

        let allocA = SavingsAllocation(goalID: goalA.id, accountID: account.id, signedAmountMinor: 400, occurredAt: at(2026, 1, 10))
        let engine = makeSavingsEngine(goals: [goalA, goalB], allocations: [allocA], accounts: [account, second])

        // A 已占 400 -> 账户可分配 600；B 仍在 0，可分配 = 600 + 500（第二账户）
        let earlyB = try savingsGoalView(engine, goalB.id)
        #expect(earlyB.netAllocatedMinor == 0)
        #expect(earlyB.remainingMinor == 500)
        #expect(earlyB.allocatableMinor == 1100)
        #expect(try engine.validateNewAllocation(goalID: goalB.id, accountID: account.id, amountMinor: 600) == .allowed(limitMinor: 600))
        #expect(try engine.validateNewAllocation(goalID: goalB.id, accountID: account.id, amountMinor: 601) == .rejected(.exceedsAvailable(requestedMinor: 601, availableMinor: 600)))

        // B 再占满 600：账户 earmark 合计 1000，可分配 0，任何目标不能再在此账户分配
        let allocB = SavingsAllocation(goalID: goalB.id, accountID: account.id, signedAmountMinor: 600, occurredAt: at(2026, 1, 11))
        let full = makeSavingsEngine(goals: [goalA, goalB], allocations: [allocA, allocB], accounts: [account, second])
        let fullSummary = try earmarkSummary(full, account.id)
        #expect(fullSummary.currentBalanceMinor == 1000)
        #expect(fullSummary.earmarkedMinor == 1000)
        #expect(fullSummary.availableMinor == 0)
        #expect(fullSummary.fundingShortfallMinor == 0)
        #expect(Set(fullSummary.goalIDs) == Set([goalA.id, goalB.id]))
        #expect(try full.validateNewAllocation(goalID: goalA.id, accountID: account.id, amountMinor: 1) == .rejected(.exceedsAvailable(requestedMinor: 1, availableMinor: 0)))
        #expect(try full.validateNewAllocation(goalID: goalB.id, accountID: account.id, amountMinor: 1) == .rejected(.exceedsAvailable(requestedMinor: 1, availableMinor: 0)))

        // B 在第二账户再分配 100：B 跨账户净额 700 > 目标 500（允许超目标），进度 14000 bp，剩余 0、超出 200
        let allocB2 = SavingsAllocation(goalID: goalB.id, accountID: second.id, signedAmountMinor: 100, occurredAt: at(2026, 1, 12))
        let mixed = makeSavingsEngine(goals: [goalA, goalB], allocations: [allocA, allocB, allocB2], accounts: [account, second])
        let viewB = try savingsGoalView(mixed, goalB.id)
        #expect(viewB.netAllocatedMinor == 700)
        #expect(viewB.remainingMinor == 0)
        #expect(viewB.excessMinor == 200)
        #expect(viewB.isReached)
        #expect(viewB.isOverTarget)
        #expect(viewB.progressBasisPoints == 14000)
        #expect(viewB.accountEarmarks.count == 2)
        #expect(viewB.accountEarmarks.map(\.accountID) == [account.id, second.id])
        #expect(viewB.accountEarmarks.map(\.netAllocatedMinor) == [600, 100])
        #expect(viewB.allocatableMinor == 400) // 仅第二账户剩 500 - 100
        let secondSummary = try earmarkSummary(mixed, second.id)
        #expect(secondSummary.earmarkedMinor == 100)
        #expect(secondSummary.availableMinor == 400)

        // 目标 A 的视图独立：400/600，剩 200；可分配 = 0（第一账户）+ 400（第二账户）
        let viewA = try savingsGoalView(mixed, goalA.id)
        #expect(viewA.netAllocatedMinor == 400)
        #expect(viewA.remainingMinor == 200)
        #expect(viewA.allocatableMinor == 400)
    }

    @Test("Savings：后续实际支出导致余额不足时输出资金缺口标记，不自动改写历史分配")
    func savingsFundingShortfallAfterBalanceDrop() throws {
        let account = makeAssetAccount(name: "现金", currency: "CNY", initial: 1000)
        let goal = makeSavingsGoal(name: "旅行", target: 1000)
        let allocation = SavingsAllocation(
            goalID: goal.id,
            accountID: account.id,
            signedAmountMinor: 800,
            occurredAt: at(2026, 1, 10)
        )

        // 支出前：余额 1000，earmark 800，可分配 200，无缺口
        let beforeEngine = makeSavingsEngine(goals: [goal], allocations: [allocation], accounts: [account])
        let before = try savingsGoalView(beforeEngine, goal.id)
        #expect(before.hasFundingShortfall == false)
        #expect(before.fundingShortfallAccountIDs.isEmpty)
        #expect(before.accountEarmarks.first?.accountAvailableMinor == 200)
        #expect(before.accountEarmarks.first?.accountFundingShortfallMinor == 0)

        // 后续消费 500（真实 posting）-> 余额 500 < earmark 800 => 缺口 300；历史分配/进度不变
        let spend = expenseTx(500, category: foodID, at: at(2026, 1, 20), accountID: account.id)
        let afterEngine = makeSavingsEngine(goals: [goal], allocations: [allocation], accounts: [account], transactions: [spend])
        let view = try savingsGoalView(afterEngine, goal.id)
        #expect(view.netAllocatedMinor == 800) // 未自动改分配
        #expect(view.progressBasisPoints == 8000)
        #expect(view.hasFundingShortfall)
        #expect(view.fundingShortfallAccountIDs == [account.id])
        #expect(view.accountEarmarks.first?.netAllocatedMinor == 800)
        #expect(view.accountEarmarks.first?.accountCurrentBalanceMinor == 500)
        #expect(view.accountEarmarks.first?.accountAvailableMinor == -300)
        #expect(view.accountEarmarks.first?.accountFundingShortfallMinor == 300)
        #expect(view.accountEarmarks.first?.affectsFundingShortfall == true)
        #expect(view.allocatableMinor == 0)

        let summary = try earmarkSummary(afterEngine, account.id)
        #expect(summary.currentBalanceMinor == 500)
        #expect(summary.positiveBalanceMinor == 500)
        #expect(summary.earmarkedMinor == 800)
        #expect(summary.availableMinor == -300)
        #expect(summary.fundingShortfallMinor == 300)
        #expect(summary.hasFundingShortfall)
        let shortfalls = try afterEngine.fundingShortfalls()
        #expect(shortfalls.count == 1)
        #expect(shortfalls.first?.accountID == account.id)
        #expect(shortfalls.first?.shortfallMinor == 300)
        #expect(shortfalls.first?.goalIDs == [goal.id])

        // 余额不足时不能新增分配（可分配上限按 0）；释放上限仍按历史净额 800，不因余额不足改变
        #expect(try afterEngine.validateNewAllocation(goalID: goal.id, accountID: account.id, amountMinor: 1) == .rejected(.exceedsAvailable(requestedMinor: 1, availableMinor: 0)))
        #expect(try afterEngine.validateRelease(goalID: goal.id, accountID: account.id, amountMinor: 800) == .allowed(limitMinor: 800))
        #expect(afterEngine.allocations == [allocation])

        // 余额为负（透支）：正余额按 0 计，缺口 = 全部 earmark 800
        let overdraft = expenseTx(1500, category: foodID, at: at(2026, 1, 20), accountID: account.id)
        let overdraftEngine = makeSavingsEngine(goals: [goal], allocations: [allocation], accounts: [account], transactions: [overdraft])
        let overdraftSummary = try earmarkSummary(overdraftEngine, account.id)
        #expect(overdraftSummary.currentBalanceMinor == -500)
        #expect(overdraftSummary.positiveBalanceMinor == 0)
        #expect(overdraftSummary.earmarkedMinor == 800)
        #expect(overdraftSummary.availableMinor == -800)
        #expect(overdraftSummary.fundingShortfallMinor == 800)
        let overdraftView = try savingsGoalView(overdraftEngine, goal.id)
        #expect(overdraftView.netAllocatedMinor == 800)
        #expect(overdraftView.hasFundingShortfall)

        // 多个目标共用同一余额不足的账户：两者都标记受影响，账户级缺口只算一次
        let otherGoal = makeSavingsGoal(name: "应急金", target: 300)
        let otherAllocation = SavingsAllocation(goalID: otherGoal.id, accountID: account.id, signedAmountMinor: 150, occurredAt: at(2026, 1, 12))
        let sharedEngine = makeSavingsEngine(goals: [goal, otherGoal], allocations: [allocation, otherAllocation], accounts: [account], transactions: [spend])
        let sharedSummary = try earmarkSummary(sharedEngine, account.id)
        #expect(sharedSummary.earmarkedMinor == 950) // 800 + 150
        #expect(sharedSummary.fundingShortfallMinor == 450) // 950 - 500
        let sharedGoal = try savingsGoalView(sharedEngine, goal.id)
        let sharedOther = try savingsGoalView(sharedEngine, otherGoal.id)
        #expect(sharedGoal.hasFundingShortfall)
        #expect(sharedOther.hasFundingShortfall)
        #expect(sharedGoal.fundingShortfallAccountIDs == [account.id])
        #expect(sharedOther.fundingShortfallAccountIDs == [account.id])
        #expect(sharedGoal.netAllocatedMinor == 800)
        #expect(sharedOther.netAllocatedMinor == 150)
    }

    @Test("Savings：完成/归档/取消时 release 按 (goal,account) 净额生成负额列表；retain 不改动；目标删除不自动释放")
    func savingsClosureReleaseAndRetainPlans() throws {
        let accountA = makeAssetAccount(name: "现金A", currency: "CNY", initial: 1000)
        let accountB = makeAssetAccount(name: "储蓄B", currency: "CNY", initial: 500, typeID: savingsTypeID)
        let accountC = makeAssetAccount(name: "现金C", currency: "CNY", initial: 200)
        let goal = makeSavingsGoal(name: "旅行", target: 1000)
        let otherGoal = makeSavingsGoal(name: "应急金", target: 300)

        let allocations = [
            SavingsAllocation(goalID: goal.id, accountID: accountA.id, signedAmountMinor: 300, occurredAt: at(2026, 1, 5)),
            SavingsAllocation(goalID: goal.id, accountID: accountA.id, signedAmountMinor: -20, occurredAt: at(2026, 1, 6)),
            SavingsAllocation(goalID: goal.id, accountID: accountB.id, signedAmountMinor: 120, occurredAt: at(2026, 1, 7)),
            // C 账户上净额 0（分配 100 再释放 100）：无需生成释放记录
            SavingsAllocation(goalID: goal.id, accountID: accountC.id, signedAmountMinor: 100, occurredAt: at(2026, 1, 8)),
            SavingsAllocation(goalID: goal.id, accountID: accountC.id, signedAmountMinor: -100, occurredAt: at(2026, 1, 9)),
            SavingsAllocation(goalID: otherGoal.id, accountID: accountA.id, signedAmountMinor: 100, occurredAt: at(2026, 1, 10))
        ]
        let engine = makeSavingsEngine(goals: [goal, otherGoal], allocations: allocations, accounts: [accountA, accountB, accountC])
        let occurredAt = at(2026, 2, 1, 12, 30)

        // 释放上限按 (goal, account) 净额，而不是账户全部目标 earmark：A 账户 earmark 合计 380（goal 280 + other 100），
        // 但 goal 在 A 只能释放 280
        #expect(try engine.validateRelease(goalID: goal.id, accountID: accountA.id, amountMinor: 280) == .allowed(limitMinor: 280))
        #expect(try engine.validateRelease(goalID: goal.id, accountID: accountA.id, amountMinor: 281) == .rejected(.exceedsEarmarked(requestedMinor: 281, earmarkedMinor: 280)))

        // 完成/归档/取消任一状态都按同一净额规则生成释放计划
        for status in [SavingsGoalStatus.completed, .archived, .cancelled] {
            var closedGoal = goal
            closedGoal.status = status
            let plan = try engine.releasePlan(for: closedGoal, disposition: .release, occurredAt: occurredAt)
            #expect(plan.goalStatus == status)
            #expect(plan.disposition == .release)
            #expect(plan.isRetain == false)
            #expect(plan.isEmpty == false)
            #expect(plan.items.count == 2) // A: 300-20=280；B: 120；C 净额 0 不生成
            #expect(plan.items.map(\.accountID) == [accountA.id, accountB.id])
            #expect(plan.items.map(\.netAllocatedMinor) == [280, 120])
            #expect(plan.items.map(\.releaseAmountMinor) == [280, 120])
            #expect(plan.items.map(\.signedAmountMinor) == [-280, -120])
            #expect(plan.totalReleaseMinor == 400)
            #expect(plan.allocations.count == 2)
            #expect(plan.allocations.map(\.signedAmountMinor) == [-280, -120])
            #expect(plan.allocations.allSatisfy { $0.goalID == goal.id && $0.occurredAt == occurredAt })
            #expect(plan.allocations.allSatisfy { $0.accountID == accountA.id || $0.accountID == accountB.id })
        }

        // 完成状态：release 计划重试确定性（同 ID、同内容）
        var completed = goal
        completed.status = .completed
        let releasePlan = try engine.releasePlan(for: completed, disposition: .release, occurredAt: occurredAt)
        let retried = try engine.releasePlan(for: completed, disposition: .release, occurredAt: occurredAt)
        #expect(retried == releasePlan)
        #expect(retried.allocations.map(\.id) == releasePlan.allocations.map(\.id))
        #expect(Set(releasePlan.allocations.map(\.id)).count == 2)
        // 不同发生时间 -> 不同确定性 ID（避免把两次不同关闭动作混为一笔）
        let laterPlan = try engine.releasePlan(for: completed, disposition: .release, occurredAt: at(2026, 2, 2))
        #expect(Set(laterPlan.allocations.map(\.id)).isDisjoint(with: Set(releasePlan.allocations.map(\.id))))

        // retain：不产生任何分配记录，earmark 原样保留
        let retainPlan = try engine.releasePlan(for: completed, disposition: .retain, occurredAt: occurredAt)
        #expect(retainPlan.isRetain)
        #expect(retainPlan.isEmpty)
        #expect(retainPlan.items.isEmpty)
        #expect(retainPlan.allocations.isEmpty)
        #expect(retainPlan.totalReleaseMinor == 0)

        // 按目标 ID 入口：与按目标对象入口的 items/allocations 一致；缺失目标返回 nil
        let planByID = try #require(try engine.releasePlan(forGoalID: goal.id, disposition: .release, occurredAt: occurredAt))
        #expect(planByID.items == releasePlan.items)
        #expect(planByID.allocations == releasePlan.allocations)
        #expect(planByID.goalStatus == .active) // 按 ID 时使用引擎中的目标记录
        let missingPlan = try engine.releasePlan(forGoalID: UUID(), disposition: .release, occurredAt: occurredAt)
        #expect(missingPlan == nil)

        // 模拟 store 落库 release 负额：目标净额归零；其它目标 earmark 不变；账户真实余额与交易不变
        let releasedEngine = makeSavingsEngine(
            goals: [goal, otherGoal],
            allocations: allocations + releasePlan.allocations,
            accounts: [accountA, accountB, accountC]
        )
        let releasedGoal = try savingsGoalView(releasedEngine, goal.id)
        #expect(releasedGoal.netAllocatedMinor == 0)
        #expect(releasedGoal.accountEarmarks.isEmpty)
        #expect(releasedGoal.remainingMinor == 1000)
        #expect(releasedGoal.isReached == false)
        let otherView = try savingsGoalView(releasedEngine, otherGoal.id)
        #expect(otherView.netAllocatedMinor == 100)
        let releasedSummaryA = try earmarkSummary(releasedEngine, accountA.id)
        #expect(releasedSummaryA.currentBalanceMinor == 1000)
        #expect(releasedSummaryA.earmarkedMinor == 100) // 只剩其它目标
        #expect(releasedSummaryA.availableMinor == 900)
        #expect(releasedSummaryA.goalIDs == [otherGoal.id])
        let releasedSummaryB = try earmarkSummary(releasedEngine, accountB.id)
        #expect(releasedSummaryB.earmarkedMinor == 0)
        #expect(releasedSummaryB.availableMinor == 500)
        let releasedSummaryC = try earmarkSummary(releasedEngine, accountC.id)
        #expect(releasedSummaryC.earmarkedMinor == 0)
        #expect(releasedEngine.transactions.isEmpty)
        // 再读原始引擎：未受任何影响（纯计算）
        #expect(try savingsGoalView(engine, goal.id).netAllocatedMinor == 400)

        // retain（关闭后保留）：earmark 原样保留，不自动释放；关闭目标仍计入账户净 earmark
        let retainedEngine = makeSavingsEngine(goals: [completed, otherGoal], allocations: allocations, accounts: [accountA, accountB, accountC])
        let retainedGoal = try savingsGoalView(retainedEngine, goal.id)
        #expect(retainedGoal.netAllocatedMinor == 400)
        #expect(retainedGoal.accountEarmarks.map(\.netAllocatedMinor) == [280, 120])
        #expect(retainedGoal.accountEarmarks.count == 2) // C 净额 0 不列出
        let retainedSummaryA = try earmarkSummary(retainedEngine, accountA.id)
        #expect(retainedSummaryA.earmarkedMinor == 380) // 280 + other 100
        #expect(retainedSummaryA.availableMinor == 620)

        // 目标已删除（goals 不再包含它）但分配记录仍在：不自动释放，孤立 earmark 仍占用账户可分配额
        let orphanEngine = makeSavingsEngine(goals: [otherGoal], allocations: allocations, accounts: [accountA, accountB, accountC])
        let orphanSummaryA = try earmarkSummary(orphanEngine, accountA.id)
        #expect(orphanSummaryA.earmarkedMinor == 380) // 280 + other 100
        #expect(orphanSummaryA.availableMinor == 620)
        #expect(Set(orphanSummaryA.goalIDs) == Set([goal.id, otherGoal.id]))
        let orphanSummaryB = try orphanEngine.accountEarmarkSummary(forAccountID: accountB.id)
        #expect(orphanSummaryB?.earmarkedMinor == 120)
        #expect(orphanEngine.transactions.isEmpty)
        let orphanGoalView = try orphanEngine.goalView(forGoalID: goal.id)
        #expect(orphanGoalView == nil)
    }

    @Test("Savings：目标进度可达/超目标如实展示；目标额 0、负净分配等边界安全")
    func savingsGoalProgressBounds() throws {
        let account = makeAssetAccount(name: "现金", currency: "CNY", initial: 2000)
        let goal = makeSavingsGoal(name: "旅行", target: 1000)
        let overAllocation = SavingsAllocation(
            goalID: goal.id,
            accountID: account.id,
            signedAmountMinor: 1200,
            occurredAt: at(2026, 1, 5)
        )
        let engine = makeSavingsEngine(goals: [goal], allocations: [overAllocation], accounts: [account])
        let view = try savingsGoalView(engine, goal.id)
        #expect(view.netAllocatedMinor == 1200)
        #expect(view.remainingMinor == 0)
        #expect(view.excessMinor == 200)
        #expect(view.isReached)
        #expect(view.isOverTarget)
        #expect(view.progressBasisPoints == 12000)
        #expect(view.progressRatio == Decimal(1200) / Decimal(1000))
        #expect(view.clampedProgressRatio == 1)
        // 不设目标额封顶：余额 2000 中已占 1200，仍可再分配 800（会继续超过目标，允许）
        #expect(try engine.validateNewAllocation(goalID: goal.id, accountID: account.id, amountMinor: 800) == .allowed(limitMinor: 800))
        #expect(try engine.validateNewAllocation(goalID: goal.id, accountID: account.id, amountMinor: 801) == .rejected(.exceedsAvailable(requestedMinor: 801, availableMinor: 800)))

        // 目标额 0：不崩溃，比率 nil；净额 0 视为达成但不算超目标
        let zeroGoal = makeSavingsGoal(name: "零目标", target: 0)
        let zeroEngine = makeSavingsEngine(goals: [zeroGoal], allocations: [], accounts: [account])
        let zeroView = try savingsGoalView(zeroEngine, zeroGoal.id)
        #expect(zeroView.progressRatio == nil)
        #expect(zeroView.progressBasisPoints == nil)
        #expect(zeroView.remainingMinor == 0)
        #expect(zeroView.excessMinor == 0)
        #expect(zeroView.isReached)
        #expect(zeroView.isOverTarget == false)
        #expect(zeroView.clampedProgressRatio == 0)
        let zeroAlloc = SavingsAllocation(goalID: zeroGoal.id, accountID: account.id, signedAmountMinor: 50, occurredAt: at(2026, 1, 6))
        let zeroPositiveEngine = makeSavingsEngine(goals: [zeroGoal], allocations: [zeroAlloc], accounts: [account])
        let zeroPositiveView = try savingsGoalView(zeroPositiveEngine, zeroGoal.id)
        #expect(zeroPositiveView.progressRatio == nil)
        #expect(zeroPositiveView.progressBasisPoints == nil)
        #expect(zeroPositiveView.isReached)
        #expect(zeroPositiveView.isOverTarget)
        #expect(zeroPositiveView.excessMinor == 50)
        #expect(zeroPositiveView.clampedProgressRatio == 1)

        // 异常历史数据：净已分配为负（释放多于分配）-> 如实负进度、不触达、不崩溃
        let negativeEngine = makeSavingsEngine(
            goals: [goal],
            allocations: [
                SavingsAllocation(goalID: goal.id, accountID: account.id, signedAmountMinor: 100, occurredAt: at(2026, 1, 6)),
                SavingsAllocation(goalID: goal.id, accountID: account.id, signedAmountMinor: -300, occurredAt: at(2026, 1, 7))
            ],
            accounts: [account]
        )
        let negativeView = try savingsGoalView(negativeEngine, goal.id)
        #expect(negativeView.netAllocatedMinor == -200)
        #expect(negativeView.isNegativeNetAllocated)
        #expect(negativeView.remainingMinor == 1200)
        #expect(negativeView.excessMinor == 0)
        #expect(negativeView.isReached == false)
        #expect(negativeView.isOverTarget == false)
        #expect(negativeView.progressBasisPoints == -2000)
        #expect(negativeView.clampedProgressRatio == 0)
        let negativeSummary = try earmarkSummary(negativeEngine, account.id)
        #expect(negativeSummary.earmarkedMinor == -200)
    }

    @Test("Savings：分配到多个账户后按账户净 earmark 汇总；账户收支/余额仅由交易事实决定")
    func savingsAccountEarmarkAggregationAndBalanceProjection() throws {
        let cash = makeAssetAccount(name: "现金", currency: "CNY", initial: 1000)
        let bank = makeAssetAccount(name: "工资卡", currency: "CNY", initial: 5000, typeID: savingsTypeID)
        let goal = makeSavingsGoal(name: "旅行", target: 3000)
        let goal2 = makeSavingsGoal(name: "应急金", target: 2000)

        // 存在真实交易：现金消费 200，工资卡收入 3000 -> 余额 现金 800、工资卡 8000
        let transactions = [
            expenseTx(200, category: foodID, at: at(2026, 1, 10), accountID: cash.id),
            makeTransaction(
                kind: .income,
                at: at(2026, 1, 11),
                allocations: [allocation(salaryID, 3000, direction: .income, currency: "CNY")],
                postings: [Posting(accountID: bank.id, currencyCode: "CNY", signedAmountMinor: 3000)]
            )
        ]
        let allocations = [
            SavingsAllocation(goalID: goal.id, accountID: cash.id, signedAmountMinor: 300, occurredAt: at(2026, 1, 12)),
            SavingsAllocation(goalID: goal.id, accountID: bank.id, signedAmountMinor: 1500, occurredAt: at(2026, 1, 13)),
            SavingsAllocation(goalID: goal2.id, accountID: bank.id, signedAmountMinor: 500, occurredAt: at(2026, 1, 14))
        ]
        let engine = makeSavingsEngine(goals: [goal, goal2], allocations: allocations, accounts: [cash, bank], transactions: transactions)

        // 真实余额来自 BalanceEngine：期初 + postings；earmark 不改变余额
        let cashSummary = try earmarkSummary(engine, cash.id)
        #expect(cashSummary.currentBalanceMinor == 800)
        #expect(cashSummary.earmarkedMinor == 300)
        #expect(cashSummary.availableMinor == 500)
        let bankSummary = try earmarkSummary(engine, bank.id)
        #expect(bankSummary.currentBalanceMinor == 8000)
        #expect(bankSummary.earmarkedMinor == 2000) // 1500 + 500
        #expect(bankSummary.availableMinor == 6000)
        #expect(Set(bankSummary.goalIDs) == Set([goal.id, goal2.id]))

        // 目标净额跨账户合计
        let goalView = try savingsGoalView(engine, goal.id)
        #expect(goalView.netAllocatedMinor == 1800)
        #expect(goalView.remainingMinor == 1200)
        #expect(goalView.allocatableMinor == 6500) // 500 + 6000
        #expect(goalView.accountEarmarks.map(\.netAllocatedMinor) == [300, 1500])
        #expect(goalView.accountEarmarks.map(\.accountName) == ["现金", "工资卡"])
        #expect(goalView.accountEarmarks.allSatisfy { $0.affectsFundingShortfall == false })
        let goal2View = try savingsGoalView(engine, goal2.id)
        #expect(goal2View.netAllocatedMinor == 500)
        #expect(goal2View.remainingMinor == 1500)

        // goalView 的 allocatableMinor = 各合格同币种账户可分配正额度之和
        // 若给新目标：现金 500 + 工资卡 6000 = 6500；尝试 6501 被拒
        let thirdGoal = makeSavingsGoal(name: "新目标", target: 10000)
        let withThird = makeSavingsEngine(goals: [goal, goal2, thirdGoal], allocations: allocations, accounts: [cash, bank], transactions: transactions)
        let thirdView = try savingsGoalView(withThird, thirdGoal.id)
        #expect(thirdView.netAllocatedMinor == 0)
        #expect(thirdView.allocatableMinor == 6500)
        #expect(try withThird.validateNewAllocation(goalID: thirdGoal.id, accountID: cash.id, amountMinor: 500) == .allowed(limitMinor: 500))
        #expect(try withThird.validateNewAllocation(goalID: thirdGoal.id, accountID: cash.id, amountMinor: 501) == .rejected(.exceedsAvailable(requestedMinor: 501, availableMinor: 500)))
        #expect(try withThird.validateNewAllocation(goalID: thirdGoal.id, accountID: bank.id, amountMinor: 6000) == .allowed(limitMinor: 6000))

        // 账户汇总顺序与 accounts 输入一致；真实余额不受 earmark 影响（再次用 BalanceEngine 核对）
        let summaries = try engine.accountEarmarkSummaries()
        #expect(summaries.map(\.accountID) == [cash.id, bank.id])
        let expectedCash = try BalanceEngine.currentBalance(for: cash, transactions: transactions, now: at(2026, 2, 1))
        let expectedBank = try BalanceEngine.currentBalance(for: bank, transactions: transactions, now: at(2026, 2, 1))
        #expect(expectedCash == 800)
        #expect(expectedBank == 8000)
        #expect(cashSummary.currentBalanceMinor == expectedCash)
        #expect(bankSummary.currentBalanceMinor == expectedBank)
    }

    @Test("Savings：隐藏/归档/系统/负债/异币种账户均不计入可新增分配的账户；仅合格账户进入 allocatable")
    func savingsEligibleAccountsFiltering() throws {
        let asset = makeAssetAccount(name: "现金", currency: "CNY", initial: 1000)
        let hidden = makeAssetAccount(name: "隐藏资产", currency: "CNY", initial: 500, isHidden: true)
        let archived = makeAssetAccount(name: "已归档资产", currency: "CNY", initial: 900, isArchived: true)
        let liability = makeAssetAccount(name: "信用卡", currency: "CNY", initial: 0, typeID: creditCardTypeID)
        let usd = makeAssetAccount(name: "美元现金", currency: "USD", initial: 800)
        let system = makeAssetAccount(name: "分账应付", currency: "CNY", initial: 0, systemKind: .payable)
        let goal = makeSavingsGoal(name: "旅行", target: 5000)
        let accounts = [asset, hidden, archived, liability, usd, system]
        let engine = makeSavingsEngine(goals: [goal], allocations: [], accounts: accounts)

        let eligible = try engine.eligibleAccounts(forGoalID: goal.id)
        #expect(eligible.map(\.accountID) == [asset.id, hidden.id])
        #expect(eligible.map(\.allocatableMinor) == [1000, 500])
        let view = try savingsGoalView(engine, goal.id)
        #expect(view.allocatableMinor == 1500)
        // 各不合格账户明确拒绝
        #expect(try engine.validateNewAllocation(goalID: goal.id, accountID: archived.id, amountMinor: 1) == .rejected(.accountArchived("已归档资产")))
        #expect(try engine.validateNewAllocation(goalID: goal.id, accountID: liability.id, amountMinor: 1) == .rejected(.accountNotAsset("信用卡")))
        #expect(try engine.validateNewAllocation(goalID: goal.id, accountID: usd.id, amountMinor: 1) == .rejected(.currencyMismatch(goalCurrency: "CNY", accountCurrency: "USD")))
        #expect(try engine.validateNewAllocation(goalID: goal.id, accountID: system.id, amountMinor: 1) == .rejected(.accountIsSystem("分账应付")))
        // 汇总仍列出所有账户（供设置/诊断），但只有合格账户可分配
        let summaries = try engine.accountEarmarkSummaries()
        #expect(summaries.count == accounts.count)
        #expect(summaries.filter(\.isEligibleForNewAllocation).map(\.accountID) == [asset.id, hidden.id, usd.id])
        #expect(summaries.allSatisfy { $0.earmarkedMinor == 0 && $0.availableMinor == $0.positiveBalanceMinor })
    }
}
