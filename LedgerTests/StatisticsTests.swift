import Foundation
import Testing
@testable import LedgerCore

// `Category` 与 Objective-C runtime 的 `Category`、`Tag` 与 Testing 的 `Tag` 在同时导入 Foundation/Testing 时会同名，
// 这里在文件作用域显式绑定到 LedgerCore 的领域类型。
private typealias Category = LedgerCore.Category
private typealias Tag = LedgerCore.Tag

// MARK: - 统计引擎测试脚手架
//
// 所有交易都用现有 LedgerCore 模型手工构造：postings 的合并规则（同一账户合并为一条 posting、
// 手续费与本金合并、role 合并规则）与 `TransactionValidator` 保持一致；allocations / refundDetails /
// sharedExpenseDetails 等与校验器产出结构一致。测试只断言公开统计 API 的结果。

private let cny = "CNY"
private let aud = "AUD"
private let jpy = "JPY"
private let kwd = "KWD"

// MARK: Dates

private func gregorianDate(
    _ year: Int,
    _ month: Int,
    _ day: Int,
    _ hour: Int = 0,
    _ minute: Int = 0,
    _ second: Int = 0,
    timeZoneID: String
) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: timeZoneID)!
    return calendar.date(from: DateComponents(
        year: year,
        month: month,
        day: day,
        hour: hour,
        minute: minute,
        second: second
    ))!
}

private func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
    gregorianDate(year, month, day, hour, minute, second, timeZoneID: "UTC")
}

private func local(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0, in timeZoneID: String) -> Date {
    gregorianDate(year, month, day, hour, minute, second, timeZoneID: timeZoneID)
}

private func makeReportingCalendar(_ timeZoneID: String = "UTC", firstWeekday: Int = 2) -> ReportingCalendar {
    try! ReportingCalendar(timeZoneID: timeZoneID, firstWeekday: firstWeekday)
}

// MARK: Entities

private func makeAccount(
    _ name: String,
    currency: String = "CNY",
    initial: Int64 = 0,
    opening: Date,
    sortOrder: Int = 0,
    archived: Bool = false,
    hidden: Bool = false,
    systemKind: SystemAccountKind? = nil
) -> Account {
    Account(
        name: name,
        typeID: UUID(),
        currencyCode: currency,
        initialBalanceMinor: initial,
        openingDate: opening,
        sortOrder: sortOrder,
        isHidden: hidden,
        isArchived: archived,
        systemKind: systemKind
    )
}

private func makeCategory(
    _ name: String,
    direction: CategoryDirection = .expense,
    parent: Category? = nil,
    sortOrder: Int = 0,
    archived: Bool = false,
    isSystem: Bool = false
) -> Category {
    Category(
        name: name,
        direction: direction,
        parentID: parent?.id,
        sortOrder: sortOrder,
        archived: archived,
        isSystem: isSystem
    )
}

private func makeTag(_ name: String, colorHex: String = "#5856D6", archived: Bool = false) -> Tag {
    Tag(name: name, colorHex: colorHex, archived: archived)
}

private func makeCounterparty(_ name: String, kind: CounterpartyKind = .merchant, archived: Bool = false) -> Counterparty {
    Counterparty(name: name, kind: kind, archived: archived)
}

// MARK: Transactions

private func makeTransaction(
    kind: TransactionKind,
    occurredAt: Date,
    postings: [Posting],
    allocations: [Allocation] = [],
    logicalID: UUID = UUID(),
    tagIDs: [UUID] = [],
    counterpartyID: UUID? = nil,
    originalTransactionID: UUID? = nil,
    transferDetails: TransferDetails? = nil,
    adjustmentDetails: AdjustmentDetails? = nil,
    refundDetails: RefundDetails? = nil,
    sharedExpenseDetails: SharedExpenseDetails? = nil,
    settlementDetails: SharedSettlementDetails? = nil,
    note: String? = nil,
    deletedAt: Date? = nil
) -> TransactionAggregate {
    TransactionAggregate(
        logicalID: logicalID,
        kind: kind,
        occurredAt: occurredAt,
        eventTimeZoneID: "UTC",
        note: note,
        counterpartyID: counterpartyID,
        tagIDs: tagIDs,
        postings: postings,
        allocations: allocations,
        originalTransactionID: originalTransactionID,
        transferDetails: transferDetails,
        adjustmentDetails: adjustmentDetails,
        refundDetails: refundDetails,
        sharedExpenseDetails: sharedExpenseDetails,
        settlementDetails: settlementDetails,
        deletedAt: deletedAt
    )
}

private func makeIncome(
    _ amount: Int64,
    account: Account,
    category: Category,
    at date: Date,
    tags: [Tag] = [],
    counterparty: Counterparty? = nil,
    id: UUID = UUID(),
    deletedAt: Date? = nil
) -> TransactionAggregate {
    makeTransaction(
        kind: .income,
        occurredAt: date,
        postings: [Posting(accountID: account.id, currencyCode: account.currencyCode, signedAmountMinor: amount)],
        allocations: [
            Allocation(categoryID: category.id, direction: .income, currencyCode: account.currencyCode, signedAmountMinor: amount)
        ],
        logicalID: id,
        tagIDs: tags.map(\.id),
        counterpartyID: counterparty?.id,
        deletedAt: deletedAt
    )
}

private func makeExpense(
    _ amount: Int64,
    account: Account,
    allocations: [(Category, Int64)],
    at date: Date,
    tags: [Tag] = [],
    counterparty: Counterparty? = nil,
    id: UUID = UUID(),
    deletedAt: Date? = nil
) -> TransactionAggregate {
    makeTransaction(
        kind: .expense,
        occurredAt: date,
        postings: [Posting(accountID: account.id, currencyCode: account.currencyCode, signedAmountMinor: -amount)],
        allocations: allocations.map {
            Allocation(categoryID: $0.0.id, direction: .expense, currencyCode: account.currencyCode, signedAmountMinor: $0.1)
        },
        logicalID: id,
        tagIDs: tags.map(\.id),
        counterpartyID: counterparty?.id,
        deletedAt: deletedAt
    )
}

/// 构造退款（原交易为 expense）或收入冲回（原交易为 income）：独立交易、链接原交易与原 allocation，
/// allocation 为原方向负金额，账户 posting 为支出退款 +amount / 收入冲回 -amount。
private func makeRefund(
    _ amount: Int64,
    of original: TransactionAggregate,
    to account: Account,
    at date: Date,
    allocationIndex: Int = 0,
    tags: [Tag]? = nil,
    id: UUID = UUID(),
    deletedAt: Date? = nil
) -> TransactionAggregate {
    let originalAllocation = original.allocations[allocationIndex]
    let isExpenseRefund = original.kind == .expense
    let postingAmount = isExpenseRefund ? amount : -amount
    let allocation = Allocation(
        categoryID: originalAllocation.categoryID,
        direction: originalAllocation.direction,
        currencyCode: originalAllocation.currencyCode,
        signedAmountMinor: -amount,
        originalAllocationID: originalAllocation.id
    )
    let details = RefundDetails(
        originalTransactionID: original.logicalID,
        originalKind: original.kind,
        lines: [
            RefundLine(
                originalAllocationID: originalAllocation.id,
                categoryID: originalAllocation.categoryID,
                amountMinor: amount
            )
        ]
    )
    return makeTransaction(
        kind: .refund,
        occurredAt: date,
        postings: [Posting(accountID: account.id, currencyCode: account.currencyCode, signedAmountMinor: postingAmount)],
        allocations: [allocation],
        logicalID: id,
        tagIDs: tags?.map(\.id) ?? original.tagIDs,
        counterpartyID: original.counterpartyID,
        originalTransactionID: original.logicalID,
        refundDetails: details,
        deletedAt: deletedAt
    )
}

/// 构造转账；同一账户上的 posting 合并（与 TransactionValidator.addOrMergePosting 一致）。
/// 手续费账户默认等于源账户：源账户 posting 会合并为 -(sourceAmount + fee)，role 保持 .account，
/// 只能通过 `TransferDetails.fee` 才能把手续费从本金中拆出。
private func makeTransfer(
    _ sourceAmount: Int64,
    from source: Account,
    to target: Account,
    targetAmount: Int64? = nil,
    fee: (account: Account, amount: Int64, category: Category)? = nil,
    at date: Date,
    id: UUID = UUID(),
    deletedAt: Date? = nil
) -> TransactionAggregate {
    let resolvedTargetAmount = targetAmount ?? sourceAmount
    var postings: [Posting] = []

    func addOrMerge(_ account: Account, _ signed: Int64, role: PostingRole) {
        if let index = postings.firstIndex(where: { $0.accountID == account.id }) {
            var merged = postings[index]
            merged.signedAmountMinor += signed
            if merged.role == .fee && role == .account { merged.role = .account }
            postings[index] = merged
        } else {
            postings.append(Posting(
                accountID: account.id,
                currencyCode: account.currencyCode,
                signedAmountMinor: signed,
                role: role
            ))
        }
    }

    addOrMerge(source, -sourceAmount, role: .account)
    addOrMerge(target, resolvedTargetAmount, role: .account)

    var allocations: [Allocation] = []
    var feeDetails: TransferFeeDetails?
    if let fee {
        addOrMerge(fee.account, -fee.amount, role: .fee)
        allocations.append(Allocation(
            categoryID: fee.category.id,
            direction: .expense,
            currencyCode: fee.account.currencyCode,
            signedAmountMinor: fee.amount,
            note: "转账手续费"
        ))
        feeDetails = TransferFeeDetails(
            accountID: fee.account.id,
            currencyCode: fee.account.currencyCode,
            amountMinor: fee.amount,
            categoryID: fee.category.id,
            note: "转账手续费"
        )
    }

    return makeTransaction(
        kind: .transfer,
        occurredAt: date,
        postings: postings,
        allocations: allocations,
        logicalID: id,
        transferDetails: TransferDetails(
            sourceAccountID: source.id,
            targetAccountID: target.id,
            sourceAmountMinor: sourceAmount,
            targetAmountMinor: resolvedTargetAmount,
            sourceCurrencyCode: source.currencyCode,
            targetCurrencyCode: target.currencyCode,
            fee: feeDetails
        ),
        deletedAt: deletedAt
    )
}

private func makeAdjustment(
    _ difference: Int64,
    account: Account,
    at date: Date,
    id: UUID = UUID(),
    deletedAt: Date? = nil
) -> TransactionAggregate {
    makeTransaction(
        kind: .adjustment,
        occurredAt: date,
        postings: [Posting(accountID: account.id, currencyCode: account.currencyCode, signedAmountMinor: difference)],
        logicalID: id,
        adjustmentDetails: AdjustmentDetails(
            accountID: account.id,
            actualBalanceMinor: 0,
            bookBalanceMinor: -difference,
            differenceMinor: difference,
            reason: "测试校准"
        ),
        deletedAt: deletedAt
    )
}

/// “我先付”分账：付款账户 -总额、应收内部账户 +他人份额；expense allocations 仅为本人份额（可拆分）。
private func makeSharedExpenseIPaid(
    total: Int64,
    ownAllocations: [(Category, Int64)],
    payer: Account,
    receivable: Account,
    participants: [(counterparty: Counterparty, amount: Int64)] = [],
    at date: Date,
    id: UUID = UUID(),
    deletedAt: Date? = nil
) -> TransactionAggregate {
    let own = ownAllocations.reduce(Int64(0)) { $0 + $1.1 }
    let others = participants.reduce(Int64(0)) { $0 + $1.amount }
    let builtParticipants: [ShareParticipant] = participants.map {
        ShareParticipant(counterpartyID: $0.counterparty.id, allocatedMinor: $0.amount)
    }
    return makeTransaction(
        kind: .sharedExpense,
        occurredAt: date,
        postings: [
            Posting(accountID: payer.id, currencyCode: payer.currencyCode, signedAmountMinor: -total, role: .account),
            Posting(accountID: receivable.id, currencyCode: receivable.currencyCode, signedAmountMinor: others, role: .receivable)
        ],
        allocations: ownAllocations.map {
            Allocation(categoryID: $0.0.id, direction: .expense, currencyCode: payer.currencyCode, signedAmountMinor: $0.1)
        },
        logicalID: id,
        sharedExpenseDetails: SharedExpenseDetails(
            payerKind: .iPaid,
            payerAccountID: payer.id,
            payerCounterpartyID: nil,
            totalMinor: total,
            ownMinor: own,
            participants: builtParticipants,
            currencyCode: payer.currencyCode
        ),
        deletedAt: deletedAt
    )
}

/// “别人先付”分账：应付内部账户 -本人份额；expense allocation 为本人份额；没有本人现金账户腿。
private func makeSharedExpenseOtherPaid(
    own: Int64,
    ownAllocations: [(Category, Int64)],
    payable: Account,
    payer: Counterparty,
    participants: [(counterparty: Counterparty, amount: Int64)] = [],
    at date: Date,
    id: UUID = UUID(),
    deletedAt: Date? = nil
) -> TransactionAggregate {
    let others = participants.reduce(Int64(0)) { $0 + $1.amount }
    let builtParticipants: [ShareParticipant] = participants.map {
        ShareParticipant(counterpartyID: $0.counterparty.id, allocatedMinor: $0.amount)
    }
    return makeTransaction(
        kind: .sharedExpense,
        occurredAt: date,
        postings: [Posting(accountID: payable.id, currencyCode: payable.currencyCode, signedAmountMinor: -own, role: .payable)],
        allocations: ownAllocations.map {
            Allocation(categoryID: $0.0.id, direction: .expense, currencyCode: payable.currencyCode, signedAmountMinor: $0.1)
        },
        logicalID: id,
        sharedExpenseDetails: SharedExpenseDetails(
            payerKind: .otherPaid,
            payerAccountID: nil,
            payerCounterpartyID: payer.id,
            totalMinor: own + others,
            ownMinor: own,
            participants: builtParticipants,
            currencyCode: payable.currencyCode
        ),
        deletedAt: deletedAt
    )
}

/// 分账结算：收款 = 现金 +、应收 -；还款 = 现金 -、应付 +；均无 allocation。
private func makeSharedSettlement(
    direction: SettlementDirection,
    amount: Int64,
    cash: Account,
    systemAccount: Account,
    original: TransactionAggregate,
    participantID: UUID? = nil,
    counterparty: Counterparty,
    at date: Date,
    id: UUID = UUID(),
    deletedAt: Date? = nil
) -> TransactionAggregate {
    var postings: [Posting] = []
    switch direction {
    case .receive:
        postings.append(Posting(accountID: cash.id, currencyCode: cash.currencyCode, signedAmountMinor: amount, role: .account))
        postings.append(Posting(accountID: systemAccount.id, currencyCode: systemAccount.currencyCode, signedAmountMinor: -amount, role: .receivable))
    case .pay:
        postings.append(Posting(accountID: cash.id, currencyCode: cash.currencyCode, signedAmountMinor: -amount, role: .account))
        postings.append(Posting(accountID: systemAccount.id, currencyCode: systemAccount.currencyCode, signedAmountMinor: amount, role: .payable))
    }
    return makeTransaction(
        kind: .sharedSettlement,
        occurredAt: date,
        postings: postings,
        logicalID: id,
        counterpartyID: counterparty.id,
        originalTransactionID: original.logicalID,
        settlementDetails: SharedSettlementDetails(
            originalTransactionID: original.logicalID,
            participantID: participantID,
            counterpartyID: counterparty.id,
            direction: direction,
            amountMinor: amount,
            currencyCode: cash.currencyCode
        ),
        deletedAt: deletedAt
    )
}

private func makeEngine(
    transactions: [TransactionAggregate],
    accounts: [Account] = [],
    categories: [Category] = [],
    tags: [Tag] = [],
    counterparties: [Counterparty] = [],
    timeZoneID: String = "UTC",
    firstWeekday: Int = 2
) -> StatisticsEngine {
    StatisticsEngine(
        transactions: transactions,
        accounts: accounts,
        categories: categories,
        tags: tags,
        counterparties: counterparties,
        calendar: makeReportingCalendar(timeZoneID, firstWeekday: firstWeekday)
    )
}

private func sum(_ values: [Int64]) -> Int64 {
    values.reduce(0, +)
}

// MARK: - 1. 收支概览

@Suite("Statistics 收支概览")
struct StatisticsOverviewTests {
    @Test("七项金额：拆分、收入冲回、退款、转账与校准各归其位")
    func sevenAmountsWithSplitReversalRefundTransferAdjustment() throws {
        let a = makeAccount("银行卡", initial: 100_000, opening: utc(2026, 1, 1))
        let b = makeAccount("储蓄", initial: 0, opening: utc(2026, 1, 1), sortOrder: 1)
        let food = makeCategory("餐饮", sortOrder: 0)
        let daily = makeCategory("日用品", sortOrder: 1)
        let salary = makeCategory("工资", direction: .income, sortOrder: 0)

        let income = makeIncome(10_000, account: a, category: salary, at: utc(2026, 1, 5))
        let expense1 = makeExpense(1_234, account: a, allocations: [(food, 1_234)], at: utc(2026, 1, 6))
        let expense2 = makeExpense(10_000, account: a, allocations: [(food, 6_000), (daily, 4_000)], at: utc(2026, 1, 7))
        let reversal = makeRefund(300, of: income, to: a, at: utc(2026, 1, 8))
        let refund = makeRefund(300, of: expense1, to: a, at: utc(2026, 1, 9))
        let transfer = makeTransfer(20_000, from: a, to: b, at: utc(2026, 1, 10))
        let adjustment = makeAdjustment(2_000, account: a, at: utc(2026, 1, 11))

        let engine = makeEngine(
            transactions: [income, expense1, expense2, reversal, refund, transfer, adjustment],
            accounts: [a, b],
            categories: [food, daily, salary]
        )
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1))
        let overview = try engine.overview(range: range, currency: cny)

        #expect(overview.currencyCode == cny)
        #expect(overview.range == range)
        // 收入 10000 − 收入冲回 300 = 净收入 9700
        #expect(overview.grossIncomeMinor == 10_000)
        #expect(overview.incomeReversalMinor == 300)
        #expect(overview.netIncomeMinor == 9_700)
        // 支出 1234 + 10000 = 11234 − 退款 300 = 净支出 10934
        #expect(overview.grossExpenseMinor == 11_234)
        #expect(overview.refundMinor == 300)
        #expect(overview.netExpenseMinor == 10_934)
        // 结余 = 9700 − 10934
        #expect(overview.balanceMinor == -1_234)
        #expect(overview.netMinor == -1_234)
        // 参与收支统计的交易：收入、两笔支出、冲回、退款 = 5（转账/校准无 allocation）
        #expect(overview.transactionCount == 5)
        #expect(overview.incomeAllocationCount == 2)
        #expect(overview.expenseAllocationCount == 4)
        #expect(!overview.hasNegativeNetExpense)
        #expect(!overview.hasNegativeNetIncome)
    }

    @Test("T09 跨月退款：本月只有退款时净支出为负；退款不计收入、不计新支出")
    func crossMonthRefundsProduceNegativeNetExpense() throws {
        let a = makeAccount("银行卡", initial: 100_000, opening: utc(2025, 12, 1))
        let food = makeCategory("餐饮")
        let salary = makeCategory("工资", direction: .income)

        let janExpense = makeExpense(10_000, account: a, allocations: [(food, 10_000)], at: utc(2026, 1, 15))
        let refund1 = makeRefund(3_000, of: janExpense, to: a, at: utc(2026, 2, 3))
        let refund2 = makeRefund(2_000, of: janExpense, to: a, at: utc(2026, 2, 10))
        // 一笔真实收入用于确认退款不混入收入
        let febIncome = makeIncome(5_000, account: a, category: salary, at: utc(2026, 2, 20))

        let engine = makeEngine(
            transactions: [janExpense, refund1, refund2, febIncome],
            accounts: [a],
            categories: [food, salary]
        )

        let january = DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1))
        let february = DateRange(start: utc(2026, 2, 1), end: utc(2026, 3, 1))

        let jan = try engine.overview(range: january, currency: cny)
        #expect(jan.grossExpenseMinor == 10_000)
        #expect(jan.refundMinor == 0)
        #expect(jan.netExpenseMinor == 10_000)
        #expect(jan.grossIncomeMinor == 0)

        let feb = try engine.overview(range: february, currency: cny)
        #expect(feb.grossExpenseMinor == 0)
        #expect(feb.refundMinor == 5_000)
        #expect(feb.netExpenseMinor == -5_000)
        #expect(feb.hasNegativeNetExpense)
        // 退款不是收入：总收入仅 5000（工资），净收入 5000
        #expect(feb.grossIncomeMinor == 5_000)
        #expect(feb.incomeReversalMinor == 0)
        #expect(feb.netIncomeMinor == 5_000)
        // 结余 = 5000 − (−5000) = 10000
        #expect(feb.balanceMinor == 10_000)
        // 两笔退款 + 一笔收入
        #expect(feb.transactionCount == 3)
        #expect(feb.expenseAllocationCount == 2)
    }

    @Test("多币种各算各的：CNY/AUD/JPY/KWD 互不混算，币种必须明确")
    func currencyIsolationAndExplicitCurrency() throws {
        let cnyAccount = makeAccount("人民币卡", currency: cny, initial: 100_000, opening: utc(2026, 1, 1))
        let audAccount = makeAccount("澳元卡", currency: aud, initial: 50_000, opening: utc(2026, 1, 1), sortOrder: 1)
        let jpyAccount = makeAccount("日元现金", currency: jpy, initial: 0, opening: utc(2026, 1, 1), sortOrder: 2)
        let kwdAccount = makeAccount("第纳尔卡", currency: kwd, initial: 0, opening: utc(2026, 1, 1), sortOrder: 3)
        let food = makeCategory("餐饮")
        let salary = makeCategory("工资", direction: .income)

        let transactions = [
            makeIncome(10_000, account: cnyAccount, category: salary, at: utc(2026, 1, 3)),
            makeExpense(500, account: cnyAccount, allocations: [(food, 500)], at: utc(2026, 1, 4)),
            makeExpense(2_000, account: audAccount, allocations: [(food, 2_000)], at: utc(2026, 1, 5)),
            makeIncome(500, account: jpyAccount, category: salary, at: utc(2026, 1, 6)),
            makeExpense(10_123, account: kwdAccount, allocations: [(food, 10_123)], at: utc(2026, 1, 7))
        ]
        let engine = makeEngine(
            transactions: transactions,
            accounts: [cnyAccount, audAccount, jpyAccount, kwdAccount],
            categories: [food, salary]
        )
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1))

        let cnyOverview = try engine.overview(range: range, currency: cny)
        #expect(cnyOverview.grossIncomeMinor == 10_000)
        #expect(cnyOverview.grossExpenseMinor == 500)
        #expect(cnyOverview.netExpenseMinor == 500)
        #expect(cnyOverview.balanceMinor == 9_500)
        #expect(cnyOverview.transactionCount == 2)

        let audOverview = try engine.overview(range: range, currency: aud)
        #expect(audOverview.grossExpenseMinor == 2_000)
        #expect(audOverview.grossIncomeMinor == 0)
        #expect(audOverview.balanceMinor == -2_000)

        // JPY/KWD 为 0 位 / 3 位小数，全部按最小货币单位精确计算，不做舍入
        let jpyOverview = try engine.overview(range: range, currency: jpy)
        #expect(jpyOverview.grossIncomeMinor == 500)
        #expect(jpyOverview.balanceMinor == 500)
        let kwdOverview = try engine.overview(range: range, currency: kwd)
        #expect(kwdOverview.grossExpenseMinor == 10_123)
        #expect(kwdOverview.balanceMinor == -10_123)

        // 小写/带空白的币种会规范化；未受支持的币种必须显式报错
        let lower = try engine.overview(range: range, currency: " cny ")
        #expect(lower == cnyOverview)
        #expect(throws: StatisticsError.invalidCurrency("XXX")) {
            _ = try engine.overview(range: range, currency: "XXX")
        }
        #expect(throws: StatisticsError.invalidCurrency("  ")) {
            _ = try engine.overview(range: range, currency: "  ")
        }
    }

    @Test("金额只取 [start, end)：起点含、终点不含；tombstone 不参与；非法区间报错")
    func rangeBoundariesTombstonesAndInvalidRange() throws {
        let a = makeAccount("银行卡", initial: 100_000, opening: utc(2026, 1, 1))
        let food = makeCategory("餐饮")
        let salary = makeCategory("工资", direction: .income)

        let before = makeExpense(1_000, account: a, allocations: [(food, 1_000)], at: utc(2026, 1, 31, 23, 59, 59))
        let atStart = makeExpense(2_000, account: a, allocations: [(food, 2_000)], at: utc(2026, 2, 1))
        let inside = makeIncome(3_000, account: a, category: salary, at: utc(2026, 2, 15, 12, 30))
        let atEnd = makeExpense(4_000, account: a, allocations: [(food, 4_000)], at: utc(2026, 3, 1))
        let deleted = makeExpense(9_999, account: a, allocations: [(food, 9_999)], at: utc(2026, 2, 20), deletedAt: utc(2026, 2, 21))
        let deletedIncome = makeIncome(8_888, account: a, category: salary, at: utc(2026, 2, 22), deletedAt: utc(2026, 2, 23))

        let engine = makeEngine(
            transactions: [before, atStart, inside, atEnd, deleted, deletedIncome],
            accounts: [a],
            categories: [food, salary]
        )
        let range = DateRange(start: utc(2026, 2, 1), end: utc(2026, 3, 1))
        let overview = try engine.overview(range: range, currency: cny)
        #expect(overview.grossExpenseMinor == 2_000)
        #expect(overview.grossIncomeMinor == 3_000)
        #expect(overview.transactionCount == 2)
        #expect(overview.expenseAllocationCount == 1)
        #expect(overview.incomeAllocationCount == 1)

        // 空区间合法（零值），起点晚于终点报 invalidRange
        let emptyRange = DateRange(start: utc(2026, 2, 1), end: utc(2026, 2, 1))
        let empty = try engine.overview(range: emptyRange, currency: cny)
        #expect(empty == CashFlowOverview.zero(currencyCode: cny, range: emptyRange))
        #expect(empty.transactionCount == 0)
        #expect(throws: StatisticsError.invalidRange) {
            _ = try engine.overview(range: DateRange(start: utc(2026, 3, 1), end: utc(2026, 2, 1)), currency: cny)
        }
    }

    @Test("无数据/空账本：概览全零，不除零；只传 allocations 也可统计")
    func emptyLedgerIsZero() throws {
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1))
        let engine = makeEngine(transactions: [])
        let overview = try engine.overview(range: range, currency: cny)
        #expect(overview == CashFlowOverview.zero(currencyCode: cny, range: range))
        #expect(overview.balanceMinor == 0)
        #expect(overview.transactionCount == 0)
        #expect(overview.incomeAllocationCount == 0)
        #expect(overview.expenseAllocationCount == 0)

        // allocations-only 统计不依赖 accounts/categories 输入：即使没传账户/分类，金额仍按 allocation 汇总
        let a = makeAccount("银行卡", initial: 0, opening: utc(2026, 1, 1))
        let food = makeCategory("餐饮")
        let expense = makeExpense(1_200, account: a, allocations: [(food, 1_200)], at: utc(2026, 1, 5))
        let allocationOnlyEngine = makeEngine(transactions: [expense])
        let allocationOnly = try allocationOnlyEngine.overview(range: range, currency: cny)
        #expect(allocationOnly.grossExpenseMinor == 1_200)
        #expect(allocationOnly.netExpenseMinor == 1_200)
        #expect(allocationOnly.balanceMinor == -1_200)
    }

    @Test("tombstone 对概览/分类/账户/资产趋势/标签/商家/日历一律不生效")
    func deletedTransactionsExcludedEverywhere() throws {
        let a = makeAccount("银行卡", initial: 100_000, opening: utc(2026, 1, 1))
        let b = makeAccount("储蓄", initial: 0, opening: utc(2026, 1, 1), sortOrder: 1)
        let food = makeCategory("餐饮")
        let tag = makeTag("日常")
        let merchant = makeCounterparty("便利店")
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1))

        let live = makeExpense(1_000, account: a, allocations: [(food, 1_000)], at: utc(2026, 1, 10), tags: [tag], counterparty: merchant)
        let deleted = makeExpense(9_000, account: a, allocations: [(food, 9_000)], at: utc(2026, 1, 11), tags: [tag], counterparty: merchant, deletedAt: utc(2026, 1, 12))
        let deletedTransfer = makeTransfer(50_000, from: a, to: b, at: utc(2026, 1, 13), deletedAt: utc(2026, 1, 14))
        let deletedIncome = makeIncome(7_000, account: a, category: makeCategory("工资", direction: .income), at: utc(2026, 1, 15), deletedAt: utc(2026, 1, 16))

        let engine = makeEngine(
            transactions: [live, deleted, deletedTransfer, deletedIncome],
            accounts: [a, b],
            categories: [food],
            tags: [tag],
            counterparties: [merchant]
        )

        let overview = try engine.overview(range: range, currency: cny)
        #expect(overview.grossExpenseMinor == 1_000)
        #expect(overview.grossIncomeMinor == 0)
        #expect(overview.transactionCount == 1)

        let breakdown = try engine.categoryBreakdown(range: range, currency: cny, direction: .expense)
        #expect(breakdown.totalNetMinor == 1_000)
        #expect(breakdown.rows.count == 1)
        #expect(breakdown.rows.first?.netMinor == 1_000)
        #expect(breakdown.transactionCount == 1)

        let accounts = try engine.accountStatistics(range: range, currency: cny)
        #expect(accounts.accounts.count == 2)
        #expect(accounts.statistic(forAccountID: a.id)?.closingBalanceMinor == 99_000)
        #expect(accounts.statistic(forAccountID: a.id)?.transactionCount == 1)
        #expect(accounts.statistic(forAccountID: b.id)?.closingBalanceMinor == 0)
        #expect(accounts.transactionCount == 1)

        let assets = try engine.assetTrend(range: range, currency: cny, unit: .month)
        #expect(assets.opening.netMinor == 100_000)
        #expect(assets.points.first?.netMinor == 99_000)

        let tags = try engine.tagStatistics(range: range, currency: cny)
        #expect(tags.tags.count == 1)
        #expect(tags.tags.first?.netExpenseMinor == 1_000)
        #expect(tags.tags.first?.allTransactionCount == 1)

        let merchants = try engine.merchantStatistics(range: range, currency: cny)
        #expect(merchants.merchants.count == 1)
        #expect(merchants.merchants.first?.netExpenseMinor == 1_000)
        #expect(merchants.merchants.first?.allTransactionCount == 1)

        let calendarDays = try engine.calendarDays(range: range, currency: cny)
        #expect(calendarDays.days.count == 31)
        #expect(calendarDays.days.first(where: { $0.dayKey == "2026-01-10" })?.netExpenseMinor == 1_000)
        #expect(calendarDays.days.first(where: { $0.dayKey == "2026-01-11" })?.netExpenseMinor == 0)
        #expect(calendarDays.days.first(where: { $0.dayKey == "2026-01-11" })?.transactionCount == 0)
        #expect(calendarDays.days.first(where: { $0.dayKey == "2026-01-13" })?.transferCount == 0)
        #expect(calendarDays.overview.grossExpenseMinor == 1_000)
    }
}

