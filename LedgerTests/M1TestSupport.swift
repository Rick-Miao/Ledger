import Foundation
import Testing
@testable import LedgerCore

final class MutableTestClock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
    func advance(seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

@MainActor
struct M1World {
    let store: LedgerStore
    let repository: InMemoryRecordRepository
    let clock: MutableTestClock

    var calendar: ReportingCalendar { store.calendar }
    var now: Date { clock.now }

    func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    func account(named name: String) throws -> Account {
        guard let account = store.accounts.first(where: { $0.name == name }) else {
            throw LedgerStoreError.notFound("测试账户 \(name)")
        }
        return account
    }

    func categoryID(_ name: String, direction: CategoryDirection = .expense) throws -> UUID {
        let matches = store.categories.filter { $0.direction == direction && $0.name == name }
        guard let category = matches.first else {
            throw LedgerStoreError.notFound("测试分类 \(name)")
        }
        return category.id
    }

    func typeID(named name: String) throws -> UUID {
        guard let type = store.accountTypes.first(where: { $0.name == name }) else {
            throw LedgerStoreError.notFound("测试账户类型 \(name)")
        }
        return type.id
    }

    @discardableResult
    func addAccount(
        name: String,
        currency: String = "CNY",
        initial: Int64,
        typeName: String = "现金",
        opening: Date? = nil,
        creditLimit: Int64? = nil,
        statementDay: Int? = nil,
        repaymentDay: Int? = nil
    ) async throws -> Account {
        let openingDate = opening ?? date(2026, 1, 1, 0, 0)
        let account = Account(
            id: UUID(),
            name: name,
            typeID: try typeID(named: typeName),
            currencyCode: currency,
            initialBalanceMinor: initial,
            openingDate: openingDate,
            icon: "banknote.fill",
            colorHex: "#007AFF",
            sortOrder: 0,
            creditLimitMinor: creditLimit,
            statementDay: statementDay,
            repaymentDay: repaymentDay
        )
        return try await store.addAccount(account)
    }

    func expenseDraft(
        account: Account,
        amount: Int64,
        category: String = "餐饮",
        at date: Date? = nil,
        note: String? = nil,
        tagIDs: [UUID] = [],
        counterpartyID: UUID? = nil
    ) throws -> TransactionDraft {
        TransactionDraft(
            kind: .expense,
            occurredAt: date ?? now,
            note: note,
            tagIDs: tagIDs,
            counterpartyID: counterpartyID,
            amountMinor: amount,
            accountID: account.id,
            allocations: [AllocationDraft(categoryID: try categoryID(category), amountMinor: amount)]
        )
    }

    func incomeDraft(
        account: Account,
        amount: Int64,
        category: String = "工资",
        at date: Date? = nil,
        note: String? = nil
    ) throws -> TransactionDraft {
        TransactionDraft(
            kind: .income,
            occurredAt: date ?? now,
            note: note,
            amountMinor: amount,
            accountID: account.id,
            allocations: [AllocationDraft(categoryID: try categoryID(category, direction: .income), amountMinor: amount)]
        )
    }

    @discardableResult
    func addExpense(
        account: Account,
        amount: Int64,
        category: String = "餐饮",
        at date: Date? = nil,
        note: String? = nil,
        tagIDs: [UUID] = [],
        counterpartyID: UUID? = nil,
        requestID: UUID = UUID()
    ) async throws -> TransactionAggregate {
        try await store.createTransaction(
            expenseDraft(account: account, amount: amount, category: category, at: date, note: note, tagIDs: tagIDs, counterpartyID: counterpartyID),
            requestID: requestID
        )
    }

    @discardableResult
    func addIncome(
        account: Account,
        amount: Int64,
        category: String = "工资",
        at date: Date? = nil,
        note: String? = nil,
        requestID: UUID = UUID()
    ) async throws -> TransactionAggregate {
        try await store.createTransaction(
            incomeDraft(account: account, amount: amount, category: category, at: date, note: note),
            requestID: requestID
        )
    }

    @discardableResult
    func transfer(
        from source: Account,
        to target: Account,
        amount: Int64,
        targetAmount: Int64? = nil,
        at date: Date? = nil,
        feeAccount: Account? = nil,
        feeAmount: Int64? = nil,
        feeCategory: String = "未分类",
        note: String? = nil,
        requestID: UUID = UUID()
    ) async throws -> TransactionAggregate {
        var draft = TransactionDraft(
            kind: .transfer,
            occurredAt: date ?? now,
            note: note,
            amountMinor: amount,
            accountID: source.id,
            targetAccountID: target.id,
            targetAmountMinor: targetAmount ?? amount
        )
        if let feeAmount {
            draft.fee = TransferFeeDraft(
                accountID: (feeAccount ?? source).id,
                amountMinor: feeAmount,
                categoryID: try categoryID(feeCategory)
            )
        }
        return try await store.createTransaction(draft, requestID: requestID)
    }

    @discardableResult
    func adjust(account: Account, actual: Int64, at date: Date? = nil, reason: String = "测试校准", requestID: UUID = UUID()) async throws -> TransactionAggregate {
        let draft = TransactionDraft(
            kind: .adjustment,
            occurredAt: date ?? now,
            note: reason,
            source: .manual,
            accountID: account.id,
            adjustment: AdjustmentDraft(actualBalanceMinor: actual, reason: reason)
        )
        return try await store.createTransaction(draft, requestID: requestID)
    }
}

@MainActor
func makeM1World(now: Date? = nil, timeZoneID: String = "UTC") async throws -> M1World {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: timeZoneID)!
    let fixedNow = now ?? cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12))!
    let clock = MutableTestClock(fixedNow)
    let repository = InMemoryRecordRepository()
    let store = LedgerStore(repository: repository, deviceID: "m1-test-device", nowProvider: { clock.now })
    await store.load()
    if let error = store.loadError { throw LedgerStoreError.dataIncomplete(error) }
    try await store.completeOnboarding(OnboardingSetup(
        defaultCurrencyCode: "CNY",
        reportingTimeZoneID: timeZoneID,
        firstWeekday: 2,
        firstAccount: nil
    ))
    return M1World(store: store, repository: repository, clock: clock)
}