// MARK: - 2. 分类统计

@Suite("Statistics 分类统计")
struct StatisticsCategoryTests {
    @Test("一级汇总含二级子级且不重复计入；占比与带符号条形图归一正确")
    func parentRollsUpChildrenWithoutDoubleCount() throws {
        let a = makeAccount("银行卡", initial: 100_000, opening: utc(2026, 1, 1))
        let food = makeCategory("餐饮", sortOrder: 0)
        let breakfast = makeCategory("早餐", parent: food, sortOrder: 0)
        let lunch = makeCategory("午餐", parent: food, sortOrder: 1)
        let transit = makeCategory("交通", sortOrder: 1)

        let split = makeExpense(
            10_000,
            account: a,
            allocations: [(breakfast, 6_000), (lunch, 4_000)],
            at: utc(2026, 1, 5)
        )
        let directOnParent = makeExpense(2_000, account: a, allocations: [(food, 2_000)], at: utc(2026, 1, 6))
        let transitExpense = makeExpense(3_000, account: a, allocations: [(transit, 3_000)], at: utc(2026, 1, 7))

        let engine = makeEngine(
            transactions: [split, directOnParent, transitExpense],
            accounts: [a],
            categories: [food, breakfast, lunch, transit]
        )
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1))
        let breakdown = try engine.categoryBreakdown(range: range, currency: cny, direction: .expense)

        // 总计 = 全部 expense allocations：10000 + 2000 + 3000，不因父子重复而膨胀
        #expect(breakdown.totalGrossMinor == 15_000)
        #expect(breakdown.totalOffsetMinor == 0)
        #expect(breakdown.totalNetMinor == 15_000)
        #expect(breakdown.rows.count == 2)
        #expect(breakdown.transactionCount == 3)
        #expect(breakdown.allocationCount == 4)
        #expect(breakdown.maxAbsoluteNetMinor == 12_000)
        #expect(!breakdown.hasNegativeNet)
        #expect(breakdown.isShareApplicable)

        // 按净额降序：餐饮 12000 > 交通 3000
        let foodRow = breakdown.rows[0]
        #expect(foodRow.categoryID == food.id)
        #expect(foodRow.name == "餐饮")
        #expect(foodRow.parentID == nil)
        #expect(foodRow.direction == .expense)
        // 一级行 = 直接记在餐饮的 2000 + 早餐 6000 + 午餐 4000
        #expect(foodRow.grossMinor == 12_000)
        #expect(foodRow.offsetMinor == 0)
        #expect(foodRow.netMinor == 12_000)
        #expect(foodRow.allocationCount == 3)
        #expect(foodRow.transactionCount == 2)
        #expect(foodRow.share == Decimal(12_000) / Decimal(15_000))
        #expect(foodRow.sharePercent == (Decimal(12_000) / Decimal(15_000)) * 100)
        #expect(foodRow.signedBarFraction == 1.0)
        #expect(foodRow.hasChildren)
        #expect(!foodRow.hasNegativeNet)

        // 二级行只含自身分配，不重复包含父级直接分配或兄弟
        #expect(foodRow.children.count == 2)
        let breakfastRow = foodRow.children[0]
        let lunchRow = foodRow.children[1]
        #expect(breakfastRow.categoryID == breakfast.id)
        #expect(breakfastRow.parentID == food.id)
        #expect(breakfastRow.grossMinor == 6_000)
        #expect(breakfastRow.netMinor == 6_000)
        #expect(breakfastRow.transactionCount == 1)
        #expect(breakfastRow.share == Decimal(6_000) / Decimal(15_000))
        #expect(breakfastRow.signedBarFraction == 1.0)
        #expect(breakfastRow.children.isEmpty)
        #expect(lunchRow.categoryID == lunch.id)
        #expect(lunchRow.parentID == food.id)
        #expect(lunchRow.grossMinor == 4_000)
        #expect(lunchRow.netMinor == 4_000)
        #expect(lunchRow.share == Decimal(4_000) / Decimal(15_000))
        #expect(lunchRow.signedBarFraction == 4_000.0 / 6_000.0)
        #expect(lunchRow.children.isEmpty)
        // 全部行净额相加 == 总净额（父级已含子级，不再把子级另加）
        let allNet = sum(breakdown.rows.map(\.netMinor))
        #expect(allNet == breakdown.totalNetMinor)
        #expect(foodRow.grossMinor == breakfastRow.grossMinor + lunchRow.grossMinor + 2_000)

        let transitRow = breakdown.rows[1]
        #expect(transitRow.categoryID == transit.id)
        #expect(transitRow.grossMinor == 3_000)
        #expect(transitRow.netMinor == 3_000)
        #expect(transitRow.share == Decimal(3_000) / Decimal(15_000))
        #expect(transitRow.signedBarFraction == 3_000.0 / 12_000.0)
        #expect(transitRow.children.isEmpty)

        // 与概览对账
        let overview = try engine.overview(range: range, currency: cny)
        #expect(breakdown.totalGrossMinor == overview.grossExpenseMinor)
        #expect(breakdown.totalOffsetMinor == overview.refundMinor)
        #expect(breakdown.totalNetMinor == overview.netExpenseMinor)
        #expect(breakdown.transactionCount == overview.transactionCount)
        #expect(breakdown.allocationCount == overview.expenseAllocationCount)
        // 收入方向无数据 → 空结果，不除零
        let incomeBreakdown = try engine.categoryBreakdown(range: range, currency: cny, direction: .income)
        #expect(incomeBreakdown.rows.isEmpty)
        #expect(incomeBreakdown.totalNetMinor == 0)
        #expect(!incomeBreakdown.isShareApplicable)
        #expect(!incomeBreakdown.hasNegativeNet)
    }

    @Test("负净额 share 必须为 nil，并可取带符号条形图；零分母不除零")
    func negativeNetHasNilShareAndSignedBar() throws {
        let a = makeAccount("银行卡", initial: 100_000, opening: utc(2026, 1, 1))
        let food = makeCategory("餐饮", sortOrder: 0)
        let daily = makeCategory("日用品", sortOrder: 1)

        // 本月：日用品支出 10000；上月餐饮支出 5000 在本月全额退款 → 餐饮净额 -5000
        let dailyExpense = makeExpense(10_000, account: a, allocations: [(daily, 10_000)], at: utc(2026, 1, 5))
        let earlierFood = makeExpense(5_000, account: a, allocations: [(food, 5_000)], at: utc(2025, 12, 20))
        let refund = makeRefund(5_000, of: earlierFood, to: a, at: utc(2026, 1, 10))

        let engine = makeEngine(
            transactions: [dailyExpense, earlierFood, refund],
            accounts: [a],
            categories: [food, daily]
        )
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1))
        let breakdown = try engine.categoryBreakdown(range: range, currency: cny, direction: .expense)

        #expect(breakdown.rows.count == 2)
        #expect(breakdown.hasNegativeNet)
        #expect(breakdown.isShareApplicable) // 净额分母 5000 > 0
        // 1 月区间内只有日用品支出 10000 与对上月餐饮的退款 5000；上月支出本身不计入本月
        #expect(breakdown.totalGrossMinor == 10_000)
        #expect(breakdown.totalOffsetMinor == 5_000)
        #expect(breakdown.totalNetMinor == 5_000)
        #expect(breakdown.transactionCount == 2)
        #expect(breakdown.allocationCount == 2)

        // 降序：日用品 10000 在前，餐饮 -5000 在后
        let dailyRow = breakdown.rows[0]
        let foodRow = breakdown.rows[1]
        #expect(dailyRow.categoryID == daily.id)
        #expect(dailyRow.grossMinor == 10_000)
        #expect(dailyRow.offsetMinor == 0)
        #expect(dailyRow.netMinor == 10_000)
        // 负净额使分母缩小，正净额占比可以 > 1（如实保留，不裁剪底层比例）
        #expect(dailyRow.share == Decimal(10_000) / Decimal(5_000))
        #expect(dailyRow.signedBarFraction == 1.0)
        #expect(!dailyRow.hasNegativeNet)

        #expect(foodRow.categoryID == food.id)
        #expect(foodRow.grossMinor == 0)
        #expect(foodRow.offsetMinor == 5_000)
        #expect(foodRow.netMinor == -5_000)
        #expect(foodRow.share == nil) // 负净额不得给出占比
        #expect(foodRow.sharePercent == nil)
        #expect(foodRow.hasNegativeNet)
        // 带符号条形图：负值、相对最大绝对净额 10000 → -0.5
        #expect(foodRow.signedBarFraction == -0.5)
        #expect(breakdown.maxAbsoluteNetMinor == 10_000)

        // 零分母：支出与退款恰好抵消 → totalNet = 0，不除零，share 全 nil、条形图 nil
        let cancelExpense = makeExpense(3_000, account: a, allocations: [(food, 3_000)], at: utc(2026, 2, 5))
        let cancelRefund = makeRefund(3_000, of: cancelExpense, to: a, at: utc(2026, 2, 6))
        let engineZero = makeEngine(
            transactions: [cancelExpense, cancelRefund],
            accounts: [a],
            categories: [food, daily]
        )
        let february = DateRange(start: utc(2026, 2, 1), end: utc(2026, 3, 1))
        let zeroBreakdown = try engineZero.categoryBreakdown(range: february, currency: cny, direction: .expense)
        #expect(zeroBreakdown.rows.count == 1)
        #expect(zeroBreakdown.totalGrossMinor == 3_000)
        #expect(zeroBreakdown.totalOffsetMinor == 3_000)
        #expect(zeroBreakdown.totalNetMinor == 0)
        #expect(!zeroBreakdown.isShareApplicable)
        #expect(!zeroBreakdown.hasNegativeNet)
        #expect(zeroBreakdown.rows[0].netMinor == 0)
        #expect(zeroBreakdown.rows[0].share == nil)
        #expect(zeroBreakdown.rows[0].sharePercent == nil)
        #expect(zeroBreakdown.rows[0].signedBarFraction == nil)
        #expect(zeroBreakdown.maxAbsoluteNetMinor == 0)
    }

    @Test("收入方向：总收入/收入冲回/净收入、占比；支出方向不含收入分账")
    func incomeDirectionIncludesReversals() throws {
        let a = makeAccount("银行卡", initial: 100_000, opening: utc(2026, 1, 1))
        let salary = makeCategory("工资", direction: .income, sortOrder: 0)
        let bonus = makeCategory("奖金", direction: .income, sortOrder: 1)
        let food = makeCategory("餐饮", sortOrder: 0)

        let salaryIncome = makeIncome(10_000, account: a, category: salary, at: utc(2026, 1, 5))
        let bonusIncome = makeIncome(2_000, account: a, category: bonus, at: utc(2026, 1, 6))
        let reversal = makeRefund(300, of: salaryIncome, to: a, at: utc(2026, 1, 7))
        let foodExpense = makeExpense(500, account: a, allocations: [(food, 500)], at: utc(2026, 1, 8))

        let engine = makeEngine(
            transactions: [salaryIncome, bonusIncome, reversal, foodExpense],
            accounts: [a],
            categories: [salary, bonus, food]
        )
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1))

        let income = try engine.categoryBreakdown(range: range, currency: cny, direction: .income)
        #expect(income.direction == .income)
        #expect(income.totalGrossMinor == 12_000)
        #expect(income.totalOffsetMinor == 300)
        #expect(income.totalNetMinor == 11_700)
        #expect(income.rows.count == 2)
        #expect(income.rows[0].categoryID == salary.id)
        #expect(income.rows[0].grossMinor == 10_000)
        #expect(income.rows[0].offsetMinor == 300)
        #expect(income.rows[0].netMinor == 9_700)
        #expect(income.rows[0].share == Decimal(9_700) / Decimal(11_700))
        #expect(income.rows[0].transactionCount == 2) // 工资收入 + 收入冲回
        #expect(income.rows[0].allocationCount == 2)
        #expect(income.rows[1].categoryID == bonus.id)
        #expect(income.rows[1].netMinor == 2_000)
        #expect(income.rows[1].share == Decimal(2_000) / Decimal(11_700))
        #expect(income.transactionCount == 3)
        #expect(income.allocationCount == 3)
        #expect(!income.hasNegativeNet)

        let overview = try engine.overview(range: range, currency: cny)
        #expect(income.totalGrossMinor == overview.grossIncomeMinor)
        #expect(income.totalOffsetMinor == overview.incomeReversalMinor)
        #expect(income.totalNetMinor == overview.netIncomeMinor)

        // 支出方向只有餐饮 500，与收入分类互不混入
        let expense = try engine.categoryBreakdown(range: range, currency: cny, direction: .expense)
        #expect(expense.rows.count == 1)
        #expect(expense.rows[0].categoryID == food.id)
        #expect(expense.rows[0].netMinor == 500)
        #expect(expense.rows[0].share == 1)
        #expect(expense.totalNetMinor == 500)
        #expect(expense.transactionCount == 1)
        #expect(expense.allocationCount == 1)
    }

    @Test("归档分类与找不到 Category 的分配不丢金额：未知分类合成行，确保与概览对账")
    func archivedAndUnknownCategoriesReconcile() throws {
        let a = makeAccount("银行卡", initial: 100_000, opening: utc(2026, 1, 1))
        let archived = makeCategory("旧餐饮", sortOrder: 0, archived: true)
        let ghost = makeCategory("幽灵分类") // 故意不传给 engine → 未知分类
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1))

        // 手工构造包含未知分类 allocation 的支出
        let mixed = makeTransaction(
            kind: .expense,
            occurredAt: utc(2026, 1, 5),
            postings: [Posting(accountID: a.id, currencyCode: cny, signedAmountMinor: -1_000)],
            allocations: [
                Allocation(categoryID: archived.id, direction: .expense, currencyCode: cny, signedAmountMinor: 600),
                Allocation(categoryID: ghost.id, direction: .expense, currencyCode: cny, signedAmountMinor: 400)
            ]
        )
        let engine = makeEngine(transactions: [mixed], accounts: [a], categories: [archived])

        let breakdown = try engine.categoryBreakdown(range: range, currency: cny, direction: .expense)
        #expect(breakdown.rows.count == 2)
        #expect(breakdown.totalNetMinor == 1_000)
        #expect(breakdown.totalGrossMinor == 1_000)
        #expect(breakdown.transactionCount == 1)
        #expect(breakdown.allocationCount == 2)

        let archivedRow = breakdown.rows[0]
        #expect(archivedRow.categoryID == archived.id)
        #expect(archivedRow.isArchived)
        #expect(archivedRow.netMinor == 600)
        #expect(archivedRow.share == Decimal(600) / Decimal(1_000))

        let unknownRow = breakdown.rows[1]
        #expect(unknownRow.categoryID == ghost.id)
        #expect(unknownRow.name == "未知分类")
        #expect(unknownRow.netMinor == 400)
        #expect(unknownRow.share == Decimal(400) / Decimal(1_000))
        #expect(unknownRow.children.isEmpty)

        let overview = try engine.overview(range: range, currency: cny)
        #expect(breakdown.totalNetMinor == overview.netExpenseMinor)
    }

    @Test("空数据与空区间：分类为空、总计为 0；非法区间报错")
    func emptyCategoryBreakdown() throws {
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1))
        let engine = makeEngine(transactions: [])
        let breakdown = try engine.categoryBreakdown(range: range, currency: cny, direction: .expense)
        #expect(breakdown.rows.isEmpty)
        #expect(breakdown.totalGrossMinor == 0)
        #expect(breakdown.totalOffsetMinor == 0)
        #expect(breakdown.totalNetMinor == 0)
        #expect(breakdown.maxAbsoluteNetMinor == 0)
        #expect(!breakdown.hasNegativeNet)
        #expect(!breakdown.isShareApplicable)
        #expect(breakdown.transactionCount == 0)

        let emptyRange = DateRange(start: utc(2026, 1, 1), end: utc(2026, 1, 1))
        let empty = try engine.categoryBreakdown(range: emptyRange, currency: cny, direction: .expense)
        #expect(empty.rows.isEmpty)
        #expect(empty.totalNetMinor == 0)
        #expect(throws: StatisticsError.invalidRange) {
            _ = try engine.categoryBreakdown(
                range: DateRange(start: utc(2026, 2, 1), end: utc(2026, 1, 1)),
                currency: cny,
                direction: .expense
            )
        }
    }
}

// MARK: - 3. 收支趋势

@Suite("Statistics 收支趋势")
struct StatisticsCashFlowTrendTests {
    @Test("日桶：桶端点正确，区间首尾与桶边界按半开区间归属，桶合计等于概览")
    func dayBucketsClipAndReconcile() throws {
        let a = makeAccount("银行卡", initial: 1_000_000, opening: utc(2026, 1, 1))
        let food = makeCategory("餐饮")
        let salary = makeCategory("工资", direction: .income)

        let transactions = [
            makeExpense(1_000, account: a, allocations: [(food, 1_000)], at: utc(2026, 2, 28, 23, 59, 59)), // 区间前
            makeIncome(10_000, account: a, category: salary, at: utc(2026, 3, 1, 0, 0, 0)),               // 起点含
            makeExpense(2_000, account: a, allocations: [(food, 2_000)], at: utc(2026, 3, 1, 12, 0, 0)),   // 第 0 桶
            makeExpense(3_000, account: a, allocations: [(food, 3_000)], at: utc(2026, 3, 2, 23, 59, 59)),  // 第 1 桶尾
            makeIncome(5_000, account: a, category: salary, at: utc(2026, 3, 3, 0, 0, 0)),                 // 第 2 桶起点
            makeExpense(4_000, account: a, allocations: [(food, 4_000)], at: utc(2026, 3, 4, 0, 0, 0))    // 终点不含
        ]
        let engine = makeEngine(transactions: transactions, accounts: [a], categories: [food, salary])
        let range = DateRange(start: utc(2026, 3, 1), end: utc(2026, 3, 4))
        let trend = try engine.cashFlowTrend(range: range, currency: cny, unit: .day)

        #expect(trend.unit == .day)
        #expect(trend.range == range)
        #expect(trend.buckets.count == 3)
        #expect(trend.buckets.map(\.range) == [
            DateRange(start: utc(2026, 3, 1), end: utc(2026, 3, 2)),
            DateRange(start: utc(2026, 3, 2), end: utc(2026, 3, 3)),
            DateRange(start: utc(2026, 3, 3), end: utc(2026, 3, 4))
        ])
        for bucket in trend.buckets {
            #expect(bucket.overview.currencyCode == cny)
            #expect(bucket.overview.range == bucket.range)
            #expect(bucket.start == bucket.range.start)
            #expect(bucket.end == bucket.range.end)
        }

        let day0 = trend.buckets[0]
        #expect(day0.grossIncomeMinor == 10_000)
        #expect(day0.netIncomeMinor == 10_000)
        #expect(day0.grossExpenseMinor == 2_000)
        #expect(day0.refundMinor == 0)
        #expect(day0.netExpenseMinor == 2_000)
        #expect(day0.balanceMinor == 8_000)
        #expect(day0.transactionCount == 2)

        let day1 = trend.buckets[1]
        #expect(day1.grossIncomeMinor == 0)
        #expect(day1.grossExpenseMinor == 3_000)
        #expect(day1.netExpenseMinor == 3_000)
        #expect(day1.balanceMinor == -3_000)

        let day2 = trend.buckets[2]
        #expect(day2.grossIncomeMinor == 5_000)
        #expect(day2.grossExpenseMinor == 0)
        #expect(day2.balanceMinor == 5_000)

        // 全区间合计等于各桶逐项相加，也等于 overview
        let overview = try engine.overview(range: range, currency: cny)
        #expect(trend.overview == overview)
        #expect(trend.overview.grossIncomeMinor == 15_000)
        #expect(trend.overview.grossExpenseMinor == 5_000)
        #expect(trend.overview.netExpenseMinor == 5_000)
        #expect(trend.overview.balanceMinor == 10_000)
        #expect(trend.overview.transactionCount == 4)
        #expect(sum(trend.buckets.map(\.grossIncomeMinor)) == trend.overview.grossIncomeMinor)
        #expect(sum(trend.buckets.map(\.grossExpenseMinor)) == trend.overview.grossExpenseMinor)
        #expect(sum(trend.buckets.map(\.refundMinor)) == trend.overview.refundMinor)
        #expect(sum(trend.buckets.map(\.balanceMinor)) == trend.overview.balanceMinor)
        #expect(trend.buckets.reduce(0) { $0 + $1.transactionCount } == trend.overview.transactionCount)
    }

    @Test("首尾桶按请求区间裁剪；日桶首段从 range.start 开始")
    func firstAndLastBucketsAreClipped() throws {
        let a = makeAccount("银行卡", initial: 1_000_000, opening: utc(2026, 1, 1))
        let food = makeCategory("餐饮")
        let transactionTimes: [(Date, Int64)] = [
            (utc(2026, 3, 1, 5, 59), 111),  // 区间前
            (utc(2026, 3, 1, 6, 0), 1_000), // 含
            (utc(2026, 3, 1, 7, 0), 2_000),
            (utc(2026, 3, 2, 12, 0), 3_000),
            (utc(2026, 3, 3, 5, 0), 4_000),
            (utc(2026, 3, 3, 6, 0), 5_000)  // 区间终点不含
        ]
        let transactions = transactionTimes.map { time, amount in
            makeExpense(amount, account: a, allocations: [(food, amount)], at: time)
        }
        let engine = makeEngine(transactions: transactions, accounts: [a], categories: [food])
        let range = DateRange(start: utc(2026, 3, 1, 6, 0), end: utc(2026, 3, 3, 6, 0))
        let trend = try engine.cashFlowTrend(range: range, currency: cny, unit: .day)

        #expect(trend.buckets.count == 3)
        #expect(trend.buckets[0].range == DateRange(start: utc(2026, 3, 1, 6, 0), end: utc(2026, 3, 2)))
        #expect(trend.buckets[1].range == DateRange(start: utc(2026, 3, 2), end: utc(2026, 3, 3)))
        #expect(trend.buckets[2].range == DateRange(start: utc(2026, 3, 3), end: utc(2026, 3, 3, 6, 0)))
        #expect(trend.buckets[0].grossExpenseMinor == 3_000) // 1000 + 2000
        #expect(trend.buckets[1].grossExpenseMinor == 3_000)
        #expect(trend.buckets[2].grossExpenseMinor == 4_000)
        #expect(trend.overview.grossExpenseMinor == 10_000) // 111 与 5000 均不计
        #expect(trend.overview.transactionCount == 4)
    }

    @Test("真实月桶：首尾裁剪；跨月交易归属正确")
    func monthBuckets() throws {
        let a = makeAccount("银行卡", initial: 1_000_000, opening: utc(2025, 1, 1))
        let food = makeCategory("餐饮")
        let salary = makeCategory("工资", direction: .income)
        let transactions = [
            makeExpense(1_000, account: a, allocations: [(food, 1_000)], at: utc(2026, 1, 20)),
            makeIncome(2_000, account: a, category: salary, at: utc(2026, 2, 10)),
            makeExpense(300, account: a, allocations: [(food, 300)], at: utc(2026, 3, 31, 23, 0)),
            makeExpense(500, account: a, allocations: [(food, 500)], at: utc(2026, 4, 1)),
            makeExpense(900, account: a, allocations: [(food, 900)], at: utc(2026, 4, 10))
        ]
        let engine = makeEngine(transactions: transactions, accounts: [a], categories: [food, salary])
        let range = DateRange(start: utc(2026, 1, 15), end: utc(2026, 4, 10))
        let trend = try engine.cashFlowTrend(range: range, currency: cny, unit: .month)

        #expect(trend.buckets.map(\.range) == [
            DateRange(start: utc(2026, 1, 15), end: utc(2026, 2, 1)),
            DateRange(start: utc(2026, 2, 1), end: utc(2026, 3, 1)),
            DateRange(start: utc(2026, 3, 1), end: utc(2026, 4, 1)),
            DateRange(start: utc(2026, 4, 1), end: utc(2026, 4, 10))
        ])
        #expect(trend.buckets[0].grossExpenseMinor == 1_000)
        #expect(trend.buckets[1].netIncomeMinor == 2_000)
        #expect(trend.buckets[2].grossExpenseMinor == 300)
        #expect(trend.buckets[3].grossExpenseMinor == 500)
        #expect(trend.buckets[3].transactionCount == 1) // Apr 10 00:00 为终点不含
        #expect(trend.overview.grossExpenseMinor == 1_800)
        #expect(trend.overview.grossIncomeMinor == 2_000)
        #expect(trend.overview.balanceMinor == 200)
    }

    @Test("周桶按 firstWeekday 生成真实周界：周一起始 vs 周日起始得到不同桶")
    func weekBucketsRespectFirstWeekday() throws {
        let a = makeAccount("银行卡", initial: 1_000_000, opening: utc(2025, 1, 1))
        let food = makeCategory("餐饮")
        // 2026-03-04 是周三；2026-03-08 周日；2026-03-09 周一；2026-03-16 周一
        let transactions = [
            makeExpense(1_000, account: a, allocations: [(food, 1_000)], at: utc(2026, 3, 4, 9, 0)),
            makeExpense(2_000, account: a, allocations: [(food, 2_000)], at: utc(2026, 3, 8, 12, 0)),
            makeExpense(4_000, account: a, allocations: [(food, 4_000)], at: utc(2026, 3, 9, 0, 0)),
            makeExpense(8_000, account: a, allocations: [(food, 8_000)], at: utc(2026, 3, 15, 23, 0))
        ]
        let range = DateRange(start: utc(2026, 3, 4), end: utc(2026, 3, 16))

        // firstWeekday = 2（周一）：[3/4, 3/9) 与 [3/9, 3/16)
        let mondayEngine = makeEngine(transactions: transactions, accounts: [a], categories: [food], firstWeekday: 2)
        let mondayTrend = try mondayEngine.cashFlowTrend(range: range, currency: cny, unit: .week)
        #expect(mondayTrend.buckets.map(\.range) == [
            DateRange(start: utc(2026, 3, 4), end: utc(2026, 3, 9)),
            DateRange(start: utc(2026, 3, 9), end: utc(2026, 3, 16))
        ])
        #expect(mondayTrend.buckets[0].grossExpenseMinor == 3_000) // 3/4 + 3/8
        #expect(mondayTrend.buckets[1].grossExpenseMinor == 12_000) // 3/9 + 3/15
        #expect(mondayTrend.overview.grossExpenseMinor == 15_000)

        // firstWeekday = 1（周日）：[3/4, 3/8)、[3/8, 3/15)、[3/15, 3/16)
        let sundayEngine = makeEngine(transactions: transactions, accounts: [a], categories: [food], firstWeekday: 1)
        let sundayTrend = try sundayEngine.cashFlowTrend(range: range, currency: cny, unit: .week)
        #expect(sundayTrend.buckets.map(\.range) == [
            DateRange(start: utc(2026, 3, 4), end: utc(2026, 3, 8)),
            DateRange(start: utc(2026, 3, 8), end: utc(2026, 3, 15)),
            DateRange(start: utc(2026, 3, 15), end: utc(2026, 3, 16))
        ])
        #expect(sundayTrend.buckets[0].grossExpenseMinor == 1_000)
        #expect(sundayTrend.buckets[1].grossExpenseMinor == 6_000) // 3/8 + 3/9
        #expect(sundayTrend.buckets[2].grossExpenseMinor == 8_000)
        #expect(sundayTrend.overview.grossExpenseMinor == 15_000)
    }

    @Test("年桶按真实自然年边界生成并裁剪首尾")
    func yearBuckets() throws {
        let a = makeAccount("银行卡", initial: 1_000_000, opening: utc(2024, 1, 1))
        let food = makeCategory("餐饮")
        let salary = makeCategory("工资", direction: .income)
        let transactions = [
            makeExpense(1_000, account: a, allocations: [(food, 1_000)], at: utc(2025, 12, 31, 23, 59)),
            makeIncome(2_000, account: a, category: salary, at: utc(2026, 6, 1)),
            makeExpense(400, account: a, allocations: [(food, 400)], at: utc(2027, 2, 1)),
            makeExpense(800, account: a, allocations: [(food, 800)], at: utc(2027, 3, 1)) // 终点不含
        ]
        let engine = makeEngine(transactions: transactions, accounts: [a], categories: [food, salary])
        let range = DateRange(start: utc(2025, 7, 1), end: utc(2027, 3, 1))
        let trend = try engine.cashFlowTrend(range: range, currency: cny, unit: .year)

        #expect(trend.buckets.map(\.range) == [
            DateRange(start: utc(2025, 7, 1), end: utc(2026, 1, 1)),
            DateRange(start: utc(2026, 1, 1), end: utc(2027, 1, 1)),
            DateRange(start: utc(2027, 1, 1), end: utc(2027, 3, 1))
        ])
        #expect(trend.buckets[0].grossExpenseMinor == 1_000)
        #expect(trend.buckets[1].netIncomeMinor == 2_000)
        #expect(trend.buckets[2].grossExpenseMinor == 400)
        #expect(trend.overview.grossExpenseMinor == 1_400)
        #expect(trend.overview.grossIncomeMinor == 2_000)
    }

    @Test("DST 春季 23 小时日与秋季 25 小时日：不用固定 86400 秒分桶，交易按本地日归属")
    func dstBucketsUseRealLocalDays() throws {
        let newYork = "America/New_York"
        let a = makeAccount("美元卡", currency: "USD", initial: 1_000_000, opening: local(2026, 1, 1, in: newYork))
        let food = makeCategory("餐饮")
        let salary = makeCategory("工资", direction: .income)

        // 2026-03-08 02:00 EST → 03:00 EDT：当天 23 小时
        let springTransactions = [
            makeIncome(1_000, account: a, category: salary, at: local(2026, 3, 7, 23, 30, in: newYork)),
            makeExpense(2_000, account: a, allocations: [(food, 2_000)], at: local(2026, 3, 8, 0, 30, in: newYork)),
            makeExpense(500, account: a, allocations: [(food, 500)], at: local(2026, 3, 8, 3, 30, in: newYork)),
            makeIncome(3_000, account: a, category: salary, at: local(2026, 3, 9, 0, 15, in: newYork))
        ]
        let springEngine = makeEngine(
            transactions: springTransactions,
            accounts: [a],
            categories: [food, salary],
            timeZoneID: newYork
        )
        let springRange = DateRange(
            start: local(2026, 3, 7, in: newYork),
            end: local(2026, 3, 10, in: newYork)
        )
        let spring = try springEngine.cashFlowTrend(range: springRange, currency: "USD", unit: .day)
        #expect(spring.buckets.count == 3)
        #expect(spring.buckets.map(\.range.start) == [
            local(2026, 3, 7, in: newYork),
            local(2026, 3, 8, in: newYork),
            local(2026, 3, 9, in: newYork)
        ])
        #expect(spring.buckets.map(\.range.end) == [
            local(2026, 3, 8, in: newYork),
            local(2026, 3, 9, in: newYork),
            local(2026, 3, 10, in: newYork)
        ])
        // 桶时长：24h / 23h / 24h（不是 86400 × N）
        #expect(spring.buckets.map { $0.range.end.timeIntervalSince($0.range.start) } == [86_400, 82_800, 86_400])
        #expect(spring.overview.range.duration == 86_400 + 82_800 + 86_400)
        #expect(spring.buckets[0].netIncomeMinor == 1_000)
        #expect(spring.buckets[1].grossExpenseMinor == 2_500) // 00:30 EST 与 03:30 EDT 都属 3/8
        #expect(spring.buckets[1].netExpenseMinor == 2_500)
        #expect(spring.buckets[2].netIncomeMinor == 3_000)

        // 2026-11-01 02:00 EDT → 01:00 EST：当天 25 小时
        let fallRange = DateRange(
            start: local(2026, 11, 1, in: newYork),
            end: local(2026, 11, 2, in: newYork)
        )
        let fallExpense = makeExpense(700, account: a, allocations: [(food, 700)], at: local(2026, 11, 1, 23, 30, in: newYork))
        let fallEngine = makeEngine(transactions: [fallExpense], accounts: [a], categories: [food], timeZoneID: newYork)
        let fall = try fallEngine.cashFlowTrend(range: fallRange, currency: "USD", unit: .day)
        #expect(fall.buckets.count == 1)
        #expect(fall.buckets[0].range.duration == 90_000)
        #expect(fall.buckets[0].grossExpenseMinor == 700)
    }

    @Test("空区间返回空桶与零概览；非法区间报错；非法币种报错")
    func emptyTrend() throws {
        let engine = makeEngine(transactions: [])
        let emptyRange = DateRange(start: utc(2026, 3, 1), end: utc(2026, 3, 1))
        let trend = try engine.cashFlowTrend(range: emptyRange, currency: cny, unit: .day)
        #expect(trend.buckets.isEmpty)
        #expect(trend.overview == CashFlowOverview.zero(currencyCode: cny, range: emptyRange))
        #expect(trend.unit == .day)

        #expect(throws: StatisticsError.invalidRange) {
            _ = try engine.cashFlowTrend(
                range: DateRange(start: utc(2026, 3, 2), end: utc(2026, 3, 1)),
                currency: cny,
                unit: .day
            )
        }
        #expect(throws: StatisticsError.invalidCurrency("BTC")) {
            _ = try engine.cashFlowTrend(
                range: DateRange(start: utc(2026, 3, 1), end: utc(2026, 3, 2)),
                currency: "BTC",
                unit: .day
            )
        }
    }
}

// MARK: - 4. 资产趋势

@Suite("Statistics 资产趋势")
struct StatisticsAssetTrendTests {
    @Test("期初 + 各月桶终点：转账、校准、信用卡负债、工资/支出都计入；与收支公式区分；币种隔离")
    func assetTrendIncludesTransfersAdjustmentsAndCreditCard() throws {
        let a = makeAccount("银行卡", currency: cny, initial: 100_000, opening: utc(2026, 1, 1), sortOrder: 0)
        let b = makeAccount("储蓄", currency: cny, initial: 0, opening: utc(2026, 1, 1), sortOrder: 1)
        let card = makeAccount("信用卡", currency: cny, initial: 0, opening: utc(2026, 1, 1), sortOrder: 2)
        let audAccount = makeAccount("澳元卡", currency: aud, initial: 50_000, opening: utc(2026, 1, 1), sortOrder: 3)
        let food = makeCategory("餐饮")
        let salary = makeCategory("工资", direction: .income)

        let janIncome = makeIncome(50_000, account: a, category: salary, at: utc(2026, 1, 5))
        let janExpense = makeExpense(1_234, account: a, allocations: [(food, 1_234)], at: utc(2026, 1, 6))
        let janTransfer = makeTransfer(20_000, from: a, to: b, at: utc(2026, 1, 7))
        let janAdjustment = makeAdjustment(2_000, account: a, at: utc(2026, 1, 8))
        let febCardExpense = makeExpense(5_000, account: card, allocations: [(food, 5_000)], at: utc(2026, 2, 3))
        let febTransfer = makeTransfer(3_000, from: b, to: a, at: utc(2026, 2, 10))
        let marRepayment = makeTransfer(2_000, from: a, to: card, at: utc(2026, 3, 4))
        let marCardAdjustment = makeAdjustment(-500, account: card, at: utc(2026, 3, 6))
        let audExpense = makeExpense(2_000, account: audAccount, allocations: [(food, 2_000)], at: utc(2026, 1, 9))

        let transactions = [
            janIncome, janExpense, janTransfer, janAdjustment, febCardExpense,
            febTransfer, marRepayment, marCardAdjustment, audExpense
        ]
        let engine = makeEngine(
            transactions: transactions,
            accounts: [a, b, card, audAccount],
            categories: [food, salary]
        )
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 4, 1))
        let trend = try engine.assetTrend(range: range, currency: cny, unit: .month)

        #expect(trend.currencyCode == cny)
        #expect(trend.range == range)
        #expect(trend.unit == .month)
        #expect(trend.points.count == 3)
        #expect(trend.points.map(\.range) == [
            DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1)),
            DateRange(start: utc(2026, 2, 1), end: utc(2026, 3, 1)),
            DateRange(start: utc(2026, 3, 1), end: utc(2026, 4, 1))
        ])

        // 期初：仅 CNY 账户，期初余额 100000；AUD 的 50000 绝不混入
        #expect(trend.opening == AssetSnapshot(
            currencyCode: cny,
            asOf: utc(2026, 1, 1),
            assetMinor: 100_000,
            liabilityMinor: 0,
            netMinor: 100_000,
            accountCount: 3
        ))

        // 1 月末：a = 100000 + 50000 − 1234 − 20000 + 2000 = 130766；b = 20000
        #expect(trend.points[0].range == DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1)))
        #expect(trend.points[0].start == utc(2026, 1, 1))
        #expect(trend.points[0].end == utc(2026, 2, 1))
        #expect(trend.points[0].snapshot == AssetSnapshot(
            currencyCode: cny,
            asOf: utc(2026, 2, 1),
            assetMinor: 150_766,
            liabilityMinor: 0,
            netMinor: 150_766,
            accountCount: 3
        ))

        // 2 月末：信用卡支出 5000 → 负债 5000；b→a 转账 3000 不改变净资产
        #expect(trend.points[1].snapshot == AssetSnapshot(
            currencyCode: cny,
            asOf: utc(2026, 3, 1),
            assetMinor: 150_766,
            liabilityMinor: 5_000,
            netMinor: 145_766,
            accountCount: 3
        ))

        // 3 月末：还信用卡 2000（a −2000，card +2000）+ 校准 −500 → 负债 3500
        #expect(trend.points[2].snapshot == AssetSnapshot(
            currencyCode: cny,
            asOf: utc(2026, 4, 1),
            assetMinor: 148_766,
            liabilityMinor: 3_500,
            netMinor: 145_266,
            accountCount: 3
        ))
        #expect(trend.closing == trend.points[2].snapshot)

        // 与 BalanceEngine 的“桶终点前”口径逐账户对账
        let balancesAtApr1 = try BalanceEngine.balances(
            accounts: [a, b, card],
            transactions: transactions,
            at: utc(2026, 4, 1),
            includeAtDate: false
        )
        #expect(balancesAtApr1[a.id] == 131_766)
        #expect(balancesAtApr1[b.id] == 17_000)
        #expect(balancesAtApr1[card.id] == -3_500)
        let balancesAtFeb1 = try BalanceEngine.balances(
            accounts: [a, b, card],
            transactions: transactions,
            at: utc(2026, 2, 1),
            includeAtDate: false
        )
        #expect(balancesAtFeb1[a.id] == 130_766)
        #expect(balancesAtFeb1[b.id] == 20_000)
        #expect(balancesAtFeb1[card.id] == 0)

        // 资产趋势不依赖收支公式：1 月净额变化 50766 = 收支结余 48766 + 校准 2000；转账在两账户间抵消
        let janOverview = try engine.overview(range: DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1)), currency: cny)
        #expect(janOverview.balanceMinor == 48_766)
        #expect(trend.points[0].netMinor - trend.opening.netMinor == 50_766)
        #expect(trend.points[0].netMinor - trend.opening.netMinor == janOverview.balanceMinor + 2_000)
        // 2 月净资产变化 = −净支出 5000；3 月 = 校准 −500（与收支无关）
        #expect(trend.points[1].netMinor - trend.points[0].netMinor == -5_000)
        let febOverview = try engine.overview(range: DateRange(start: utc(2026, 2, 1), end: utc(2026, 3, 1)), currency: cny)
        #expect(febOverview.netExpenseMinor == 5_000)
        #expect(trend.points[2].netMinor - trend.points[1].netMinor == -500)

        // 币种隔离：AUD 只算自己的账户与收支
        let audTrend = try engine.assetTrend(range: range, currency: aud, unit: .month)
        #expect(audTrend.opening == AssetSnapshot(
            currencyCode: aud,
            asOf: utc(2026, 1, 1),
            assetMinor: 50_000,
            liabilityMinor: 0,
            netMinor: 50_000,
            accountCount: 1
        ))
        #expect(audTrend.points.map(\.netMinor) == [48_000, 48_000, 48_000])
        #expect(audTrend.points[0].snapshot.asOf == utc(2026, 2, 1))
        #expect(audTrend.opening.accountCount == 1)

        // 未持有币种：只有空期初快照、无账户
        let jpyTrend = try engine.assetTrend(range: range, currency: jpy, unit: .month)
        #expect(jpyTrend.opening.assetMinor == 0)
        #expect(jpyTrend.opening.accountCount == 0)
        #expect(jpyTrend.points.allSatisfy { $0.netMinor == 0 && $0.accountCount == 0 })
    }

    @Test("期初/终点半开边界：起点交易属于首桶、终点交易不计入；区间内新开户期初余额在开户时点进入")
    func halfOpenBoundariesAndMidRangeAccountOpening() throws {
        let a = makeAccount("银行卡", initial: 100_000, opening: utc(2026, 1, 1), sortOrder: 0)
        let d = makeAccount("新储蓄", initial: 50_000, opening: utc(2026, 2, 15), sortOrder: 1)
        let e = makeAccount("四日后开户", initial: 0, opening: utc(2026, 4, 1), sortOrder: 2)
        let salary = makeCategory("工资", direction: .income)
        let food = makeCategory("餐饮")

        let atStartIncome = makeIncome(10_000, account: a, category: salary, at: utc(2026, 1, 1))
        let janExpense = makeExpense(1_000, account: a, allocations: [(food, 1_000)], at: utc(2026, 1, 31, 23, 59, 59))
        let febBoundaryAdjustment = makeAdjustment(500, account: a, at: utc(2026, 2, 1))
        let febExpense = makeExpense(300, account: d, allocations: [(food, 300)], at: utc(2026, 2, 28, 12, 0))
        let marIncome = makeIncome(2_000, account: a, category: salary, at: utc(2026, 3, 1))
        let atEndExpense = makeExpense(999, account: a, allocations: [(food, 999)], at: utc(2026, 4, 1))

        let transactions = [atStartIncome, janExpense, febBoundaryAdjustment, febExpense, marIncome, atEndExpense]
        let engine = makeEngine(transactions: transactions, accounts: [a, d, e], categories: [food, salary])
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 4, 1))
        let trend = try engine.assetTrend(range: range, currency: cny, unit: .month)

        // 期初在 1/1 00:00：不含恰在起点的收入（属于首桶变动）；d 尚未开户、e 尚未开户
        #expect(trend.opening == AssetSnapshot(
            currencyCode: cny,
            asOf: utc(2026, 1, 1),
            assetMinor: 100_000,
            liabilityMinor: 0,
            netMinor: 100_000,
            accountCount: 3
        ))

        // 1 月末：a = 100000 + 10000 − 1000 = 109000；2/1 00:00 的校准属于 2 月桶，不计入此终点
        #expect(trend.points[0].snapshot.asOf == utc(2026, 2, 1))
        #expect(trend.points[0].snapshot.assetMinor == 109_000)
        #expect(trend.points[0].snapshot.netMinor == 109_000)
        // 对照：BalanceEngine 的 <= 口径会把 2/1 00:00 的校准算进来，证明本引擎使用半开终点
        let inclusiveAtFeb1 = try BalanceEngine.balance(for: a, transactions: transactions, at: utc(2026, 2, 1), includeAtDate: true)
        #expect(inclusiveAtFeb1 == 109_500)

        // 2 月末：a = 109500；d 开户 50000 − 300 = 49700；e 尚未开户
        #expect(trend.points[1].snapshot == AssetSnapshot(
            currencyCode: cny,
            asOf: utc(2026, 3, 1),
            assetMinor: 159_200,
            liabilityMinor: 0,
            netMinor: 159_200,
            accountCount: 3
        ))

        // 3 月末：a = 109500 + 2000 = 111500；d 49700；e 开户日 == 终点（4/1）不计入，4/1 00:00 支出亦不计入
        #expect(trend.points[2].snapshot == AssetSnapshot(
            currencyCode: cny,
            asOf: utc(2026, 4, 1),
            assetMinor: 161_200,
            liabilityMinor: 0,
            netMinor: 161_200,
            accountCount: 3
        ))

        // 空区间：只有期初（asOf == start），没有桶；不影响任何交易
        let emptyRange = DateRange(start: utc(2026, 3, 1), end: utc(2026, 3, 1))
        let empty = try engine.assetTrend(range: emptyRange, currency: cny, unit: .month)
        #expect(empty.points.isEmpty)
        #expect(empty.closing == nil)
        #expect(empty.opening.asOf == utc(2026, 3, 1))
        #expect(empty.opening.netMinor == 159_200) // a 109500 + d 49700；e 未开户
        #expect(empty.range == emptyRange)

        // 非法输入
        #expect(throws: StatisticsError.invalidRange) {
            _ = try engine.assetTrend(
                range: DateRange(start: utc(2026, 4, 1), end: utc(2026, 1, 1)),
                currency: cny,
                unit: .month
            )
        }
        #expect(throws: StatisticsError.invalidCurrency("BTC")) {
            _ = try engine.assetTrend(range: range, currency: "BTC", unit: .month)
        }
    }

    @Test("分账：内部应收/应付账户纳入资产趋势；净资产只减少本人份额（含结算）")
    func assetTrendIncludesSharedInternalAccounts() throws {
        let own = makeAccount("银行卡", initial: 100_000, opening: utc(2026, 1, 1), sortOrder: 0)
        let receivable = makeAccount("分账应收", initial: 0, opening: utc(2026, 1, 1), sortOrder: 1, systemKind: .receivable)
        let payable = makeAccount("分账应付", initial: 0, opening: utc(2026, 1, 1), sortOrder: 2, systemKind: .payable)
        let food = makeCategory("餐饮")
        let daily = makeCategory("日用品")
        let jia = makeCounterparty("甲", kind: .person)
        let yi = makeCounterparty("乙", kind: .person)

        let iPaid = makeSharedExpenseIPaid(
            total: 30_000,
            ownAllocations: [(food, 6_000), (daily, 4_000)],
            payer: own,
            receivable: receivable,
            participants: [(jia, 12_000), (yi, 8_000)],
            at: utc(2026, 1, 10)
        )
        // 校验器产出的 iPaid 结构：付款账户 −总额、应收 +他人份额、本人份额 allocation
        #expect(iPaid.postings.first(where: { $0.accountID == own.id })?.signedAmountMinor == -30_000)
        #expect(iPaid.postings.first(where: { $0.accountID == receivable.id })?.signedAmountMinor == 20_000)
        let otherPaid = makeSharedExpenseOtherPaid(
            own: 8_000,
            ownAllocations: [(food, 8_000)],
            payable: payable,
            payer: jia,
            participants: [(yi, 2_000)],
            at: utc(2026, 1, 15)
        )
        let participantID = iPaid.sharedExpenseDetails?.participants.first?.id
        let receive = makeSharedSettlement(
            direction: .receive,
            amount: 5_000,
            cash: own,
            systemAccount: receivable,
            original: iPaid,
            participantID: participantID,
            counterparty: jia,
            at: utc(2026, 1, 20)
        )
        let pay = makeSharedSettlement(
            direction: .pay,
            amount: 3_000,
            cash: own,
            systemAccount: payable,
            original: otherPaid,
            counterparty: jia,
            at: utc(2026, 1, 25)
        )

        let transactions = [iPaid, otherPaid, receive, pay]
        let engine = makeEngine(
            transactions: transactions,
            accounts: [own, receivable, payable],
            categories: [food, daily],
            counterparties: [jia, yi]
        )
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1))
        let trend = try engine.assetTrend(range: range, currency: cny, unit: .month)

        #expect(trend.opening == AssetSnapshot(
            currencyCode: cny,
            asOf: utc(2026, 1, 1),
            assetMinor: 100_000,
            liabilityMinor: 0,
            netMinor: 100_000,
            accountCount: 3
        ))
        // 期末：own 72000、应收 15000 计资产；应付 −5000 计负债 → 资产 87000、负债 5000、净资产 82000
        #expect(trend.points.count == 1)
        #expect(trend.points[0].snapshot == AssetSnapshot(
            currencyCode: cny,
            asOf: utc(2026, 2, 1),
            assetMinor: 87_000,
            liabilityMinor: 5_000,
            netMinor: 82_000,
            accountCount: 3
        ))

        let balances = try BalanceEngine.balances(
            accounts: [own, receivable, payable],
            transactions: transactions,
            at: utc(2026, 2, 1),
            includeAtDate: false
        )
        #expect(balances[own.id] == 72_000) // 100000 − 30000 + 5000 − 3000
        #expect(balances[receivable.id] == 15_000) // +20000 − 5000
        #expect(balances[payable.id] == -5_000) // −8000 + 3000

        // 净资产减少 18000 = 本人份额 10000 + 8000；结算与代垫他人份额不进收支
        let overview = try engine.overview(range: range, currency: cny)
        #expect(overview.grossExpenseMinor == 18_000)
        #expect(overview.netExpenseMinor == 18_000)
        #expect(overview.grossIncomeMinor == 0)
        #expect(overview.transactionCount == 2) // 两笔分账；两笔结算无 allocation
        #expect(trend.opening.netMinor - trend.points[0].netMinor == overview.netExpenseMinor)
    }

    @Test("日/周/月/年四种粒度下，每个桶终点都与 BalanceEngine.balance(includeAtDate: false) 逐账户对账")
    func assetTrendMatchesBalanceEngineForAllUnits() throws {
        let a = makeAccount("银行卡", initial: 100_000, opening: utc(2026, 1, 1), sortOrder: 0)
        let b = makeAccount("老储蓄", initial: 50_000, opening: utc(2025, 12, 1), sortOrder: 1)
        let d = makeAccount("一月开户", initial: 20_000, opening: utc(2026, 1, 15), sortOrder: 2)
        let e = makeAccount("二月负期初", initial: -2_000, opening: utc(2026, 2, 20), sortOrder: 3)
        let f = makeAccount("终点开户", initial: 0, opening: utc(2026, 3, 20), sortOrder: 4)
        let audAccount = makeAccount("澳元卡", currency: aud, initial: 99_999, opening: utc(2026, 1, 1), sortOrder: 5)
        let cnyAccounts = [a, b, d, e, f]

        let food = makeCategory("餐饮")
        let salary = makeCategory("工资", direction: .income)
        let transactions = [
            makeIncome(10_000, account: a, category: salary, at: utc(2026, 1, 1, 0, 0, 0)),
            makeExpense(1_000, account: a, allocations: [(food, 1_000)], at: utc(2026, 1, 7, 12, 0)),
            makeTransfer(5_000, from: a, to: b, at: utc(2026, 1, 14)),
            makeIncome(2_000, account: d, category: salary, at: utc(2026, 1, 15)),
            makeAdjustment(300, account: a, at: utc(2026, 1, 31, 23, 59, 59)),
            makeExpense(500, account: d, allocations: [(food, 500)], at: utc(2026, 2, 1)),
            makeAdjustment(-1_500, account: e, at: utc(2026, 2, 20)),
            makeTransfer(2_000, from: b, to: d, at: utc(2026, 2, 28, 12, 0)),
            makeIncome(4_000, account: b, category: salary, at: utc(2026, 3, 1)),
            makeExpense(200, account: a, allocations: [(food, 200)], at: utc(2026, 3, 19, 23, 59, 59)),
            makeExpense(999, account: a, allocations: [(food, 999)], at: utc(2026, 3, 20)), // == range.end：不含
            makeExpense(5_000, account: audAccount, allocations: [(food, 5_000)], at: utc(2026, 1, 3)) // AUD：不含
        ]
        let engine = makeEngine(
            transactions: transactions,
            accounts: [a, b, d, e, f, audAccount],
            categories: [food, salary]
        )
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 3, 20))

        // 期初资产 150000（a 100000 + b 50000），负债 0；d/e/f 尚未到开户日、AUD 不计
        for unit in [DateBucketUnit.day, .week, .month, .year] {
            let trend = try engine.assetTrend(range: range, currency: cny, unit: unit)
            let expectedBucketCount = try engine.calendar.buckets(in: range, unit: unit).count
            #expect(trend.unit == unit)
            #expect(trend.points.count == expectedBucketCount)
            #expect(trend.opening.accountCount == 5)
            #expect(trend.opening.assetMinor == 150_000)
            #expect(trend.opening.liabilityMinor == 0)
            #expect(trend.opening.netMinor == 150_000)

            // 期初与 openingBalance 对账
            var expectedOpeningAsset: Int64 = 0
            var expectedOpeningLiability: Int64 = 0
            for account in cnyAccounts {
                let value = try BalanceEngine.openingBalance(for: account, transactions: transactions, at: range.start)
                if value >= 0 { expectedOpeningAsset += value } else { expectedOpeningLiability += -value }
            }
            #expect(trend.opening.assetMinor == expectedOpeningAsset)
            #expect(trend.opening.liabilityMinor == expectedOpeningLiability)
            #expect(trend.opening.netMinor == expectedOpeningAsset - expectedOpeningLiability)

            // 每个桶终点与 BalanceEngine 逐账户结果汇总对账
            var previousEnd = range.start
            for (index, point) in trend.points.enumerated() {
                #expect(point.range.start == previousEnd) // 桶连续、无缝
                #expect(point.snapshot.asOf == point.range.end)
                #expect(point.snapshot.currencyCode == cny)
                #expect(point.snapshot.accountCount == 5)
                previousEnd = point.range.end

                let balances = try BalanceEngine.balances(
                    accounts: cnyAccounts,
                    transactions: transactions,
                    at: point.range.end,
                    includeAtDate: false
                )
                var expectedAsset: Int64 = 0
                var expectedLiability: Int64 = 0
                for account in cnyAccounts {
                    let value = try #require(balances[account.id])
                    if value >= 0 { expectedAsset += value } else { expectedLiability += -value }
                }
                #expect(point.snapshot.assetMinor == expectedAsset, "unit=\(unit) bucket=\(index)")
                #expect(point.snapshot.liabilityMinor == expectedLiability, "unit=\(unit) bucket=\(index)")
                #expect(point.snapshot.netMinor == expectedAsset - expectedLiability, "unit=\(unit) bucket=\(index)")
                #expect(point.assetMinor == expectedAsset)
                #expect(point.liabilityMinor == expectedLiability)
                #expect(point.netMinor == expectedAsset - expectedLiability)
            }
            #expect(previousEnd == range.end)
            #expect(trend.points.last?.snapshot == trend.closing)

            // 最后桶终点：a = 100000+10000−1000−5000+300−200 = 104100；b = 50000+5000−2000+4000 = 57000；
            // d = 20000+2000−500+2000 = 23500；e = −2000−1500 = −3500；f 未开户 0
            // 资产 104100+57000+23500 = 184600；负债 3500；净资产 181100
            let closing = try #require(trend.closing)
            #expect(closing.assetMinor == 184_600)
            #expect(closing.liabilityMinor == 3_500)
            #expect(closing.netMinor == 181_100)
            // 最后一笔有效交易发生 3/19 23:59:59，3/20 00:00 的 999 不计入
            #expect(pointNetForDate(trend, date: utc(2026, 3, 19, 23, 59, 59)) == 181_100)
        }
        #expect(try engine.assetTrend(range: range, currency: cny, unit: .day).points.count == 78)
    }

    /// 取“包含给定时刻的桶”的终点净资产，便于断言边界交易归属；没有则返回 nil。
    private func pointNetForDate(_ trend: AssetTrend, date: Date) -> Int64? {
        trend.points.first(where: { $0.range.contains(date) })?.netMinor
    }
}

// MARK: - 5. 账户统计

@Suite("Statistics 账户统计")
struct StatisticsAccountTests {
    @Test("T05 跨币种转账 + 手续费（与本金合并为一条 posting）：手续费计支出、本金计转账、两个币种独立")
    func transferFeeMergedIntoPrincipalPosting() throws {
        let a = makeAccount("人民币卡", currency: cny, initial: 100_000, opening: utc(2026, 1, 1))
        let b = makeAccount("澳元卡", currency: aud, initial: 0, opening: utc(2026, 1, 1))
        let feeCategory = makeCategory("手续费")
        let transfer = makeTransfer(
            50_000,
            from: a,
            to: b,
            targetAmount: 10_500,
            fee: (account: a, amount: 500, category: feeCategory),
            at: utc(2026, 1, 10)
        )
        // 与校验器一致：源账户本金与手续费合并成一条 posting −50500，role 为 .account，不能靠 role 识别手续费
        #expect(transfer.postings.count == 2)
        #expect(transfer.postings.first(where: { $0.accountID == a.id })?.signedAmountMinor == -50_500)
        #expect(transfer.postings.first(where: { $0.accountID == a.id })?.role == .account)
        #expect(transfer.transferDetails?.fee?.accountID == a.id)

        let engine = makeEngine(transactions: [transfer], accounts: [a, b], categories: [feeCategory])
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1))

        // 收支口径：仅手续费 5.00 计 CNY 支出；AUD 没有任何收支
        let cnyOverview = try engine.overview(range: range, currency: cny)
        #expect(cnyOverview.grossExpenseMinor == 500)
        #expect(cnyOverview.refundMinor == 0)
        #expect(cnyOverview.netExpenseMinor == 500)
        #expect(cnyOverview.grossIncomeMinor == 0)
        #expect(cnyOverview.balanceMinor == -500)
        #expect(cnyOverview.transactionCount == 1)
        #expect(cnyOverview.expenseAllocationCount == 1)
        let audOverview = try engine.overview(range: range, currency: aud)
        #expect(audOverview == CashFlowOverview.zero(currencyCode: aud, range: range))

        // CNY 账户统计：含全部资金腿（转账本金 50000 + 手续费 500），不等同于收支
        let cnyReport = try engine.accountStatistics(range: range, currency: cny)
        #expect(cnyReport.accounts.count == 1)
        let aStat = try #require(cnyReport.statistic(forAccountID: a.id))
        #expect(aStat.currencyCode == cny)
        #expect(aStat.openingBalanceMinor == 100_000)
        #expect(aStat.inflowMinor == 0)
        #expect(aStat.outflowMinor == 50_500)
        #expect(aStat.netChangeMinor == -50_500)
        #expect(aStat.closingBalanceMinor == 49_500)
        #expect(aStat.transactionCount == 1)
        #expect(aStat.flows.map(\.kind) == [.expense, .transfer])
        #expect(aStat.expenseOutflowMinor == 500)
        #expect(aStat.transferOutflowMinor == 50_000)
        #expect(aStat.transferInflowMinor == 0)
        #expect(aStat.expenseRefundInflowMinor == 0)
        #expect(aStat.incomeInflowMinor == 0)
        #expect(aStat.sharedOutflowMinor == 0)
        #expect(aStat.adjustmentOutflowMinor == 0)
        // 仅收支口径的流出 = 500（手续费），不是 50500
        #expect(aStat.cashFlowOutflowMinor == 500)
        #expect(aStat.cashFlowInflowMinor == 0)
        #expect(aStat.flow(.expense)?.transactionCount == 1)
        #expect(aStat.flow(.transfer)?.transactionCount == 1)
        #expect(cnyReport.totalOpeningNetMinor == 100_000)
        #expect(cnyReport.totalInflowMinor == 0)
        #expect(cnyReport.totalOutflowMinor == 50_500)
        #expect(cnyReport.totalNetChangeMinor == -50_500)
        #expect(cnyReport.totalClosingNetMinor == 49_500)
        #expect(cnyReport.transactionCount == 1)

        // AUD 账户统计：到账 105.00 全部是转账转入，不是收入
        let audReport = try engine.accountStatistics(range: range, currency: aud)
        #expect(audReport.accounts.count == 1)
        let bStat = try #require(audReport.statistic(forAccountID: b.id))
        #expect(bStat.openingBalanceMinor == 0)
        #expect(bStat.inflowMinor == 10_500)
        #expect(bStat.outflowMinor == 0)
        #expect(bStat.netChangeMinor == 10_500)
        #expect(bStat.closingBalanceMinor == 10_500)
        #expect(bStat.transactionCount == 1)
        #expect(bStat.flows.map(\.kind) == [.transfer])
        #expect(bStat.transferInflowMinor == 10_500)
        #expect(bStat.expenseOutflowMinor == 0)
        #expect(bStat.incomeInflowMinor == 0)
        #expect(bStat.cashFlowInflowMinor == 0)
        #expect(audReport.totalClosingNetMinor == 10_500)
        #expect(audReport.transactionCount == 1)

        // 资产趋势对账：CNY 1000 → 495；AUD 0 → 105
        let cnyTrend = try engine.assetTrend(range: range, currency: cny, unit: .month)
        #expect(cnyTrend.opening.netMinor == 100_000)
        #expect(cnyTrend.points[0].netMinor == 49_500)
        #expect(cnyTrend.points[0].assetMinor == 49_500)
        #expect(cnyTrend.points[0].liabilityMinor == 0)
        let audTrend = try engine.assetTrend(range: range, currency: aud, unit: .month)
        #expect(audTrend.opening.netMinor == 0)
        #expect(audTrend.points[0].netMinor == 10_500)
        #expect(audTrend.points[0].assetMinor == 10_500)

        // 与 BalanceEngine 对账
        #expect(try BalanceEngine.balance(for: a, transactions: [transfer], at: utc(2026, 2, 1), includeAtDate: false) == 49_500)
        #expect(try BalanceEngine.balance(for: b, transactions: [transfer], at: utc(2026, 2, 1), includeAtDate: false) == 10_500)
    }

    @Test("手续费在独立账户或目标账户（同币种）时同样从本金拆出：流入/流出不漏资金腿、不虚增收支")
    func transferFeeOnSeparateOrTargetAccount() throws {
        let feeCategory = makeCategory("手续费")

        // 情形一：手续费账户独立于源/目标账户
        let a = makeAccount("源账户", initial: 100_000, opening: utc(2026, 1, 1), sortOrder: 0)
        let f = makeAccount("手续费账户", initial: 0, opening: utc(2026, 1, 1), sortOrder: 1)
        let b = makeAccount("目标账户", initial: 0, opening: utc(2026, 1, 1), sortOrder: 2)
        let transfer1 = makeTransfer(50_000, from: a, to: b, fee: (account: f, amount: 500, category: feeCategory), at: utc(2026, 1, 10))
        #expect(transfer1.postings.first(where: { $0.accountID == f.id })?.role == .fee)
        let engine1 = makeEngine(transactions: [transfer1], accounts: [a, f, b], categories: [feeCategory])
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1))
        let report1 = try engine1.accountStatistics(range: range, currency: cny)
        #expect(report1.accounts.map(\.accountID) == [a.id, f.id, b.id])

        let aStat = try #require(report1.statistic(forAccountID: a.id))
        #expect(aStat.outflowMinor == 50_000)
        #expect(aStat.transferOutflowMinor == 50_000)
        #expect(aStat.expenseOutflowMinor == 0)
        #expect(aStat.closingBalanceMinor == 50_000)
        let fStat = try #require(report1.statistic(forAccountID: f.id))
        #expect(fStat.outflowMinor == 500)
        #expect(fStat.expenseOutflowMinor == 500)
        #expect(fStat.transferOutflowMinor == 0)
        #expect(fStat.transferInflowMinor == 0)
        #expect(fStat.closingBalanceMinor == -500)
        #expect(fStat.transactionCount == 1)
        let bStat = try #require(report1.statistic(forAccountID: b.id))
        #expect(bStat.inflowMinor == 50_000)
        #expect(bStat.transferInflowMinor == 50_000)
        #expect(bStat.closingBalanceMinor == 50_000)

        #expect(report1.totalOpeningNetMinor == 100_000)
        #expect(report1.totalInflowMinor == 50_000)
        #expect(report1.totalOutflowMinor == 50_500)
        #expect(report1.totalNetChangeMinor == -500)
        #expect(report1.totalClosingNetMinor == 99_500)
        #expect(report1.transactionCount == 1)
        let overview1 = try engine1.overview(range: range, currency: cny)
        #expect(overview1.grossExpenseMinor == 500)
        #expect(overview1.balanceMinor == -500)
        let trend1 = try engine1.assetTrend(range: range, currency: cny, unit: .month)
        #expect(trend1.points[0].assetMinor == 100_000) // a 50000 + b 50000
        #expect(trend1.points[0].liabilityMinor == 500)  // f 透支 −500
        #expect(trend1.points[0].netMinor == 99_500)

        // 情形二：手续费从目标账户扣（同币种转账，目标账户 +50000 与 −500 合并为 +49500）
        let c = makeAccount("转出账户", initial: 0, opening: utc(2026, 1, 1), sortOrder: 0)
        let d = makeAccount("转入并扣费账户", initial: 0, opening: utc(2026, 1, 1), sortOrder: 1)
        let transfer2 = makeTransfer(50_000, from: c, to: d, fee: (account: d, amount: 500, category: feeCategory), at: utc(2026, 1, 10))
        #expect(transfer2.postings.first(where: { $0.accountID == d.id })?.signedAmountMinor == 49_500)
        let engine2 = makeEngine(transactions: [transfer2], accounts: [c, d], categories: [feeCategory])
        let report2 = try engine2.accountStatistics(range: range, currency: cny)
        let cStat = try #require(report2.statistic(forAccountID: c.id))
        let dStat = try #require(report2.statistic(forAccountID: d.id))
        #expect(cStat.outflowMinor == 50_000)
        #expect(cStat.transferOutflowMinor == 50_000)
        #expect(cStat.closingBalanceMinor == -50_000)
        #expect(dStat.inflowMinor == 50_000)
        #expect(dStat.outflowMinor == 500)
        #expect(dStat.transferInflowMinor == 50_000)
        #expect(dStat.expenseOutflowMinor == 500)
        #expect(dStat.netChangeMinor == 49_500)
        #expect(dStat.closingBalanceMinor == 49_500)
        #expect(dStat.flows.map(\.kind) == [.expense, .transfer])
        #expect(report2.totalInflowMinor == 50_000)
        #expect(report2.totalOutflowMinor == 50_500)
        #expect(report2.totalNetChangeMinor == -500)
        #expect(report2.totalClosingNetMinor == -500)
        let overview2 = try engine2.overview(range: range, currency: cny)
        #expect(overview2.netExpenseMinor == 500)
        #expect(overview2.balanceMinor == -500)
        let trend2 = try engine2.assetTrend(range: range, currency: cny, unit: .month)
        #expect(trend2.points[0].assetMinor == 49_500) // d
        #expect(trend2.points[0].liabilityMinor == 50_000) // c 透支
        #expect(trend2.points[0].netMinor == -500)
    }

    @Test("T04 同币种转账：仅一笔聚合、两端各一条资金腿；收支为 0、净资产不变、转账单独标注")
    func sameCurrencyTransferHasNoIncomeExpense() throws {
        let a = makeAccount("银行卡", initial: 100_000, opening: utc(2026, 1, 1), sortOrder: 0)
        let b = makeAccount("储蓄", initial: 0, opening: utc(2026, 1, 1), sortOrder: 1)
        let transfer = makeTransfer(20_000, from: a, to: b, at: utc(2026, 1, 10))
        let engine = makeEngine(transactions: [transfer], accounts: [a, b])
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1))

        let overview = try engine.overview(range: range, currency: cny)
        #expect(overview == CashFlowOverview.zero(currencyCode: cny, range: range))
        #expect(overview.transactionCount == 0)

        let report = try engine.accountStatistics(range: range, currency: cny)
        #expect(report.accounts.count == 2)
        #expect(report.accounts.map(\.accountID) == [a.id, b.id])
        #expect(report.accounts.allSatisfy { $0.transactionCount == 1 })
        #expect(report.transactionCount == 1)

        let aStat = try #require(report.statistic(forAccountID: a.id))
        #expect(aStat.openingBalanceMinor == 100_000)
        #expect(aStat.inflowMinor == 0)
        #expect(aStat.outflowMinor == 20_000)
        #expect(aStat.netChangeMinor == -20_000)
        #expect(aStat.closingBalanceMinor == 80_000)
        #expect(aStat.flows.map(\.kind) == [.transfer])
        #expect(aStat.transferOutflowMinor == 20_000)
        #expect(aStat.transferInflowMinor == 0)
        #expect(aStat.cashFlowInflowMinor == 0)
        #expect(aStat.cashFlowOutflowMinor == 0)

        let bStat = try #require(report.statistic(forAccountID: b.id))
        #expect(bStat.openingBalanceMinor == 0)
        #expect(bStat.inflowMinor == 20_000)
        #expect(bStat.outflowMinor == 0)
        #expect(bStat.netChangeMinor == 20_000)
        #expect(bStat.closingBalanceMinor == 20_000)
        #expect(bStat.flows.map(\.kind) == [.transfer])
        #expect(bStat.transferInflowMinor == 20_000)
        #expect(bStat.cashFlowInflowMinor == 0)

        // 合计层面：流入=流出（内部转账两端），净资产不变
        #expect(report.totalOpeningNetMinor == 100_000)
        #expect(report.totalInflowMinor == 20_000)
        #expect(report.totalOutflowMinor == 20_000)
        #expect(report.totalNetChangeMinor == 0)
        #expect(report.totalClosingNetMinor == 100_000)

        let trend = try engine.assetTrend(range: range, currency: cny, unit: .month)
        #expect(trend.opening.netMinor == 100_000)
        #expect(trend.points[0].netMinor == 100_000)
        #expect(trend.points[0].assetMinor == 100_000)
        #expect(trend.points[0].liabilityMinor == 0)
    }

    @Test("期初/流入/流出/净变动/期末/交易数：校准拆分、新开户期初余额生效；恒等式与 BalanceEngine 对账")
    func adjustmentsAndMidRangeOpeningFlows() throws {
        let a = makeAccount("银行卡", initial: 100_000, opening: utc(2026, 1, 1), sortOrder: 0)
        let d = makeAccount("二月新开户", initial: 50_000, opening: utc(2026, 2, 15), sortOrder: 1)
        let f = makeAccount("二月负期初", initial: -3_000, opening: utc(2026, 2, 20), sortOrder: 2)
        let archived = makeAccount("归档零账户", initial: 0, opening: utc(2026, 1, 1), sortOrder: 9, archived: true)
        let food = makeCategory("餐饮")

        let expense = makeExpense(1_000, account: a, allocations: [(food, 1_000)], at: utc(2026, 1, 5))
        let adjustUp = makeAdjustment(2_000, account: a, at: utc(2026, 1, 10))
        let adjustDown = makeAdjustment(-500, account: a, at: utc(2026, 1, 15))
        let transactions = [expense, adjustUp, adjustDown]
        let engine = makeEngine(transactions: transactions, accounts: [a, d, f, archived], categories: [food])
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 3, 1))
        let report = try engine.accountStatistics(range: range, currency: cny)

        // 排序：用户账户按 sortOrder，归档账户也在内，系统账户不存在
        #expect(report.accounts.map(\.accountID) == [a.id, d.id, f.id, archived.id])
        #expect(report.accounts.count == 4)
        #expect(report.accountsWithActivity.map(\.accountID) == [a.id, d.id, f.id])

        let aStat = try #require(report.statistic(forAccountID: a.id))
        #expect(aStat.openingBalanceMinor == 100_000)
        #expect(aStat.inflowMinor == 2_000)
        #expect(aStat.outflowMinor == 1_500)
        #expect(aStat.netChangeMinor == 500)
        #expect(aStat.closingBalanceMinor == 100_500)
        #expect(aStat.transactionCount == 3)
        #expect(aStat.flows.map(\.kind) == [.expense, .adjustment])
        #expect(aStat.expenseOutflowMinor == 1_000)
        #expect(aStat.adjustmentInflowMinor == 2_000)
        #expect(aStat.adjustmentOutflowMinor == 500)
        #expect(aStat.adjustmentNetMinor == 1_500)
        #expect(aStat.transferInflowMinor == 0)
        #expect(aStat.transferOutflowMinor == 0)
        #expect(aStat.sharedInflowMinor == 0)
        #expect(aStat.hasActivity)
        #expect(aStat.closingBalanceMinor == aStat.openingBalanceMinor + aStat.inflowMinor - aStat.outflowMinor)

        // d：期初 0（2/15 才开户），期初余额生效作为资金腿计入流入；不是交易 → transactionCount 0
        let dStat = try #require(report.statistic(forAccountID: d.id))
        #expect(dStat.openingBalanceMinor == 0)
        #expect(dStat.inflowMinor == 50_000)
        #expect(dStat.outflowMinor == 0)
        #expect(dStat.netChangeMinor == 50_000)
        #expect(dStat.closingBalanceMinor == 50_000)
        #expect(dStat.transactionCount == 0)
        #expect(dStat.flows.count == 1)
        #expect(dStat.flows[0].kind == .openingBalance)
        #expect(dStat.flows[0].inflowMinor == 50_000)
        #expect(dStat.flows[0].transactionCount == 0)
        #expect(dStat.openingBalanceInflowMinor == 50_000)

        // f：负期初 → 期初余额生效计入流出，期末为负（负债）
        let fStat = try #require(report.statistic(forAccountID: f.id))
        #expect(fStat.openingBalanceMinor == 0)
        #expect(fStat.inflowMinor == 0)
        #expect(fStat.outflowMinor == 3_000)
        #expect(fStat.netChangeMinor == -3_000)
        #expect(fStat.closingBalanceMinor == -3_000)
        #expect(fStat.transactionCount == 0)
        #expect(fStat.flows.map(\.kind) == [.openingBalance])
        #expect(fStat.openingBalanceOutflowMinor == 3_000)
        #expect(fStat.hasActivity)

        let archivedStat = try #require(report.statistic(forAccountID: archived.id))
        #expect(archivedStat.isArchived)
        #expect(archivedStat.openingBalanceMinor == 0)
        #expect(archivedStat.closingBalanceMinor == 0)
        #expect(archivedStat.transactionCount == 0)
        #expect(archivedStat.flows.isEmpty)
        #expect(!archivedStat.hasActivity)

        // 报告合计
        #expect(report.totalOpeningNetMinor == 100_000)
        #expect(report.totalInflowMinor == 52_000)
        #expect(report.totalOutflowMinor == 4_500)
        #expect(report.totalNetChangeMinor == 47_500)
        #expect(report.totalClosingNetMinor == 147_500)
        #expect(report.totalClosingNetMinor == report.totalOpeningNetMinor + report.totalNetChangeMinor)
        #expect(report.transactionCount == 3)

        // 与 BalanceEngine 在 range.end 前一刻的余额逐账户对账
        for account in [a, d, f, archived] {
            let expectedClose = try BalanceEngine.balance(for: account, transactions: transactions, at: utc(2026, 3, 1), includeAtDate: false)
            let stat = try #require(report.statistic(forAccountID: account.id))
            #expect(stat.closingBalanceMinor == expectedClose)
        }

        // 空区间合法：期初 == 期末（2/15 开户的 d 在起点已生效为 50000；f 尚未开户为 0）
        let emptyRange = DateRange(start: utc(2026, 2, 15), end: utc(2026, 2, 15))
        let emptyReport = try engine.accountStatistics(range: emptyRange, currency: cny)
        #expect(emptyReport.totalOpeningNetMinor == 150_500) // a 100500 + d 50000 + f 0 + archived 0
        #expect(emptyReport.totalClosingNetMinor == 150_500)
        #expect(emptyReport.totalInflowMinor == 0)
        #expect(emptyReport.totalOutflowMinor == 0)
        #expect(emptyReport.transactionCount == 0)
        #expect(emptyReport.accounts.allSatisfy { $0.flows.isEmpty && $0.transactionCount == 0 })
        #expect(emptyReport.statistic(forAccountID: a.id)?.openingBalanceMinor == 100_500)
        #expect(emptyReport.statistic(forAccountID: d.id)?.closingBalanceMinor == 50_000)
        #expect(emptyReport.statistic(forAccountID: f.id)?.closingBalanceMinor == 0)

        // 无账户输入：账户报告为空、合计为 0（收支概览仍可仅凭 allocations 统计）
        let noAccountsEngine = makeEngine(transactions: transactions, accounts: [], categories: [food])
        let noAccountsReport = try noAccountsEngine.accountStatistics(range: range, currency: cny)
        #expect(noAccountsReport.accounts.isEmpty)
        #expect(noAccountsReport.totalOpeningNetMinor == 0)
        #expect(noAccountsReport.totalClosingNetMinor == 0)
        // 报告级交易数按“涉及该币种”计：无 CNY 账户时，仅带 CNY allocation 的支出（1 笔）仍被计入；无 allocation 的校准不算
        #expect(noAccountsReport.transactionCount == 1)
        #expect(throws: StatisticsError.invalidCurrency("BTC")) {
            _ = try engine.accountStatistics(range: range, currency: "BTC")
        }
        #expect(throws: StatisticsError.invalidRange) {
            _ = try engine.accountStatistics(
                range: DateRange(start: utc(2026, 3, 1), end: utc(2026, 2, 1)),
                currency: cny
            )
        }
    }

    @Test("T11 我先付/别人先付/分账结算：账户流向含全部资金腿，本人份额、他人份额、内部往来与结算分别标注")
    func sharedExpenseAndSettlementFlows() throws {
        let own = makeAccount("银行卡", initial: 100_000, opening: utc(2026, 1, 1), sortOrder: 0)
        let cash = makeAccount("备用金", initial: 0, opening: utc(2026, 1, 1), sortOrder: 1)
        let receivable = makeAccount("分账应收", initial: 0, opening: utc(2026, 1, 1), sortOrder: 2, systemKind: .receivable)
        let payable = makeAccount("分账应付", initial: 0, opening: utc(2026, 1, 1), sortOrder: 3, systemKind: .payable)
        let food = makeCategory("餐饮")
        let daily = makeCategory("日用品")
        let jia = makeCounterparty("甲", kind: .person)
        let yi = makeCounterparty("乙", kind: .person)

        let iPaid = makeSharedExpenseIPaid(
            total: 30_000,
            ownAllocations: [(food, 6_000), (daily, 4_000)],
            payer: own,
            receivable: receivable,
            participants: [(jia, 12_000), (yi, 8_000)],
            at: utc(2026, 1, 10)
        )
        let otherPaid = makeSharedExpenseOtherPaid(
            own: 8_000,
            ownAllocations: [(food, 8_000)],
            payable: payable,
            payer: jia,
            participants: [(yi, 2_000)],
            at: utc(2026, 1, 15)
        )
        let participantID = iPaid.sharedExpenseDetails?.participants.first?.id
        let receive = makeSharedSettlement(
            direction: .receive,
            amount: 5_000,
            cash: own,
            systemAccount: receivable,
            original: iPaid,
            participantID: participantID,
            counterparty: jia,
            at: utc(2026, 1, 20)
        )
        let pay = makeSharedSettlement(
            direction: .pay,
            amount: 3_000,
            cash: cash,
            systemAccount: payable,
            original: otherPaid,
            counterparty: jia,
            at: utc(2026, 1, 25)
        )

        let transactions = [iPaid, otherPaid, receive, pay]
        let engine = makeEngine(
            transactions: transactions,
            accounts: [own, cash, receivable, payable],
            categories: [food, daily],
            counterparties: [jia, yi]
        )
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1))
        let report = try engine.accountStatistics(range: range, currency: cny)

        // 排序：普通账户按 sortOrder，系统账户在后（payable < receivable）
        #expect(report.accounts.map(\.accountID) == [own.id, cash.id, payable.id, receivable.id])

        // 本人付款账户：流出 30000 拆为本人支出 10000 + 代垫他人 20000；收款 5000 为分账往来流入
        let ownStat = try #require(report.statistic(forAccountID: own.id))
        #expect(ownStat.openingBalanceMinor == 100_000)
        #expect(ownStat.inflowMinor == 5_000)
        #expect(ownStat.outflowMinor == 30_000)
        #expect(ownStat.netChangeMinor == -25_000)
        #expect(ownStat.closingBalanceMinor == 75_000)
        #expect(ownStat.transactionCount == 2)
        #expect(ownStat.flows.map(\.kind) == [.expense, .sharedInternal])
        #expect(ownStat.expenseOutflowMinor == 10_000)
        #expect(ownStat.sharedInflowMinor == 5_000)
        #expect(ownStat.sharedOutflowMinor == 20_000)
        #expect(ownStat.sharedNetMinor == -15_000)
        #expect(ownStat.cashFlowInflowMinor == 0)
        #expect(ownStat.cashFlowOutflowMinor == 10_000)
        #expect(ownStat.flow(.sharedInternal)?.transactionCount == 2) // 分账 + 结算收款
        #expect(ownStat.flow(.expense)?.transactionCount == 1)

        // 备用金：分账还款 3000 → 全部是分账往来流出
        let cashStat = try #require(report.statistic(forAccountID: cash.id))
        #expect(cashStat.inflowMinor == 0)
        #expect(cashStat.outflowMinor == 3_000)
        #expect(cashStat.closingBalanceMinor == -3_000)
        #expect(cashStat.transactionCount == 1)
        #expect(cashStat.flows.map(\.kind) == [.sharedInternal])
        #expect(cashStat.sharedOutflowMinor == 3_000)
        #expect(cashStat.expenseOutflowMinor == 0)

        // 应付：别人先付产生 −8000，还款 +3000 → 期末 −5000，全部是分账往来
        let payableStat = try #require(report.statistic(forAccountID: payable.id))
        #expect(payableStat.isSystem)
        #expect(payableStat.systemKind == .payable)
        #expect(payableStat.inflowMinor == 3_000)
        #expect(payableStat.outflowMinor == 8_000)
        #expect(payableStat.netChangeMinor == -5_000)
        #expect(payableStat.closingBalanceMinor == -5_000)
        #expect(payableStat.transactionCount == 2)
        #expect(payableStat.flows.map(\.kind) == [.sharedInternal])
        #expect(payableStat.sharedInflowMinor == 3_000)
        #expect(payableStat.sharedOutflowMinor == 8_000)

        // 应收：代垫 +20000，收款 −5000 → 期末 +15000
        let receivableStat = try #require(report.statistic(forAccountID: receivable.id))
        #expect(receivableStat.isSystem)
        #expect(receivableStat.systemKind == .receivable)
        #expect(receivableStat.inflowMinor == 20_000)
        #expect(receivableStat.outflowMinor == 5_000)
        #expect(receivableStat.netChangeMinor == 15_000)
        #expect(receivableStat.closingBalanceMinor == 15_000)
        #expect(receivableStat.transactionCount == 2)
        #expect(receivableStat.flows.map(\.kind) == [.sharedInternal])

        // 报告合计 = 各账户净变动之和 = 净资产变化 −18000 = 收支结余
        #expect(report.totalOpeningNetMinor == 100_000)
        #expect(report.totalInflowMinor == 28_000) // 5000 + 3000 + 20000
        #expect(report.totalOutflowMinor == 46_000) // 30000 + 3000 + 8000 + 5000
        #expect(report.totalNetChangeMinor == -18_000)
        #expect(report.totalClosingNetMinor == 82_000)
        #expect(report.transactionCount == 4) // 两笔分账 + 两笔结算都涉及 CNY 账户

        // 收支：仅本人份额 10000 + 8000 = 18000；结算与代垫他人份额不进收支
        let overview = try engine.overview(range: range, currency: cny)
        #expect(overview.grossExpenseMinor == 18_000)
        #expect(overview.netExpenseMinor == 18_000)
        #expect(overview.grossIncomeMinor == 0)
        #expect(overview.transactionCount == 2)
        #expect(overview.expenseAllocationCount == 3) // 我先付本人份额拆 2 条 + 别人先付本人份额 1 条
        #expect(report.totalClosingNetMinor == report.totalOpeningNetMinor - overview.netExpenseMinor)

        // 资产趋势对账：资产 90000（own 75000 + 应收 15000），负债 8000（应付 5000 + 备用金透支 3000），净资产 82000
        let trend = try engine.assetTrend(range: range, currency: cny, unit: .month)
        #expect(trend.points[0].assetMinor == 90_000)
        #expect(trend.points[0].liabilityMinor == 8_000)
        #expect(trend.points[0].netMinor == 82_000)
        #expect(trend.points[0].netMinor == report.totalClosingNetMinor)
        // 账户统计汇总的净变动 = 资产趋势的净资产变化
        #expect(report.totalNetChangeMinor == trend.points[0].netMinor - trend.opening.netMinor)
    }

    @Test("收入/收入冲回/支出退款（含退到另一同币种账户）：六类收支流向分别归集")
    func incomeRefundReversalAndCrossAccountRefundFlows() throws {
        let a = makeAccount("银行卡", initial: 100_000, opening: utc(2026, 1, 1), sortOrder: 0)
        let b = makeAccount("另一张卡", initial: 0, opening: utc(2026, 1, 1), sortOrder: 1)
        let food = makeCategory("餐饮")
        let daily = makeCategory("日用品")
        let salary = makeCategory("工资", direction: .income)

        let income = makeIncome(50_000, account: a, category: salary, at: utc(2026, 1, 5))
        let splitExpense = makeExpense(10_000, account: a, allocations: [(food, 6_000), (daily, 4_000)], at: utc(2026, 1, 6))
        // 支出退款到另一张同币种卡（TXN-04-02）
        let refundToB = makeRefund(3_000, of: splitExpense, to: b, at: utc(2026, 1, 8), allocationIndex: 0)
        // 收入冲回：原收入账户减少
        let incomeReversal = makeRefund(2_000, of: income, to: a, at: utc(2026, 1, 9))
        // 支出退款回到原账户
        let refundToA = makeRefund(1_000, of: splitExpense, to: a, at: utc(2026, 1, 10), allocationIndex: 1)

        let transactions = [income, splitExpense, refundToB, incomeReversal, refundToA]
        let engine = makeEngine(transactions: transactions, accounts: [a, b], categories: [food, daily, salary])
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1))

        let overview = try engine.overview(range: range, currency: cny)
        #expect(overview.grossIncomeMinor == 50_000)
        #expect(overview.incomeReversalMinor == 2_000)
        #expect(overview.netIncomeMinor == 48_000)
        #expect(overview.grossExpenseMinor == 10_000)
        #expect(overview.refundMinor == 4_000) // 退款到 B 3000 + 退到 A 1000
        #expect(overview.netExpenseMinor == 6_000)
        #expect(overview.balanceMinor == 42_000)
        #expect(overview.transactionCount == 5)
        #expect(overview.incomeAllocationCount == 2)
        #expect(overview.expenseAllocationCount == 4) // 拆分 2 条 + 两笔退款各 1 条

        let report = try engine.accountStatistics(range: range, currency: cny)
        let aStat = try #require(report.statistic(forAccountID: a.id))
        #expect(aStat.openingBalanceMinor == 100_000)
        #expect(aStat.inflowMinor == 51_000) // 收入 50000 + 退款回原账户 1000
        #expect(aStat.outflowMinor == 12_000) // 支出 10000 + 收入冲回 2000
        #expect(aStat.netChangeMinor == 39_000)
        #expect(aStat.closingBalanceMinor == 139_000)
        #expect(aStat.transactionCount == 4) // 退到 B 的退款不涉及 A
        #expect(aStat.flows.map { $0.kind } == [AccountFlowKind.income, .expense, .expenseRefund, .incomeReversal])
        #expect(aStat.incomeInflowMinor == 50_000)
        #expect(aStat.incomeReversalOutflowMinor == 2_000)
        #expect(aStat.expenseOutflowMinor == 10_000)
        #expect(aStat.expenseRefundInflowMinor == 1_000)
        #expect(aStat.cashFlowInflowMinor == 51_000)
        #expect(aStat.cashFlowOutflowMinor == 12_000)
        #expect(aStat.transferInflowMinor == 0)
        #expect(aStat.adjustmentOutflowMinor == 0)

        let bStat = try #require(report.statistic(forAccountID: b.id))
        #expect(bStat.openingBalanceMinor == 0)
        #expect(bStat.inflowMinor == 3_000)
        #expect(bStat.outflowMinor == 0)
        #expect(bStat.netChangeMinor == 3_000)
        #expect(bStat.closingBalanceMinor == 3_000)
        #expect(bStat.transactionCount == 1)
        #expect(bStat.flows.map { $0.kind } == [AccountFlowKind.expenseRefund])
        #expect(bStat.expenseRefundInflowMinor == 3_000)
        #expect(bStat.cashFlowInflowMinor == 3_000)

        #expect(report.totalOpeningNetMinor == 100_000)
        #expect(report.totalInflowMinor == 54_000)
        #expect(report.totalOutflowMinor == 12_000)
        #expect(report.totalNetChangeMinor == 42_000)
        #expect(report.totalClosingNetMinor == 142_000)
        #expect(report.transactionCount == 5)
        #expect(report.totalClosingNetMinor == report.totalOpeningNetMinor + overview.balanceMinor)

        let trend = try engine.assetTrend(range: range, currency: cny, unit: .month)
        #expect(trend.opening.netMinor == 100_000)
        #expect(trend.points[0].netMinor == 142_000)
        #expect(trend.points[0].netMinor == report.totalClosingNetMinor)
    }

    @Test("归档/隐藏/系统账户均在结果中并标注，排序稳定；零活动账户可用 hasActivity 过滤")
    func accountFlagsAndSorting() throws {
        let hidden = makeAccount("隐藏账户", initial: 0, opening: utc(2026, 1, 1), sortOrder: 0, hidden: true)
        let archived = makeAccount("归档账户", initial: 0, opening: utc(2026, 1, 1), sortOrder: 1, archived: true)
        let normal = makeAccount("普通账户", initial: 0, opening: utc(2026, 1, 1), sortOrder: 2)
        let payable = makeAccount("应付系统", initial: 0, opening: utc(2026, 1, 1), sortOrder: 0, systemKind: .payable)
        let receivable = makeAccount("应收系统", initial: 0, opening: utc(2026, 1, 1), sortOrder: 0, systemKind: .receivable)

        let engine = makeEngine(
            transactions: [],
            accounts: [normal, receivable, hidden, payable, archived]
        )
        let report = try engine.accountStatistics(
            range: DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1)),
            currency: cny
        )
        // 普通账户在前按 sortOrder；系统账户排在最后（payable < receivable）；归档/隐藏不剔除
        #expect(report.accounts.map(\.accountID) == [hidden.id, archived.id, normal.id, payable.id, receivable.id])
        #expect(report.accounts.count == 5)
        #expect(report.accountsWithActivity.isEmpty)

        let hiddenStat = try #require(report.statistic(forAccountID: hidden.id))
        #expect(hiddenStat.isHidden)
        #expect(!hiddenStat.isArchived)
        #expect(!hiddenStat.isSystem)
        #expect(hiddenStat.systemKind == nil)
        let archivedStat = try #require(report.statistic(forAccountID: archived.id))
        #expect(archivedStat.isArchived)
        #expect(!archivedStat.isHidden)
        let normalStat = try #require(report.statistic(forAccountID: normal.id))
        #expect(!normalStat.isArchived)
        #expect(!normalStat.isHidden)
        #expect(!normalStat.hasActivity)
        let payableStat = try #require(report.statistic(forAccountID: payable.id))
        #expect(payableStat.isSystem)
        #expect(payableStat.systemKind == .payable)
        #expect(payableStat.isArchived == false)
        let receivableStat = try #require(report.statistic(forAccountID: receivable.id))
        #expect(receivableStat.isSystem)
        #expect(receivableStat.systemKind == .receivable)

        // 全零账户仍出现在报告里，但收支概览为空
        #expect(report.totalOpeningNetMinor == 0)
        #expect(report.totalClosingNetMinor == 0)
        #expect(report.totalInflowMinor == 0)
        #expect(report.totalOutflowMinor == 0)
        #expect(report.accounts.allSatisfy { $0.flows.isEmpty && $0.transactionCount == 0 })
        #expect(try engine.overview(range: DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1)), currency: cny).balanceMinor == 0)
    }
}

// MARK: - 6. 标签统计与商家统计

@Suite("Statistics 标签与商家统计")
struct StatisticsTagMerchantTests {
    @Test("T21 非互斥标签：同一交易分别计入每个标签，标签合计可超过总消费；多标签计数与提示数据齐全")
    func nonExclusiveTagStatistics() throws {
        let a = makeAccount("银行卡", currency: cny, initial: 100_000, opening: utc(2026, 1, 1), sortOrder: 0)
        let audAccount = makeAccount("澳元卡", currency: aud, initial: 0, opening: utc(2026, 1, 1), sortOrder: 1)
        let food = makeCategory("餐饮")
        let daily = makeCategory("日用品")
        let salary = makeCategory("工资", direction: .income)
        let travel = makeTag("旅行", colorHex: "#FF9500")
        let friend = makeTag("朋友", colorHex: "#5856D6")
        let unused = makeTag("未使用")

        let t1 = makeExpense(10_000, account: a, allocations: [(food, 10_000)], at: utc(2026, 1, 5), tags: [travel, friend])
        let t2 = makeExpense(5_000, account: a, allocations: [(food, 5_000)], at: utc(2026, 1, 6), tags: [travel])
        let t3 = makeIncome(20_000, account: a, category: salary, at: utc(2026, 1, 7), tags: [travel])
        let t4 = makeRefund(2_000, of: t1, to: a, at: utc(2026, 1, 8), tags: [travel, friend])
        let t5 = makeExpense(3_000, account: a, allocations: [(daily, 3_000)], at: utc(2026, 1, 9)) // 无标签
        let t6Deleted = makeExpense(
            999,
            account: a,
            allocations: [(food, 999)],
            at: utc(2026, 1, 10),
            tags: [travel, friend],
            deletedAt: utc(2026, 1, 11)
        )
        // AUD 的带标签支出不得进入 CNY 标签统计
        let t7Aud = makeExpense(4_000, account: audAccount, allocations: [(food, 4_000)], at: utc(2026, 1, 12), tags: [travel, friend])

        let engine = makeEngine(
            transactions: [t1, t2, t3, t4, t5, t6Deleted, t7Aud],
            accounts: [a, audAccount],
            categories: [food, daily, salary],
            tags: [travel, friend, unused]
        )
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1))
        let report = try engine.tagStatistics(range: range, currency: cny)

        // 总体对照：grossExpense 10000+5000+3000；refund 2000；netExpense 16000；收入 20000
        #expect(report.overview.grossExpenseMinor == 18_000)
        #expect(report.overview.refundMinor == 2_000)
        #expect(report.overview.netExpenseMinor == 16_000)
        #expect(report.overview.grossIncomeMinor == 20_000)
        #expect(report.overview.netIncomeMinor == 20_000)
        #expect(report.overview.balanceMinor == 4_000)
        #expect(report.overview.transactionCount == 5)
        #expect(report.overview.expenseAllocationCount == 4)
        // 只有被使用的标签成行（未使用/已删除/AUD 的标签事务不产生行）
        #expect(report.tags.count == 2)
        #expect(report.transactionsWithMultipleTagsCount == 2) // t1 与 t4（退款）均带两个标签
        #expect(report.hasOverlappingTags)
        #expect(report.disclaimer.contains("可能超过总消费"))

        // 净支出降序：旅行 13000 > 朋友 8000
        let travelRow = report.tags[0]
        #expect(travelRow.tagID == travel.id)
        #expect(travelRow.name == "旅行")
        #expect(travelRow.colorHex == "#FF9500")
        #expect(!travelRow.isArchived)
        #expect(travelRow.grossIncomeMinor == 20_000)
        #expect(travelRow.incomeReversalMinor == 0)
        #expect(travelRow.netIncomeMinor == 20_000)
        #expect(travelRow.grossExpenseMinor == 15_000) // t1 10000 + t2 5000
        #expect(travelRow.refundMinor == 2_000)
        #expect(travelRow.netExpenseMinor == 13_000)
        #expect(travelRow.netMinor == 7_000) // 20000 − 13000
        #expect(travelRow.transactionCount == 3) // t1、t2、t3（不含退款 t4）
        #expect(travelRow.expenseTransactionCount == 2)
        #expect(travelRow.incomeTransactionCount == 1)
        #expect(travelRow.refundTransactionCount == 1)
        #expect(travelRow.allTransactionCount == 4)
        #expect(travelRow.allocationCount == 4)

        let friendRow = report.tags[1]
        #expect(friendRow.tagID == friend.id)
        #expect(friendRow.name == "朋友")
        #expect(friendRow.colorHex == "#5856D6")
        #expect(friendRow.grossIncomeMinor == 0)
        #expect(friendRow.netIncomeMinor == 0)
        #expect(friendRow.grossExpenseMinor == 10_000)
        #expect(friendRow.refundMinor == 2_000)
        #expect(friendRow.netExpenseMinor == 8_000)
        #expect(friendRow.netMinor == -8_000) // 仅有净支出
        #expect(friendRow.transactionCount == 1) // t1（退款不计新消费）
        #expect(friendRow.expenseTransactionCount == 1)
        #expect(friendRow.incomeTransactionCount == 0)
        #expect(friendRow.refundTransactionCount == 1)
        #expect(friendRow.allTransactionCount == 2)
        #expect(friendRow.allocationCount == 2)

        // “合计可能超过总消费”所需数据：各标签直接相加 > 总体，确实存在多标签交易
        #expect(report.sumOfTagGrossExpenseMinor == 25_000)
        #expect(report.sumOfTagGrossExpenseMinor > report.overview.grossExpenseMinor)
        #expect(report.sumOfTagNetExpenseMinor == 21_000)
        #expect(report.sumOfTagNetExpenseMinor > report.overview.netExpenseMinor)
        #expect(report.sumOfTagNetIncomeMinor == 20_000)
        // 单标签交易不会重复：旅行与朋友在 t1 上各 10000，合计 20000 > 单笔支出 10000
        #expect(travelRow.grossExpenseMinor + friendRow.grossExpenseMinor == 25_000)

        // AUD 报表只含 AUD 的标签数据
        let audReport = try engine.tagStatistics(range: range, currency: aud)
        #expect(audReport.tags.count == 2)
        #expect(audReport.overview.grossExpenseMinor == 4_000)
        #expect(audReport.tags.allSatisfy { $0.grossExpenseMinor == 4_000 && $0.refundMinor == 0 })
        #expect(audReport.transactionsWithMultipleTagsCount == 1)
        #expect(audReport.hasOverlappingTags)

        // 空数据
        let empty = try makeEngine(transactions: []).tagStatistics(range: range, currency: cny)
        #expect(empty.tags.isEmpty)
        #expect(empty.overview == CashFlowOverview.zero(currencyCode: cny, range: range))
        #expect(empty.sumOfTagNetExpenseMinor == 0)
        #expect(empty.sumOfTagGrossExpenseMinor == 0)
        #expect(empty.transactionsWithMultipleTagsCount == 0)
        #expect(!empty.hasOverlappingTags)
        #expect(empty.disclaimer == TagStatisticsReport.nonExclusiveDisclaimer)
    }

    @Test("仅有退款的标签：净支出为负、新消费笔数为 0、退款笔数单列；不除零")
    func refundOnlyTag() throws {
        let a = makeAccount("银行卡", initial: 100_000, opening: utc(2026, 1, 1))
        let food = makeCategory("餐饮")
        let x = makeTag("X")
        let y = makeTag("Y")

        let original = makeExpense(5_000, account: a, allocations: [(food, 5_000)], at: utc(2026, 1, 5), tags: [x])
        let refund = makeRefund(3_000, of: original, to: a, at: utc(2026, 1, 10), tags: [x, y])
        let engine = makeEngine(transactions: [original, refund], accounts: [a], categories: [food], tags: [x, y])
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1))
        let report = try engine.tagStatistics(range: range, currency: cny)

        #expect(report.tags.count == 2)
        let xRow = report.tags[0]
        #expect(xRow.tagID == x.id)
        #expect(xRow.grossExpenseMinor == 5_000)
        #expect(xRow.refundMinor == 3_000)
        #expect(xRow.netExpenseMinor == 2_000)
        #expect(xRow.netMinor == -2_000)
        #expect(xRow.transactionCount == 1)
        #expect(xRow.refundTransactionCount == 1)
        #expect(xRow.allTransactionCount == 2)

        let yRow = report.tags[1]
        #expect(yRow.tagID == y.id)
        #expect(yRow.grossExpenseMinor == 0)
        #expect(yRow.refundMinor == 3_000)
        #expect(yRow.netExpenseMinor == -3_000) // 仅有退款：净支出为负
        #expect(yRow.netMinor == 3_000)
        #expect(yRow.transactionCount == 0) // 退款不算新消费
        #expect(yRow.expenseTransactionCount == 0)
        #expect(yRow.refundTransactionCount == 1)
        #expect(yRow.allTransactionCount == 1)
        #expect(yRow.allocationCount == 1)

        #expect(report.overview.grossExpenseMinor == 5_000)
        #expect(report.overview.refundMinor == 3_000)
        #expect(report.overview.netExpenseMinor == 2_000)
        #expect(report.overview.transactionCount == 2)
        #expect(report.transactionsWithMultipleTagsCount == 1) // 退款 txn 同时带 X、Y
        #expect(report.sumOfTagNetExpenseMinor == -1_000) // 2000 + (−3000)
        #expect(report.sumOfTagGrossExpenseMinor == 5_000)
    }

    @Test("商家统计：退款抵扣金额但不计新消费；未指定用 nil 行并排最后；纯退款商家成行；币种隔离")
    func merchantStatisticsRefundAndUnspecified() throws {
        let cnyAccount = makeAccount("银行卡", currency: cny, initial: 200_000, opening: utc(2025, 12, 1), sortOrder: 0)
        let audAccount = makeAccount("澳元卡", currency: aud, initial: 0, opening: utc(2026, 1, 1), sortOrder: 1)
        let food = makeCategory("餐饮")
        let salary = makeCategory("工资", direction: .income)
        let coffee = makeCounterparty("咖啡店")
        let book = makeCounterparty("书店")
        let company = makeCounterparty("公司", kind: .other)
        let refundOnly = makeCounterparty("退款项")

        // 12 月支出（区间外），1 月发生退款 → 该商家 1 月为纯退款行
        let decemberExpense = makeExpense(1_000, account: cnyAccount, allocations: [(food, 1_000)], at: utc(2025, 12, 20), counterparty: refundOnly)
        let decemberRefund = makeRefund(700, of: decemberExpense, to: cnyAccount, at: utc(2026, 1, 11))

        let t1 = makeExpense(10_000, account: cnyAccount, allocations: [(food, 10_000)], at: utc(2026, 1, 5), counterparty: coffee)
        let t2 = makeExpense(4_000, account: cnyAccount, allocations: [(food, 4_000)], at: utc(2026, 1, 6), counterparty: coffee)
        let t3 = makeRefund(3_000, of: t1, to: cnyAccount, at: utc(2026, 1, 7))
        let t4 = makeIncome(5_000, account: cnyAccount, category: salary, at: utc(2026, 1, 8), counterparty: company)
        let t5 = makeExpense(2_000, account: cnyAccount, allocations: [(food, 2_000)], at: utc(2026, 1, 9), counterparty: book)
        let t6 = makeExpense(1_500, account: cnyAccount, allocations: [(food, 1_500)], at: utc(2026, 1, 10)) // 未指定
        let t7Aud = makeExpense(9_000, account: audAccount, allocations: [(food, 9_000)], at: utc(2026, 1, 13), counterparty: coffee)

        let transactions = [decemberExpense, decemberRefund, t1, t2, t3, t4, t5, t6, t7Aud]
        let engine = makeEngine(
            transactions: transactions,
            accounts: [cnyAccount, audAccount],
            categories: [food, salary],
            counterparties: [coffee, book, company, refundOnly]
        )
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1))
        let report = try engine.merchantStatistics(range: range, currency: cny)

        // 总体：支出 10000+4000+2000+1500=17500；退款 3000+700=3700；净支出 13800；收入 5000；结余 −8800
        #expect(report.overview.grossExpenseMinor == 17_500)
        #expect(report.overview.refundMinor == 3_700)
        #expect(report.overview.netExpenseMinor == 13_800)
        #expect(report.overview.grossIncomeMinor == 5_000)
        #expect(report.overview.netIncomeMinor == 5_000)
        #expect(report.overview.balanceMinor == -8_800)
        #expect(report.overview.transactionCount == 7)
        #expect(report.overview.incomeAllocationCount == 1)
        #expect(report.overview.expenseAllocationCount == 6)

        // 顺序：咖啡店 11000 > 书店 2000 > 公司 0 > 退款项 −700 > 未指定（固定最后）
        #expect(report.merchants.count == 5)
        let coffeeRow = report.merchants[0]
        let bookRow = report.merchants[1]
        let companyRow = report.merchants[2]
        let refundOnlyRow = report.merchants[3]
        let unspecifiedRow = report.merchants[4]
        #expect(coffeeRow.counterpartyID == coffee.id)
        #expect(coffeeRow.name == "咖啡店")
        #expect(coffeeRow.kind == .merchant)
        #expect(!coffeeRow.isUnspecified)
        #expect(coffeeRow.grossExpenseMinor == 14_000) // t1 10000 + t2 4000
        #expect(coffeeRow.refundMinor == 3_000)
        #expect(coffeeRow.netExpenseMinor == 11_000)
        #expect(coffeeRow.netMinor == -11_000)
        #expect(coffeeRow.grossIncomeMinor == 0)
        #expect(coffeeRow.transactionCount == 2) // 退款不计新消费
        #expect(coffeeRow.expenseTransactionCount == 2)
        #expect(coffeeRow.incomeTransactionCount == 0)
        #expect(coffeeRow.refundTransactionCount == 1)
        #expect(coffeeRow.allTransactionCount == 3)
        #expect(coffeeRow.allocationCount == 3)

        #expect(bookRow.counterpartyID == book.id)
        #expect(bookRow.netExpenseMinor == 2_000)
        #expect(bookRow.transactionCount == 1)
        #expect(bookRow.refundTransactionCount == 0)
        #expect(bookRow.allTransactionCount == 1)

        // 纯退款商家：12 月支出不在区间，1 月只有退款 → 净支出 −700，新消费 0 笔
        #expect(refundOnlyRow.counterpartyID == refundOnly.id)
        #expect(refundOnlyRow.name == "退款项")
        #expect(refundOnlyRow.grossExpenseMinor == 0)
        #expect(refundOnlyRow.refundMinor == 700)
        #expect(refundOnlyRow.netExpenseMinor == -700)
        #expect(refundOnlyRow.netMinor == 700)
        #expect(refundOnlyRow.transactionCount == 0)
        #expect(refundOnlyRow.expenseTransactionCount == 0)
        #expect(refundOnlyRow.refundTransactionCount == 1)
        #expect(refundOnlyRow.allTransactionCount == 1)
        #expect(refundOnlyRow.allocationCount == 1)

        // 未指定商家：counterpartyID == nil，不是伪造 UUID；排在最后
        #expect(unspecifiedRow.isUnspecified)
        #expect(unspecifiedRow.counterpartyID == nil)
        #expect(unspecifiedRow.name == "未指定")
        #expect(unspecifiedRow.kind == nil)
        #expect(unspecifiedRow.grossExpenseMinor == 1_500)
        #expect(unspecifiedRow.netExpenseMinor == 1_500)
        #expect(unspecifiedRow.netMinor == -1_500)
        #expect(unspecifiedRow.transactionCount == 1)
        #expect(unspecifiedRow.refundTransactionCount == 0)
        #expect(unspecifiedRow.allTransactionCount == 1)
        #expect(report.merchants.last?.isUnspecified == true)
        #expect(report.unspecifiedMerchant == unspecifiedRow)
        #expect(report.specifiedMerchants.map(\.name) == ["咖啡店", "书店", "公司", "退款项"])
        #expect(report.statistic(forCounterpartyID: nil) == unspecifiedRow)
        #expect(report.statistic(forCounterpartyID: coffee.id) == coffeeRow)
        #expect(report.statistic(forCounterpartyID: company.id) == companyRow)

        // 收入商家：公司只有收入 → 净收入 5000
        #expect(companyRow.kind == .other)
        #expect(companyRow.grossIncomeMinor == 5_000)
        #expect(companyRow.netIncomeMinor == 5_000)
        #expect(companyRow.grossExpenseMinor == 0)
        #expect(companyRow.netExpenseMinor == 0)
        #expect(companyRow.netMinor == 5_000)
        #expect(companyRow.transactionCount == 1)
        #expect(companyRow.incomeTransactionCount == 1)
        #expect(companyRow.expenseTransactionCount == 0)
        #expect(companyRow.refundTransactionCount == 0)

        // 各商家直接相加与总体对账（所有交易都有商家或未指定归属）
        #expect(sum(report.merchants.map(\.netExpenseMinor)) == report.overview.netExpenseMinor)
        #expect(sum(report.merchants.map(\.netIncomeMinor)) == report.overview.netIncomeMinor)
        #expect(report.merchants.reduce(0) { $0 + $1.transactionCount } == 5) // 新消费/收入笔数
        #expect(report.merchants.reduce(0) { $0 + $1.refundTransactionCount } == 2)
        #expect(report.merchants.reduce(0) { $0 + $1.transactionCount + $1.refundTransactionCount } == report.overview.transactionCount)

        // AUD 报表独立：仅咖啡店 9000 AUD 支出
        let audReport = try engine.merchantStatistics(range: range, currency: aud)
        #expect(audReport.overview.grossExpenseMinor == 9_000)
        #expect(audReport.overview.netExpenseMinor == 9_000)
        #expect(audReport.merchants.count == 1)
        #expect(audReport.merchants[0].counterpartyID == coffee.id)
        #expect(audReport.merchants[0].netExpenseMinor == 9_000)
        #expect(audReport.merchants[0].transactionCount == 1)
        #expect(audReport.unspecifiedMerchant == nil)
        // CNY 报表不受 AUD 交易影响
        #expect(report.overview.netExpenseMinor == 13_800)

        // 空数据
        let empty = try makeEngine(transactions: []).merchantStatistics(range: range, currency: cny)
        #expect(empty.merchants.isEmpty)
        #expect(empty.unspecifiedMerchant == nil)
        #expect(empty.overview == CashFlowOverview.zero(currencyCode: cny, range: range))
    }

    @Test("商家：未匹配到 Counterparty 的 ID 以“未知商家”成行；仅有未指定交易时仍产出 nil 行")
    func unknownCounterpartyFallbackAndUnspecifiedOnly() throws {
        let a = makeAccount("银行卡", initial: 100_000, opening: utc(2026, 1, 1))
        let food = makeCategory("餐饮")
        let ghost = makeCounterparty("幽灵商家")
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1))

        let ghostExpense = makeExpense(800, account: a, allocations: [(food, 800)], at: utc(2026, 1, 5), counterparty: ghost)
        let unnamedExpense = makeExpense(300, account: a, allocations: [(food, 300)], at: utc(2026, 1, 6))
        // 不把 ghost 传入 counterparties → 名称回退“未知商家”
        let engine = makeEngine(transactions: [ghostExpense, unnamedExpense], accounts: [a], categories: [food])
        let report = try engine.merchantStatistics(range: range, currency: cny)

        #expect(report.merchants.count == 2)
        let ghostRow = report.merchants[0]
        #expect(ghostRow.counterpartyID == ghost.id)
        #expect(ghostRow.name == "未知商家")
        #expect(ghostRow.kind == nil)
        #expect(!ghostRow.isUnspecified)
        #expect(ghostRow.netExpenseMinor == 800)
        #expect(ghostRow.transactionCount == 1)
        let unnamedRow = report.merchants[1]
        #expect(unnamedRow.counterpartyID == nil)
        #expect(unnamedRow.isUnspecified)
        #expect(unnamedRow.name == "未指定")
        #expect(unnamedRow.netExpenseMinor == 300)
        #expect(report.unspecifiedMerchant == unnamedRow)

        // 仅有未指定交易：merchants 也含 nil 行
        let onlyUnnamed = try makeEngine(transactions: [unnamedExpense], accounts: [a], categories: [food])
            .merchantStatistics(range: range, currency: cny)
        #expect(onlyUnnamed.merchants.count == 1)
        #expect(onlyUnnamed.merchants[0].counterpartyID == nil)
        #expect(onlyUnnamed.merchants[0].isUnspecified)
        #expect(onlyUnnamed.unspecifiedMerchant?.counterpartyID == nil)
        #expect(onlyUnnamed.specifiedMerchants.isEmpty)
    }

    @Test("标签：未知 ID 回退“未知标签”；归档标签仍成行并标 isArchived；重复 tagID 去重不虚增多标签计数")
    func unknownArchivedAndDuplicateTags() throws {
        let a = makeAccount("银行卡", initial: 100_000, opening: utc(2026, 1, 1))
        let food = makeCategory("餐饮")
        let archived = makeTag("已归档标签", colorHex: "#8E8E93", archived: true)
        let ghost = makeTag("幽灵标签")
        let range = DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1))

        // 同一 tagID 重复出现两次：应去重为 1 个标签，不计为“多标签交易”
        let duplicateTagExpense = makeTransaction(
            kind: .expense,
            occurredAt: utc(2026, 1, 5),
            postings: [Posting(accountID: a.id, currencyCode: cny, signedAmountMinor: -600)],
            allocations: [Allocation(categoryID: food.id, direction: .expense, currencyCode: cny, signedAmountMinor: 600)],
            tagIDs: [archived.id, archived.id]
        )
        // 幽灵标签不传给 engine → 名称回退“未知标签”
        let ghostTagExpense = makeExpense(400, account: a, allocations: [(food, 400)], at: utc(2026, 1, 6), tags: [ghost])

        // 只把 archived 放进 tags 列表；ghost 不在
        let engine = makeEngine(
            transactions: [duplicateTagExpense, ghostTagExpense],
            accounts: [a],
            categories: [food],
            tags: [archived]
        )
        let report = try engine.tagStatistics(range: range, currency: cny)

        #expect(report.tags.count == 2)
        let archivedRow = report.tags[0]
        #expect(archivedRow.tagID == archived.id)
        #expect(archivedRow.name == "已归档标签")
        #expect(archivedRow.colorHex == "#8E8E93")
        #expect(archivedRow.isArchived)
        #expect(archivedRow.netExpenseMinor == 600)
        #expect(archivedRow.transactionCount == 1)
        #expect(archivedRow.allTransactionCount == 1)

        let ghostRow = report.tags[1]
        #expect(ghostRow.tagID == ghost.id)
        #expect(ghostRow.name == "未知标签")
        #expect(ghostRow.colorHex == nil)
        #expect(!ghostRow.isArchived)
        #expect(ghostRow.netExpenseMinor == 400)
        #expect(ghostRow.transactionCount == 1)

        // 两笔交易各只有一个去重后的标签 → 没有多标签重复计入
        #expect(report.transactionsWithMultipleTagsCount == 0)
        #expect(!report.hasOverlappingTags)
        #expect(report.sumOfTagNetExpenseMinor == 1_000)
        #expect(report.overview.netExpenseMinor == 1_000)
        #expect(report.sumOfTagNetExpenseMinor == report.overview.netExpenseMinor)
    }
}

// MARK: - 7. 日历账单

@Suite("Statistics 日历账单")
struct StatisticsCalendarTests {
    @Test("每日净收入/净支出；转账、校准、分账结算分别计数且不进收支；无交易日也返回零值；按天合计等于概览")
    func dailyFlowsAndNonCashFlowCounts() throws {
        let a = makeAccount("银行卡", initial: 100_000, opening: utc(2026, 2, 1), sortOrder: 0)
        let b = makeAccount("储蓄", initial: 0, opening: utc(2026, 2, 1), sortOrder: 1)
        let receivable = makeAccount("分账应收", initial: 0, opening: utc(2026, 2, 1), sortOrder: 2, systemKind: .receivable)
        let food = makeCategory("餐饮")
        let salary = makeCategory("工资", direction: .income)
        let jia = makeCounterparty("甲", kind: .person)

        let beforeRange = makeExpense(888, account: a, allocations: [(food, 888)], at: utc(2026, 2, 28, 23, 0))
        let income = makeIncome(10_000, account: a, category: salary, at: utc(2026, 3, 1))
        let transfer = makeTransfer(5_000, from: a, to: b, at: utc(2026, 3, 1, 12, 0))
        let adjustment = makeAdjustment(1_000, account: a, at: utc(2026, 3, 1, 13, 0))
        let expense = makeExpense(2_500, account: a, allocations: [(food, 2_500)], at: utc(2026, 3, 2, 9, 0))
        let refund = makeRefund(500, of: expense, to: a, at: utc(2026, 3, 2, 10, 0))
        let shared = makeSharedExpenseIPaid(
            total: 3_000,
            ownAllocations: [(food, 1_000)],
            payer: a,
            receivable: receivable,
            participants: [(jia, 2_000)],
            at: utc(2026, 3, 3, 8, 0)
        )
        let settlement = makeSharedSettlement(
            direction: .receive,
            amount: 500,
            cash: a,
            systemAccount: receivable,
            original: shared,
            participantID: shared.sharedExpenseDetails?.participants.first?.id,
            counterparty: jia,
            at: utc(2026, 3, 3, 9, 0)
        )
        let atEnd = makeExpense(999, account: a, allocations: [(food, 999)], at: utc(2026, 3, 6))

        let transactions = [beforeRange, income, transfer, adjustment, expense, refund, shared, settlement, atEnd]
        let engine = makeEngine(
            transactions: transactions,
            accounts: [a, b, receivable],
            categories: [food, salary],
            counterparties: [jia]
        )
        let range = DateRange(start: utc(2026, 3, 1), end: utc(2026, 3, 6))
        let report = try engine.calendarDays(range: range, currency: cny)

        #expect(report.currencyCode == cny)
        #expect(report.range == range)
        #expect(report.days.count == 5)
        #expect(report.days.map(\.dayKey) == ["2026-03-01", "2026-03-02", "2026-03-03", "2026-03-04", "2026-03-05"])
        #expect(report.days.map(\.date) == [
            utc(2026, 3, 1), utc(2026, 3, 2), utc(2026, 3, 3), utc(2026, 3, 4), utc(2026, 3, 5)
        ])
        #expect(report.days.map(\.range) == [
            DateRange(start: utc(2026, 3, 1), end: utc(2026, 3, 2)),
            DateRange(start: utc(2026, 3, 2), end: utc(2026, 3, 3)),
            DateRange(start: utc(2026, 3, 3), end: utc(2026, 3, 4)),
            DateRange(start: utc(2026, 3, 4), end: utc(2026, 3, 5)),
            DateRange(start: utc(2026, 3, 5), end: utc(2026, 3, 6))
        ])

        // 3/1：收入 10000；转账与校准单独计数、不进收支
        let day1 = report.days[0]
        #expect(day1.netIncomeMinor == 10_000)
        #expect(day1.grossIncomeMinor == 10_000)
        #expect(day1.grossExpenseMinor == 0)
        #expect(day1.netExpenseMinor == 0)
        #expect(day1.balanceMinor == 10_000)
        #expect(day1.transactionCount == 3) // 收入 + 转账 + 校准
        #expect(day1.transferCount == 1)
        #expect(day1.adjustmentCount == 1)
        #expect(day1.sharedSettlementCount == 0)

        // 3/2：支出 2500 − 退款 500 = 净支出 2000
        let day2 = report.days[1]
        #expect(day2.grossExpenseMinor == 2_500)
        #expect(day2.refundMinor == 500)
        #expect(day2.netExpenseMinor == 2_000)
        #expect(day2.netIncomeMinor == 0)
        #expect(day2.balanceMinor == -2_000)
        #expect(day2.transactionCount == 2)
        #expect(day2.transferCount == 0)
        #expect(day2.adjustmentCount == 0)

        // 3/3：我先付仅本人份额 1000 计支出；分账结算不进收支但单独计数
        let day3 = report.days[2]
        #expect(day3.grossExpenseMinor == 1_000)
        #expect(day3.netExpenseMinor == 1_000)
        #expect(day3.balanceMinor == -1_000)
        #expect(day3.transactionCount == 2) // 分账 + 结算
        #expect(day3.sharedSettlementCount == 1)
        #expect(day3.transferCount == 0)
        #expect(day3.adjustmentCount == 0)

        // 3/4、3/5 无交易：仍返回零值日
        let day4 = report.days[3]
        let day5 = report.days[4]
        #expect(day4.overview == CashFlowOverview.zero(currencyCode: cny, range: day4.range))
        #expect(day5.overview == CashFlowOverview.zero(currencyCode: cny, range: day5.range))
        #expect(day4.transactionCount == 0)
        #expect(day5.transactionCount == 0)
        #expect(day5.transferCount == 0)
        #expect(day5.adjustmentCount == 0)

        // 全区间
        let overview = try engine.overview(range: range, currency: cny)
        #expect(report.overview == overview)
        #expect(report.overview.grossIncomeMinor == 10_000)
        #expect(report.overview.grossExpenseMinor == 3_500)
        #expect(report.overview.refundMinor == 500)
        #expect(report.overview.netExpenseMinor == 3_000)
        #expect(report.overview.balanceMinor == 7_000)
        #expect(report.overview.transactionCount == 4) // 仅 allocation 交易：收入/支出/退款/分账
        #expect(report.overview.expenseAllocationCount == 3) // 支出 + 退款 + 分账本人份额
        // 日历逐日对账
        #expect(sum(report.days.map(\.grossIncomeMinor)) == report.overview.grossIncomeMinor)
        #expect(sum(report.days.map(\.grossExpenseMinor)) == report.overview.grossExpenseMinor)
        #expect(sum(report.days.map(\.refundMinor)) == report.overview.refundMinor)
        #expect(sum(report.days.map(\.netExpenseMinor)) == report.overview.netExpenseMinor)
        #expect(sum(report.days.map(\.balanceMinor)) == report.overview.balanceMinor)
        #expect(report.days.reduce(0) { $0 + $1.transactionCount } == 7) // 3 + 2 + 2
        #expect(report.days.reduce(0) { $0 + $1.transferCount } == 1)
        #expect(report.days.reduce(0) { $0 + $1.adjustmentCount } == 1)
        #expect(report.days.reduce(0) { $0 + $1.sharedSettlementCount } == 1)
        #expect(report.day(forDayKey: "2026-03-02")?.netExpenseMinor == 2_000)
        #expect(report.day(forDayKey: "2026-03-04")?.transactionCount == 0)
        #expect(report.day(forDayKey: "2026-03-09") == nil)
    }

    @Test("DST：春季 23 小时日与秋季 25 小时日按真实本地日分界，交易按本地日归属")
    func dstCalendarDays() throws {
        let newYork = "America/New_York"
        let a = makeAccount("美元卡", currency: "USD", initial: 1_000_000, opening: local(2026, 1, 1, in: newYork))
        let food = makeCategory("餐饮")
        let salary = makeCategory("工资", direction: .income)

        // 2026-03-08 02:00 → 03:00（23 小时日）
        let springTransactions = [
            makeIncome(1_000, account: a, category: salary, at: local(2026, 3, 7, 23, 30, in: newYork)),
            makeExpense(2_000, account: a, allocations: [(food, 2_000)], at: local(2026, 3, 8, 0, 30, in: newYork)),
            makeExpense(500, account: a, allocations: [(food, 500)], at: local(2026, 3, 8, 3, 30, in: newYork)),
            makeIncome(3_000, account: a, category: salary, at: local(2026, 3, 9, 0, 15, in: newYork))
        ]
        let springRange = DateRange(
            start: local(2026, 3, 7, in: newYork),
            end: local(2026, 3, 10, in: newYork)
        )
        let spring = try makeEngine(
            transactions: springTransactions,
            accounts: [a],
            categories: [food, salary],
            timeZoneID: newYork
        ).calendarDays(range: springRange, currency: "USD")

        #expect(spring.days.map(\.dayKey) == ["2026-03-07", "2026-03-08", "2026-03-09"])
        #expect(spring.days.map(\.date) == [
            local(2026, 3, 7, in: newYork),
            local(2026, 3, 8, in: newYork),
            local(2026, 3, 9, in: newYork)
        ])
        #expect(spring.days.map(\.range) == [
            DateRange(start: local(2026, 3, 7, in: newYork), end: local(2026, 3, 8, in: newYork)),
            DateRange(start: local(2026, 3, 8, in: newYork), end: local(2026, 3, 9, in: newYork)),
            DateRange(start: local(2026, 3, 9, in: newYork), end: local(2026, 3, 10, in: newYork))
        ])
        #expect(spring.days.map { $0.range.end.timeIntervalSince($0.range.start) } == [86_400, 82_800, 86_400])
        #expect(spring.days[0].netIncomeMinor == 1_000)
        #expect(spring.days[1].date == local(2026, 3, 8, in: newYork))
        #expect(spring.days[1].netExpenseMinor == 2_500) // 00:30 EST 与 03:30 EDT 同属 3/8
        #expect(spring.days[1].grossExpenseMinor == 2_500)
        #expect(spring.days[1].transactionCount == 2)
        #expect(spring.days[2].netIncomeMinor == 3_000)
        #expect(spring.days[2].transactionCount == 1)
        #expect(spring.overview.netExpenseMinor == 2_500)
        #expect(spring.overview.netIncomeMinor == 4_000)
        #expect(spring.overview.balanceMinor == 1_500)

        // 2026-11-01 02:00 → 01:00（25 小时日）
        let fallRange = DateRange(
            start: local(2026, 11, 1, in: newYork),
            end: local(2026, 11, 2, in: newYork)
        )
        let fallTransactions = [
            makeIncome(100, account: a, category: salary, at: local(2026, 11, 1, 0, 30, in: newYork)),
            makeExpense(700, account: a, allocations: [(food, 700)], at: local(2026, 11, 1, 23, 30, in: newYork))
        ]
        let fall = try makeEngine(
            transactions: fallTransactions,
            accounts: [a],
            categories: [food, salary],
            timeZoneID: newYork
        ).calendarDays(range: fallRange, currency: "USD")
        #expect(fall.days.count == 1)
        #expect(fall.days[0].dayKey == "2026-11-01")
        #expect(fall.days[0].range == fallRange)
        #expect(fall.days[0].range.duration == 90_000)
        #expect(fall.days[0].grossExpenseMinor == 700)
        #expect(fall.days[0].netExpenseMinor == 700)
        #expect(fall.days[0].netIncomeMinor == 100)
        #expect(fall.days[0].balanceMinor == -600)
        #expect(fall.days[0].transactionCount == 2)
        #expect(fall.overview.netExpenseMinor == 700)
        #expect(fall.overview.balanceMinor == -600)
    }

    @Test("报表时区决定本地日：Asia/Shanghai 的 3/1 00:15 属于 3/1（UTC 仍是 2/28）；首尾日按区间裁剪")
    func reportingTimeZoneLocalDaysAndClipping() throws {
        let shanghai = "Asia/Shanghai"
        let a = makeAccount("人民币卡", currency: cny, initial: 100_000, opening: local(2026, 2, 1, in: shanghai))
        let food = makeCategory("餐饮")
        let salary = makeCategory("工资", direction: .income)

        let lateFeb = makeExpense(1_000, account: a, allocations: [(food, 1_000)], at: local(2026, 2, 28, 23, 30, in: shanghai))
        let earlyMar = makeExpense(2_000, account: a, allocations: [(food, 2_000)], at: local(2026, 3, 1, 0, 15, in: shanghai))
        let lateMar = makeIncome(3_000, account: a, category: salary, at: local(2026, 3, 1, 23, 45, in: shanghai))
        let nextDay = makeExpense(4_000, account: a, allocations: [(food, 4_000)], at: local(2026, 3, 2, 0, 10, in: shanghai))
        let engine = makeEngine(
            transactions: [lateFeb, earlyMar, lateMar, nextDay],
            accounts: [a],
            categories: [food, salary],
            timeZoneID: shanghai
        )
        let range = DateRange(
            start: local(2026, 3, 1, in: shanghai),
            end: local(2026, 3, 2, in: shanghai)
        )
        // 报表时区本地 3/1 00:00 = UTC 2/28 16:00
        #expect(range.start == utc(2026, 2, 28, 16, 0))

        let report = try engine.calendarDays(range: range, currency: cny)
        #expect(report.days.count == 1)
        #expect(report.days[0].dayKey == "2026-03-01")
        #expect(report.days[0].date == local(2026, 3, 1, in: shanghai))
        #expect(report.days[0].range == range)
        #expect(report.days[0].grossExpenseMinor == 2_000) // 仅 3/1 00:15 的支出
        #expect(report.days[0].netExpenseMinor == 2_000)
        #expect(report.days[0].netIncomeMinor == 3_000)
        #expect(report.days[0].balanceMinor == 1_000)
        #expect(report.days[0].transactionCount == 2)
        #expect(report.overview.grossExpenseMinor == 2_000)
        #expect(report.overview.grossIncomeMinor == 3_000)

        // 首尾日裁剪：区间从本地 3/1 12:00 到 3/2 12:00 → 2 天，首日 date 仍为本地零点、range 已裁剪
        let partialRange = DateRange(
            start: local(2026, 3, 1, 12, 0, in: shanghai),
            end: local(2026, 3, 2, 12, 0, in: shanghai)
        )
        let partial = try engine.calendarDays(range: partialRange, currency: cny)
        #expect(partial.days.count == 2)
        #expect(partial.days[0].date == local(2026, 3, 1, in: shanghai))
        #expect(partial.days[0].dayKey == "2026-03-01")
        #expect(partial.days[0].range == DateRange(start: local(2026, 3, 1, 12, 0, in: shanghai), end: local(2026, 3, 2, in: shanghai)))
        #expect(partial.days[1].date == local(2026, 3, 2, in: shanghai))
        #expect(partial.days[1].dayKey == "2026-03-02")
        #expect(partial.days[1].range == DateRange(start: local(2026, 3, 2, in: shanghai), end: local(2026, 3, 2, 12, 0, in: shanghai)))
        #expect(partial.days[0].grossExpenseMinor == 0) // 3/1 00:15 的支出在区间外；3/1 23:45 的收入在裁剪后的首日内
        #expect(partial.days[0].netIncomeMinor == 3_000)
        #expect(partial.days[1].grossExpenseMinor == 4_000) // 3/2 00:10
        #expect(partial.overview.grossExpenseMinor == 4_000) // 3/1 00:15 的支出在区间外
        #expect(partial.overview.grossIncomeMinor == 3_000)

        // 空区间 / 非法区间
        let emptyRange = DateRange(start: local(2026, 3, 5, in: shanghai), end: local(2026, 3, 5, in: shanghai))
        let empty = try engine.calendarDays(range: emptyRange, currency: cny)
        #expect(empty.days.isEmpty)
        #expect(empty.overview == CashFlowOverview.zero(currencyCode: cny, range: emptyRange))
        #expect(throws: StatisticsError.invalidRange) {
            _ = try engine.calendarDays(
                range: DateRange(start: local(2026, 3, 2, in: shanghai), end: local(2026, 3, 1, in: shanghai)),
                currency: cny
            )
        }
        #expect(throws: StatisticsError.invalidCurrency("BTC")) {
            _ = try engine.calendarDays(range: range, currency: "BTC")
        }
    }
}

// MARK: - 8. 同期对比

@Suite("Statistics 同期对比")
struct StatisticsPeriodComparisonTests {
    @Test("月对比·完整周期：当前月 vs 上月，返回实际区间、双方概览与七项变化率")
    func fullMonthComparison() throws {
        let a = makeAccount("银行卡", initial: 1_000_000, opening: utc(2026, 1, 1))
        let food = makeCategory("餐饮")
        let salary = makeCategory("工资", direction: .income)
        let transactions = [
            makeExpense(77_777, account: a, allocations: [(food, 77_777)], at: utc(2026, 1, 31, 23, 59)), // 1 月：区间外
            makeIncome(10_000, account: a, category: salary, at: utc(2026, 2, 5)),
            makeExpense(6_000, account: a, allocations: [(food, 6_000)], at: utc(2026, 2, 10)),
            makeIncome(15_000, account: a, category: salary, at: utc(2026, 3, 3)),
            makeExpense(9_000, account: a, allocations: [(food, 9_000)], at: utc(2026, 3, 8)),
            makeIncome(1_000, account: a, category: salary, at: utc(2026, 3, 31, 23, 59, 59)), // 完整 3 月包含
            makeIncome(99_999, account: a, category: salary, at: utc(2026, 4, 1, 0, 0, 0))     // 4 月：区间外
        ]
        let engine = makeEngine(transactions: transactions, accounts: [a], categories: [food, salary])
        let now = utc(2026, 3, 20, 12, 0)
        let comparison = try engine.periodComparison(kind: .month, progress: .full, currency: cny, now: now)

        #expect(comparison.kind == .month)
        #expect(comparison.progress == .full)
        #expect(comparison.currencyCode == cny)
        #expect(comparison.now == now)
        #expect(comparison.currentRange == DateRange(start: utc(2026, 3, 1), end: utc(2026, 4, 1)))
        #expect(comparison.previousRange == DateRange(start: utc(2026, 2, 1), end: utc(2026, 3, 1)))
        #expect(comparison.currentRange.isValid)
        #expect(comparison.previousRange.isValid)

        let current = try engine.overview(range: comparison.currentRange, currency: cny)
        let previous = try engine.overview(range: comparison.previousRange, currency: cny)
        #expect(comparison.current == current)
        #expect(comparison.previous == previous)
        #expect(comparison.current.grossIncomeMinor == 16_000)
        #expect(comparison.current.netIncomeMinor == 16_000)
        #expect(comparison.current.grossExpenseMinor == 9_000)
        #expect(comparison.current.netExpenseMinor == 9_000)
        #expect(comparison.current.balanceMinor == 7_000)
        #expect(comparison.current.transactionCount == 3)
        #expect(comparison.previous.grossIncomeMinor == 10_000)
        #expect(comparison.previous.netIncomeMinor == 10_000)
        #expect(comparison.previous.grossExpenseMinor == 6_000)
        #expect(comparison.previous.netExpenseMinor == 6_000)
        #expect(comparison.previous.balanceMinor == 4_000)
        #expect(comparison.previous.transactionCount == 2)

        let metrics = comparison.metrics
        // 收入 +60%
        #expect(metrics.grossIncome.currentMinor == 16_000)
        #expect(metrics.grossIncome.previousMinor == 10_000)
        #expect(metrics.grossIncome.changeMinor == 6_000)
        #expect(metrics.grossIncome.changeRate == Decimal(6_000) / Decimal(10_000))
        #expect(metrics.grossIncome.isApplicable)
        #expect(!metrics.grossIncome.isNotApplicable)
        #expect(metrics.grossIncome.rateText == "+60.0%")
        #expect(metrics.netIncome.changeRate == Decimal(6_000) / Decimal(10_000))
        // 支出 +50%
        #expect(metrics.grossExpense.changeMinor == 3_000)
        #expect(metrics.grossExpense.changeRate == Decimal(1) / Decimal(2))
        #expect(metrics.grossExpense.rateText == "+50.0%")
        #expect(metrics.netExpense.changeRate == Decimal(1) / Decimal(2))
        // 结余 +75%
        #expect(metrics.balance.currentMinor == 7_000)
        #expect(metrics.balance.previousMinor == 4_000)
        #expect(metrics.balance.changeMinor == 3_000)
        #expect(metrics.balance.changeRate == Decimal(3) / Decimal(4))
        #expect(metrics.balance.rateText == "+75.0%")
        // 双方都为 0：上期为 0 → nil（不适用），不除零
        #expect(metrics.incomeReversal.currentMinor == 0)
        #expect(metrics.incomeReversal.previousMinor == 0)
        #expect(metrics.incomeReversal.changeMinor == 0)
        #expect(metrics.incomeReversal.changeRate == nil)
        #expect(metrics.incomeReversal.isNotApplicable)
        #expect(metrics.incomeReversal.rateText == "不适用")
        #expect(metrics.refund.previousMinor == 0)
        #expect(metrics.refund.changeRate == nil)
        #expect(metrics.refund.rateText == "不适用")
    }

    @Test("月对比·截至相同进度：3/31 14:30 → 上期截至 2/28 14:30（月末夹取 + 本地时分对齐）")
    func sameProgressMonthAlignsTimeAndClampsToMonthEnd() throws {
        let a = makeAccount("银行卡", initial: 1_000_000, opening: utc(2026, 1, 1))
        let food = makeCategory("餐饮")
        let salary = makeCategory("工资", direction: .income)
        let transactions = [
            // 2 月（上期）
            makeIncome(500, account: a, category: salary, at: utc(2026, 2, 1)),             // 上期起点：含
            makeIncome(8_000, account: a, category: salary, at: utc(2026, 2, 10)),
            makeExpense(3_000, account: a, allocations: [(food, 3_000)], at: utc(2026, 2, 25)),
            makeExpense(1_000, account: a, allocations: [(food, 1_000)], at: utc(2026, 2, 28, 10, 0)),
            makeExpense(500, account: a, allocations: [(food, 500)], at: utc(2026, 2, 28, 14, 30)), // == 上期对齐终点：不含
            makeExpense(700, account: a, allocations: [(food, 700)], at: utc(2026, 2, 28, 15, 0)),  // 晚于对齐终点：不含
            // 3 月（本期）
            makeIncome(1_000, account: a, category: salary, at: utc(2026, 3, 1)), // 本期起点：含
            makeIncome(10_000, account: a, category: salary, at: utc(2026, 3, 5)),
            makeExpense(4_000, account: a, allocations: [(food, 4_000)], at: utc(2026, 3, 20)),
            makeExpense(1_000, account: a, allocations: [(food, 1_000)], at: utc(2026, 3, 31, 10, 0)),
            makeExpense(500, account: a, allocations: [(food, 500)], at: utc(2026, 3, 31, 14, 30)), // == now：不含
            makeExpense(700, account: a, allocations: [(food, 700)], at: utc(2026, 3, 31, 15, 0))   // 晚于 now：不含
        ]
        let engine = makeEngine(transactions: transactions, accounts: [a], categories: [food, salary])
        let now = utc(2026, 3, 31, 14, 30)
        let comparison = try engine.periodComparison(kind: .month, progress: .sameProgress, currency: cny, now: now)

        // 实际区间：本期 [3/1 00:00, now)；上期 [2/1 00:00, 2/28 14:30)（2 月无 31 日 → 取月末同日钟面时间）
        #expect(comparison.currentRange == DateRange(start: utc(2026, 3, 1), end: utc(2026, 3, 31, 14, 30)))
        #expect(comparison.previousRange == DateRange(start: utc(2026, 2, 1), end: utc(2026, 2, 28, 14, 30)))
        #expect(comparison.previousRange.end < utc(2026, 2, 28, 15, 0))
        #expect(comparison.currentRange.end == now)

        #expect(comparison.current.grossIncomeMinor == 11_000) // 500 是上期；1000 + 10000
        #expect(comparison.current.grossExpenseMinor == 5_000)
        #expect(comparison.current.netExpenseMinor == 5_000)
        #expect(comparison.current.netIncomeMinor == 11_000)
        #expect(comparison.current.balanceMinor == 6_000)
        #expect(comparison.current.transactionCount == 4) // 3/1、3/5、3/20、3/31 10:00
        #expect(comparison.current.incomeAllocationCount == 2)
        #expect(comparison.current.expenseAllocationCount == 2)

        #expect(comparison.previous.grossIncomeMinor == 8_500) // 500 + 8000
        #expect(comparison.previous.grossExpenseMinor == 4_000) // 3000 + 1000
        #expect(comparison.previous.netExpenseMinor == 4_000)
        #expect(comparison.previous.netIncomeMinor == 8_500)
        #expect(comparison.previous.balanceMinor == 4_500)
        #expect(comparison.previous.transactionCount == 4)
        #expect(comparison.previous.incomeAllocationCount == 2)
        #expect(comparison.previous.expenseAllocationCount == 2)

        let metrics = comparison.metrics
        #expect(metrics.grossIncome.changeMinor == 2_500)
        #expect(metrics.grossIncome.changeRate == Decimal(2_500) / Decimal(8_500))
        #expect(metrics.netIncome.changeRate == Decimal(2_500) / Decimal(8_500))
        #expect(metrics.grossExpense.changeMinor == 1_000)
        #expect(metrics.grossExpense.changeRate == Decimal(1) / Decimal(4))
        #expect(metrics.grossExpense.rateText == "+25.0%")
        #expect(metrics.netExpense.changeRate == Decimal(1) / Decimal(4))
        #expect(metrics.balance.changeMinor == 1_500)
        #expect(metrics.balance.changeRate == Decimal(1_500) / Decimal(4_500))
        #expect(metrics.balance.rateText == "+33.3%")
        #expect(metrics.refund.changeRate == nil)
        #expect(metrics.incomeReversal.changeRate == nil)
    }

    @Test("月对比·闰年：2024-03-31 09:15:30 的上期对齐到 2024-02-29 09:15:30，且按本地时分秒排他")
    func sameProgressMonthLeapYearClamp() throws {
        let a = makeAccount("银行卡", initial: 1_000_000, opening: utc(2024, 1, 1))
        let food = makeCategory("餐饮")
        let transactions = [
            makeExpense(100, account: a, allocations: [(food, 100)], at: utc(2024, 2, 29, 9, 15, 29)), // 含
            makeExpense(200, account: a, allocations: [(food, 200)], at: utc(2024, 2, 29, 9, 15, 30))  // == 对齐终点：不含
        ]
        let engine = makeEngine(transactions: transactions, accounts: [a], categories: [food])
        let now = utc(2024, 3, 31, 9, 15, 30)
        let comparison = try engine.periodComparison(kind: .month, progress: .sameProgress, currency: cny, now: now)

        #expect(comparison.currentRange == DateRange(start: utc(2024, 3, 1), end: utc(2024, 3, 31, 9, 15, 30)))
        #expect(comparison.previousRange == DateRange(start: utc(2024, 2, 1), end: utc(2024, 2, 29, 9, 15, 30)))
        #expect(comparison.current.grossExpenseMinor == 0)
        #expect(comparison.previous.grossExpenseMinor == 100)
        #expect(comparison.previous.netExpenseMinor == 100)
        #expect(comparison.previous.transactionCount == 1)
        let metrics = comparison.metrics
        // 上期有 100，本期 0：−100%
        #expect(metrics.netExpense.changeMinor == -100)
        #expect(metrics.netExpense.changeRate == Decimal(-1))
        #expect(metrics.netExpense.rateText == "-100.0%")
        #expect(metrics.grossExpense.rateText == "-100.0%")
        // 上期收入为 0 → 不适用；结余上期 −100、本期 0 → +100%
        #expect(metrics.grossIncome.changeRate == nil)
        #expect(metrics.grossIncome.rateText == "不适用")
        #expect(metrics.balance.previousMinor == -100)
        #expect(metrics.balance.currentMinor == 0)
        #expect(metrics.balance.changeRate == Decimal(1))
        #expect(metrics.balance.rateText == "+100.0%")
    }

    @Test("年对比·截至相同进度：2024-02-29 12:00 → 上期对齐到 2023-02-28 12:00（闰日夹取）")
    func sameProgressYearLeapDayClamp() throws {
        let a = makeAccount("银行卡", initial: 1_000_000, opening: utc(2023, 1, 1))
        let food = makeCategory("餐饮")
        let salary = makeCategory("工资", direction: .income)
        let transactions = [
            makeIncome(8_000, account: a, category: salary, at: utc(2023, 1, 15)),
            makeExpense(500, account: a, allocations: [(food, 500)], at: utc(2023, 2, 28, 11, 0)),  // 含
            makeExpense(700, account: a, allocations: [(food, 700)], at: utc(2023, 2, 28, 12, 0)),  // == 对齐终点：不含
            makeIncome(9_000, account: a, category: salary, at: utc(2023, 3, 1)),                   // 晚于对齐终点：不含
            makeIncome(10_000, account: a, category: salary, at: utc(2024, 1, 15)),
            makeExpense(1_000, account: a, allocations: [(food, 1_000)], at: utc(2024, 2, 29, 11, 0)), // 含
            makeExpense(500, account: a, allocations: [(food, 500)], at: utc(2024, 2, 29, 12, 0))      // == now：不含
        ]
        let engine = makeEngine(transactions: transactions, accounts: [a], categories: [food, salary])
        let now = utc(2024, 2, 29, 12, 0)
        let comparison = try engine.periodComparison(kind: .year, progress: .sameProgress, currency: cny, now: now)

        #expect(comparison.kind == .year)
        #expect(comparison.progress == .sameProgress)
        #expect(comparison.currentRange == DateRange(start: utc(2024, 1, 1), end: utc(2024, 2, 29, 12, 0)))
        // 2024 是闰年，2023 不是：2/29 夹取到 2/28 同一钟面时间
        #expect(comparison.previousRange == DateRange(start: utc(2023, 1, 1), end: utc(2023, 2, 28, 12, 0)))

        #expect(comparison.current.grossIncomeMinor == 10_000)
        #expect(comparison.current.grossExpenseMinor == 1_000)
        #expect(comparison.current.netExpenseMinor == 1_000)
        #expect(comparison.current.netIncomeMinor == 10_000)
        #expect(comparison.current.balanceMinor == 9_000)
        #expect(comparison.current.transactionCount == 2)

        #expect(comparison.previous.grossIncomeMinor == 8_000)
        #expect(comparison.previous.grossExpenseMinor == 500)
        #expect(comparison.previous.netExpenseMinor == 500)
        #expect(comparison.previous.netIncomeMinor == 8_000)
        #expect(comparison.previous.balanceMinor == 7_500)
        #expect(comparison.previous.transactionCount == 2)

        let metrics = comparison.metrics
        #expect(metrics.grossIncome.changeMinor == 2_000)
        #expect(metrics.grossIncome.changeRate == Decimal(2_000) / Decimal(8_000))
        #expect(metrics.grossIncome.rateText == "+25.0%")
        #expect(metrics.netIncome.changeRate == Decimal(1) / Decimal(4))
        #expect(metrics.grossExpense.changeMinor == 500)
        #expect(metrics.grossExpense.changeRate == Decimal(1))
        #expect(metrics.grossExpense.rateText == "+100.0%")
        #expect(metrics.netExpense.changeRate == Decimal(1))
        #expect(metrics.balance.changeMinor == 1_500)
        #expect(metrics.balance.changeRate == Decimal(1_500) / Decimal(7_500))
        #expect(metrics.balance.rateText == "+20.0%")
        #expect(metrics.refund.changeRate == nil)
        #expect(metrics.incomeReversal.changeRate == nil)
    }

    @Test("年对比·完整周期：当前年 vs 上一年；上期为 0 的指标 rate 为 nil，变化为 0 时 rate 为 0")
    func fullYearAndRateApplicability() throws {
        let a = makeAccount("银行卡", initial: 1_000_000, opening: utc(2025, 1, 1))
        let food = makeCategory("餐饮")
        let salary = makeCategory("工资", direction: .income)
        let transactions = [
            makeIncome(12_000, account: a, category: salary, at: utc(2025, 1, 10)),
            makeIncome(12_000, account: a, category: salary, at: utc(2026, 1, 10)),
            makeExpense(3_000, account: a, allocations: [(food, 3_000)], at: utc(2026, 2, 10))
        ]
        let engine = makeEngine(transactions: transactions, accounts: [a], categories: [food, salary])
        let now = utc(2026, 6, 15)
        let comparison = try engine.periodComparison(kind: .year, progress: .full, currency: cny, now: now)

        #expect(comparison.currentRange == DateRange(start: utc(2026, 1, 1), end: utc(2027, 1, 1)))
        #expect(comparison.previousRange == DateRange(start: utc(2025, 1, 1), end: utc(2026, 1, 1)))
        #expect(comparison.current.grossIncomeMinor == 12_000)
        #expect(comparison.current.netIncomeMinor == 12_000)
        #expect(comparison.current.grossExpenseMinor == 3_000)
        #expect(comparison.current.netExpenseMinor == 3_000)
        #expect(comparison.current.balanceMinor == 9_000)
        #expect(comparison.previous.grossIncomeMinor == 12_000)
        #expect(comparison.previous.grossExpenseMinor == 0)
        #expect(comparison.previous.netExpenseMinor == 0)
        #expect(comparison.previous.balanceMinor == 12_000)
        #expect(comparison.current.transactionCount == 2)
        #expect(comparison.previous.transactionCount == 1)

        let metrics = comparison.metrics
        // 收入与上期持平：上期非 0、变化 0 → 变化率 0，适用
        #expect(metrics.grossIncome.changeMinor == 0)
        #expect(metrics.grossIncome.changeRate == 0)
        #expect(metrics.grossIncome.isApplicable)
        #expect(metrics.grossIncome.rateText == "0.0%")
        #expect(metrics.netIncome.changeRate == 0)
        #expect(metrics.netIncome.rateText == "0.0%")
        // 上期支出为 0、本期 3000 → 不适用（nil），不能给 ∞
        #expect(metrics.grossExpense.currentMinor == 3_000)
        #expect(metrics.grossExpense.previousMinor == 0)
        #expect(metrics.grossExpense.changeMinor == 3_000)
        #expect(metrics.grossExpense.changeRate == nil)
        #expect(metrics.grossExpense.isNotApplicable)
        #expect(metrics.grossExpense.rateText == "不适用")
        #expect(metrics.netExpense.changeRate == nil)
        #expect(metrics.netExpense.rateText == "不适用")
        #expect(metrics.refund.changeRate == nil)
        #expect(metrics.refund.rateText == "不适用")
        #expect(metrics.incomeReversal.changeRate == nil)
        // 结余 12000 → 9000：−25%
        #expect(metrics.balance.changeMinor == -3_000)
        #expect(metrics.balance.changeRate == Decimal(-1) / Decimal(4))
        #expect(metrics.balance.rateText == "-25.0%")
    }

    @Test("前期完全无数据：七项指标全部“不适用”；当前也为 0 时同样不除零")
    func previousZeroAllMetricsNotApplicable() throws {
        let a = makeAccount("银行卡", initial: 1_000_000, opening: utc(2026, 1, 1))
        let salary = makeCategory("工资", direction: .income)
        let engine = makeEngine(
            transactions: [makeIncome(5_000, account: a, category: salary, at: utc(2026, 4, 5))],
            accounts: [a],
            categories: [salary]
        )
        let now = utc(2026, 4, 10, 12, 0)
        let comparison = try engine.periodComparison(kind: .month, progress: .sameProgress, currency: cny, now: now)

        #expect(comparison.currentRange == DateRange(start: utc(2026, 4, 1), end: utc(2026, 4, 10, 12, 0)))
        #expect(comparison.previousRange == DateRange(start: utc(2026, 3, 1), end: utc(2026, 3, 10, 12, 0)))
        #expect(comparison.current.grossIncomeMinor == 5_000)
        #expect(comparison.current.netIncomeMinor == 5_000)
        #expect(comparison.current.balanceMinor == 5_000)
        #expect(comparison.previous == CashFlowOverview.zero(currencyCode: cny, range: comparison.previousRange))
        #expect(comparison.previous.transactionCount == 0)

        let metrics = comparison.metrics
        let allMetrics = [
            metrics.grossIncome, metrics.incomeReversal, metrics.netIncome,
            metrics.grossExpense, metrics.refund, metrics.netExpense, metrics.balance
        ]
        for metric in allMetrics {
            #expect(metric.previousMinor == 0)
            #expect(metric.changeRate == nil)
            #expect(metric.isNotApplicable)
            #expect(!metric.isApplicable)
            #expect(metric.rateText == "不适用")
        }
        // 本期有收入、上期 0 → 变化率仍不适用；changeMinor 如实给出（5000）
        #expect(metrics.grossIncome.currentMinor == 5_000)
        #expect(metrics.grossIncome.changeMinor == 5_000)
        #expect(metrics.grossExpense.currentMinor == 0)
        #expect(metrics.grossExpense.changeMinor == 0)

        // 本期也为 0：不除零、不崩溃，全部不适用
        let emptyEngine = makeEngine(transactions: [], accounts: [a], categories: [salary])
        let shouldBeEmpty = try emptyEngine.periodComparison(kind: .month, progress: .sameProgress, currency: cny, now: now)
        #expect(shouldBeEmpty.current == CashFlowOverview.zero(currencyCode: cny, range: shouldBeEmpty.currentRange))
        #expect(shouldBeEmpty.previous == CashFlowOverview.zero(currencyCode: cny, range: shouldBeEmpty.previousRange))
        #expect(shouldBeEmpty.metrics.grossIncome.changeRate == nil)
        #expect(shouldBeEmpty.metrics.grossIncome.rateText == "不适用")
        #expect(shouldBeEmpty.metrics.balance.changeRate == nil)
        #expect(shouldBeEmpty.metrics.balance.rateText == "不适用")
    }

    @Test("同期对比使用报表时区：Asia/Shanghai 的 3/1 00:30 属于 3 月，完整周期与相同进度区间按本地钟面计算")
    func monthComparisonUsesReportingTimeZone() throws {
        let shanghai = "Asia/Shanghai"
        let a = makeAccount("人民币卡", currency: cny, initial: 1_000_000, opening: local(2026, 1, 1, in: shanghai))
        let food = makeCategory("餐饮")
        let transactions = [
            makeExpense(300, account: a, allocations: [(food, 300)], at: local(2026, 2, 1, 0, 15, in: shanghai)),
            makeExpense(1_000, account: a, allocations: [(food, 1_000)], at: local(2026, 2, 28, 23, 30, in: shanghai)),
            makeExpense(200, account: a, allocations: [(food, 200)], at: local(2026, 3, 1, 0, 15, in: shanghai)),
            makeExpense(50, account: a, allocations: [(food, 50)], at: local(2026, 3, 1, 0, 45, in: shanghai))
        ]
        let engine = makeEngine(transactions: transactions, accounts: [a], categories: [food], timeZoneID: shanghai)
        let now = local(2026, 3, 1, 0, 30, in: shanghai)
        // now 在 UTC 仍是 2/28 16:30；报表时区决定它属于 3 月
        #expect(now == utc(2026, 2, 28, 16, 30))

        // 完整周期
        let full = try engine.periodComparison(kind: .month, progress: .full, currency: cny, now: now)
        #expect(full.currentRange == DateRange(
            start: local(2026, 3, 1, in: shanghai),
            end: local(2026, 4, 1, in: shanghai)
        ))
        #expect(full.previousRange == DateRange(
            start: local(2026, 2, 1, in: shanghai),
            end: local(2026, 3, 1, in: shanghai)
        ))
        #expect(full.currentRange.start == utc(2026, 2, 28, 16, 0))
        #expect(full.current.grossExpenseMinor == 250) // 00:15 的 200 + 00:45 的 50
        #expect(full.previous.grossExpenseMinor == 1_300) // 2/1 300 + 2/28 1000
        #expect(full.current.balanceMinor == -250)
        #expect(full.previous.balanceMinor == -1_300)
        let fullMetrics = full.metrics
        #expect(fullMetrics.netExpense.changeMinor == -1_050)
        #expect(fullMetrics.netExpense.changeRate == Decimal(-1_050) / Decimal(1_300))
        #expect(fullMetrics.netExpense.rateText == "-80.8%")
        #expect(fullMetrics.grossIncome.changeRate == nil)

        // 相同进度：本期 [3/1 00:00, 3/1 00:30)，上期 [2/1 00:00, 2/1 00:30)
        let same = try engine.periodComparison(kind: .month, progress: .sameProgress, currency: cny, now: now)
        #expect(same.currentRange == DateRange(
            start: local(2026, 3, 1, 0, 0, in: shanghai),
            end: local(2026, 3, 1, 0, 30, in: shanghai)
        ))
        #expect(same.previousRange == DateRange(
            start: local(2026, 2, 1, 0, 0, in: shanghai),
            end: local(2026, 2, 1, 0, 30, in: shanghai)
        ))
        // 上期终点 = 上海 2/1 00:30 = UTC 1/31 16:30
        #expect(same.previousRange.end == utc(2026, 1, 31, 16, 30))
        #expect(same.current.grossExpenseMinor == 200) // 3/1 00:15；00:45 晚于 now
        #expect(same.current.transactionCount == 1)
        #expect(same.previous.grossExpenseMinor == 300) // 2/1 00:15；2/28 在窗口外
        #expect(same.previous.transactionCount == 1)
        #expect(same.metrics.netExpense.changeMinor == -100)
        #expect(same.metrics.netExpense.changeRate == Decimal(-100) / Decimal(300))
        #expect(same.metrics.netExpense.rateText == "-33.3%")
    }

    @Test("now 恰为周期起点：sameProgress 双方都是合法空区间，零概览且不抛错")
    func exactPeriodStartYieldsEmptyRanges() throws {
        let engine = makeEngine(transactions: [])
        let now = utc(2026, 3, 1)
        let comparison = try engine.periodComparison(kind: .month, progress: .sameProgress, currency: cny, now: now)

        #expect(comparison.currentRange == DateRange(start: utc(2026, 3, 1), end: utc(2026, 3, 1)))
        #expect(comparison.previousRange == DateRange(start: utc(2026, 2, 1), end: utc(2026, 2, 1)))
        #expect(!comparison.currentRange.isValid)
        #expect(!comparison.previousRange.isValid)
        #expect(comparison.current == CashFlowOverview.zero(currencyCode: cny, range: comparison.currentRange))
        #expect(comparison.previous == CashFlowOverview.zero(currencyCode: cny, range: comparison.previousRange))
        #expect(comparison.metrics.balance.changeRate == nil)
        #expect(comparison.metrics.balance.rateText == "不适用")
        #expect(comparison.metrics.grossIncome.changeRate == nil)
        #expect(comparison.metrics.netExpense.changeRate == nil)

        // 完整周期不受 now 恰为起点影响
        let full = try engine.periodComparison(kind: .month, progress: .full, currency: cny, now: now)
        #expect(full.currentRange == DateRange(start: utc(2026, 3, 1), end: utc(2026, 4, 1)))
        #expect(full.previousRange == DateRange(start: utc(2026, 2, 1), end: utc(2026, 3, 1)))
        #expect(full.currentRange.isValid)

        // 非法币种 / 非法区间路径：periodComparison 只接受明确币种
        #expect(throws: StatisticsError.invalidCurrency("BTC")) {
            _ = try engine.periodComparison(kind: .month, progress: .full, currency: "BTC", now: now)
        }
    }
}

// MARK: - 9. 历史修改后的重算（T20）

@Suite("Statistics 历史重算")
struct StatisticsHistoricalRecomputeTests {
    @Test("T20 删除上月支出后：分类/收支趋势/同期对比/标签/商家/账户/资产趋势全部按事实重算，无缓存残留")
    func deletingHistoricalExpenseRecomputesAllDerivedStatistics() throws {
        let a = makeAccount("银行卡", initial: 100_000, opening: utc(2026, 1, 1))
        let food = makeCategory("餐饮")
        let salary = makeCategory("工资", direction: .income)
        let tag = makeTag("日常")
        let merchant = makeCounterparty("超市")

        let janIncome = makeIncome(10_000, account: a, category: salary, at: utc(2026, 1, 5))
        let janExpenseKeep = makeExpense(6_000, account: a, allocations: [(food, 6_000)], at: utc(2026, 1, 8), tags: [tag], counterparty: merchant)
        let janExpenseDelete = makeExpense(2_000, account: a, allocations: [(food, 2_000)], at: utc(2026, 1, 12), tags: [tag], counterparty: merchant)
        let febIncome = makeIncome(12_000, account: a, category: salary, at: utc(2026, 2, 5))
        let febExpense = makeExpense(3_000, account: a, allocations: [(food, 3_000)], at: utc(2026, 2, 8), tags: [tag], counterparty: merchant)
        let allTransactions = [janIncome, janExpenseKeep, janExpenseDelete, febIncome, febExpense]

        let before = makeEngine(
            transactions: allTransactions,
            accounts: [a],
            categories: [food, salary],
            tags: [tag],
            counterparties: [merchant]
        )
        // 删除 = 同一 logicalID 的 tombstone revision（引擎按 deletedAt 排除）；也可直接移除该聚合，结果相同
        let tombstone = makeExpense(
            2_000,
            account: a,
            allocations: [(food, 2_000)],
            at: utc(2026, 1, 12),
            tags: [tag],
            counterparty: merchant,
            id: janExpenseDelete.logicalID,
            deletedAt: utc(2026, 2, 15)
        )
        let after = makeEngine(
            transactions: [janIncome, janExpenseKeep, tombstone, febIncome, febExpense],
            accounts: [a],
            categories: [food, salary],
            tags: [tag],
            counterparties: [merchant]
        )
        let afterRemoved = makeEngine(
            transactions: [janIncome, janExpenseKeep, febIncome, febExpense],
            accounts: [a],
            categories: [food, salary],
            tags: [tag],
            counterparties: [merchant]
        )
        let january = DateRange(start: utc(2026, 1, 1), end: utc(2026, 2, 1))
        let quarter = DateRange(start: utc(2026, 1, 1), end: utc(2026, 4, 1))

        // 1) 收支概览：1 月净支出 8000 → 6000
        let janBefore = try before.overview(range: january, currency: cny)
        let janAfter = try after.overview(range: january, currency: cny)
        #expect(janBefore.grossExpenseMinor == 8_000)
        #expect(janBefore.netExpenseMinor == 8_000)
        #expect(janBefore.balanceMinor == 2_000)
        #expect(janBefore.transactionCount == 3)
        #expect(janAfter.grossExpenseMinor == 6_000)
        #expect(janAfter.netExpenseMinor == 6_000)
        #expect(janAfter.balanceMinor == 4_000)
        #expect(janAfter.transactionCount == 2)
        // tombstone 与直接移除结果一致；原 engine 是不可变快照，仍保留旧口径
        #expect(try afterRemoved.overview(range: january, currency: cny) == janAfter)
        #expect(try before.overview(range: january, currency: cny) == janBefore)

        // 2) 分类：餐饮 8000 → 6000
        let categoryBefore = try before.categoryBreakdown(range: january, currency: cny, direction: .expense)
        let categoryAfter = try after.categoryBreakdown(range: january, currency: cny, direction: .expense)
        #expect(categoryBefore.rows.first?.netMinor == 8_000)
        #expect(categoryAfter.rows.first?.netMinor == 6_000)
        #expect(categoryAfter.rows.first?.share == 1)
        #expect(categoryAfter.totalNetMinor == janAfter.netExpenseMinor)

        // 3) 收支趋势（月桶）：1 月桶与全区间合计都重算
        let trendBefore = try before.cashFlowTrend(range: quarter, currency: cny, unit: .month)
        let trendAfter = try after.cashFlowTrend(range: quarter, currency: cny, unit: .month)
        #expect(trendBefore.buckets.count == 3)
        #expect(trendBefore.buckets[0].netExpenseMinor == 8_000)
        #expect(trendBefore.overview.netExpenseMinor == 11_000)
        #expect(trendAfter.buckets[0].netExpenseMinor == 6_000)
        #expect(trendAfter.buckets[1].netExpenseMinor == 3_000) // 2 月不变
        #expect(trendAfter.overview.netExpenseMinor == 9_000)
        #expect(trendAfter.overview.balanceMinor == 13_000) // 收入 22000 − 净支出 9000

        // 4) 同期对比（2 月 vs 1 月，完整周期）：上期净支出 8000 → 6000，变化率随之改变
        let now = utc(2026, 2, 20, 12, 0)
        let comparisonBefore = try before.periodComparison(kind: .month, progress: .full, currency: cny, now: now)
        let comparisonAfter = try after.periodComparison(kind: .month, progress: .full, currency: cny, now: now)
        #expect(comparisonBefore.previous.netExpenseMinor == 8_000)
        #expect(comparisonAfter.previous.netExpenseMinor == 6_000)
        #expect(comparisonBefore.current.netExpenseMinor == 3_000)
        #expect(comparisonAfter.current.netExpenseMinor == 3_000)
        #expect(comparisonBefore.metrics.netExpense.changeMinor == -5_000)
        #expect(comparisonAfter.metrics.netExpense.changeMinor == -3_000)
        #expect(comparisonBefore.metrics.netExpense.changeRate == Decimal(-5_000) / Decimal(8_000))
        #expect(comparisonAfter.metrics.netExpense.changeRate == Decimal(-3_000) / Decimal(6_000))
        #expect(comparisonBefore.metrics.grossExpense.previousMinor == 8_000)
        #expect(comparisonAfter.metrics.grossExpense.previousMinor == 6_000)

        // 5) 标签/商家（1 月）：净支出 8000 → 6000，交易数 3 → 2
        let tagBefore = try before.tagStatistics(range: january, currency: cny)
        let tagAfter = try after.tagStatistics(range: january, currency: cny)
        #expect(tagBefore.tags.first?.netExpenseMinor == 8_000)
        #expect(tagAfter.tags.first?.netExpenseMinor == 6_000)
        #expect(tagBefore.tags.first?.allTransactionCount == 2) // 1 月仅两笔超市支出带标签
        #expect(tagAfter.tags.first?.allTransactionCount == 1)
        #expect(tagAfter.overview.netExpenseMinor == janAfter.netExpenseMinor)

        let merchantBefore = try before.merchantStatistics(range: january, currency: cny)
        let merchantAfter = try after.merchantStatistics(range: january, currency: cny)
        #expect(merchantBefore.merchants.first?.netExpenseMinor == 8_000)
        #expect(merchantAfter.merchants.first?.netExpenseMinor == 6_000)
        #expect(merchantBefore.merchants.first?.allTransactionCount == 2)
        #expect(merchantAfter.merchants.first?.allTransactionCount == 1)

        // 6) 账户统计：1 月流出 8000 → 6000，期末 102000 → 104000
        let accountBefore = try before.accountStatistics(range: january, currency: cny)
        let accountAfter = try after.accountStatistics(range: january, currency: cny)
        #expect(accountBefore.accounts.first?.outflowMinor == 8_000)
        #expect(accountBefore.accounts.first?.closingBalanceMinor == 102_000)
        #expect(accountBefore.accounts.first?.transactionCount == 3)
        #expect(accountAfter.accounts.first?.outflowMinor == 6_000)
        #expect(accountAfter.accounts.first?.closingBalanceMinor == 104_000)
        #expect(accountAfter.accounts.first?.transactionCount == 2)

        // 7) 资产趋势：2 月末净资产 111000 → 113000（1 月差额 2000 一路传导）
        let assetBefore = try before.assetTrend(range: quarter, currency: cny, unit: .month)
        let assetAfter = try after.assetTrend(range: quarter, currency: cny, unit: .month)
        #expect(assetBefore.opening.netMinor == 100_000)
        #expect(assetBefore.points[0].netMinor == 102_000)
        #expect(assetAfter.points[0].netMinor == 104_000)
        #expect(assetBefore.points[1].netMinor == 111_000)
        #expect(assetAfter.points[1].netMinor == 113_000)
        #expect(assetBefore.points[2].netMinor == 111_000)
        #expect(assetAfter.points[2].netMinor == 113_000)
        #expect(assetAfter.points[2].netMinor == accountAfter.totalClosingNetMinor + 12_000 - 3_000)

        // 8) 日历：1/12 的净支出 2000 → 0，1 月合计同步减少
        let calendarBefore = try before.calendarDays(range: january, currency: cny)
        let calendarAfter = try after.calendarDays(range: january, currency: cny)
        #expect(calendarBefore.days.first(where: { $0.dayKey == "2026-01-12" })?.netExpenseMinor == 2_000)
        #expect(calendarAfter.days.first(where: { $0.dayKey == "2026-01-12" })?.netExpenseMinor == 0)
        #expect(calendarBefore.days.first(where: { $0.dayKey == "2026-01-12" })?.transactionCount == 1)
        #expect(calendarAfter.days.first(where: { $0.dayKey == "2026-01-12" })?.transactionCount == 0)
        #expect(calendarBefore.overview.netExpenseMinor == 8_000)
        #expect(calendarAfter.overview.netExpenseMinor == 6_000)
    }
}
