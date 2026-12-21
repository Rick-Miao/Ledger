import Foundation
import Testing
@testable import LedgerCore

@Suite("M1 交易规则与验收 T01/T04–T13/T18/T19/T31/T33/T35")
@MainActor
struct TransactionRulesTests {
    @Test("T01 CNY 初始1000，支出12.34，收入100 → 余额1087.66，净收支精确")
    func t01_incomeExpenseBalance() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        try await w.addExpense(account: cash, amount: 1_234)
        try await w.addIncome(account: cash, amount: 10_000)

        #expect(w.store.currentBalance(for: cash.id) == 108_766)
        let expenses = w.store.transactions.flatMap(\.allocations).filter { $0.direction == .expense }.reduce(0) { $0 + $1.signedAmountMinor }
        let incomes = w.store.transactions.flatMap(\.allocations).filter { $0.direction == .income }.reduce(0) { $0 + $1.signedAmountMinor }
        #expect(expenses == 1_234)
        #expect(incomes == 10_000)
        #expect(CurrencyCatalog.format(minor: w.store.currentBalance(for: cash.id), currencyCode: "CNY") == "¥1,087.66")
    }

    @Test("T04 同币种转账200：A=800、B+200、净资产不变且无收支")
    func t04_sameCurrencyTransfer() async throws {
        let w = try await makeM1World()
        let a = try await w.addAccount(name: "A", initial: 100_000)
        let b = try await w.addAccount(name: "B", initial: 0)
        let transfer = try await w.transfer(from: a, to: b, amount: 20_000)

        #expect(w.store.currentBalance(for: a.id) == 80_000)
        #expect(w.store.currentBalance(for: b.id) == 20_000)
        #expect(transfer.allocations.isEmpty)
        let worth = try #require(w.store.netWorthByCurrency().first(where: { $0.currencyCode == "CNY" }))
        #expect(worth.netMinor == 100_000)
        #expect(worth.assetMinor == 100_000)
        #expect(worth.liabilityMinor == 0)
    }

    @Test("T05 CNY 500 转 AUD 105 + CNY 5 手续费：CNY -505、AUD +105，仅 CNY 支出5")
    func t05_crossCurrencyTransferWithFee() async throws {
        let w = try await makeM1World()
        let cny = try await w.addAccount(name: "CNY 账户", currency: "CNY", initial: 100_000)
        let aud = try await w.addAccount(name: "AUD 账户", currency: "AUD", initial: 0, typeName: "银行卡")

        let tx = try await w.transfer(
            from: cny, to: aud, amount: 50_000, targetAmount: 10_500,
            feeAccount: cny, feeAmount: 500, feeCategory: "未分类"
        )
        #expect(tx.allocations.count == 1)
        #expect(tx.allocations.first?.direction == .expense)
        #expect(tx.allocations.first?.currencyCode == "CNY")
        #expect(tx.allocations.first?.signedAmountMinor == 500)
        #expect(tx.transferDetails?.sourceAmountMinor == 50_000)
        #expect(tx.transferDetails?.targetAmountMinor == 10_500)
        #expect(tx.transferDetails?.fee?.amountMinor == 500)
        #expect(tx.postings.first(where: { $0.accountID == cny.id })?.signedAmountMinor == -50_500)
        #expect(tx.postings.first(where: { $0.accountID == aud.id })?.signedAmountMinor == 10_500)
        #expect(w.store.currentBalance(for: cny.id) == 49_500)
        #expect(w.store.currentBalance(for: aud.id) == 10_500)

        let worth = w.store.netWorthByCurrency()
        #expect(worth.first(where: { $0.currencyCode == "CNY" })?.netMinor == 49_500)
        #expect(worth.first(where: { $0.currencyCode == "AUD" })?.netMinor == 10_500)
        #expect(worth.count == 2)
        let rate = try #require(MoneyMath.referenceRate(sourceAmountMinor: 50_000, sourceCurrencyCode: "CNY", targetAmountMinor: 10_500, targetCurrencyCode: "AUD"))
        #expect(MoneyParser.formatRate(rate) == "0.21")
    }

    @Test("T06 信用卡刷卡300再还款300：卡余额 -300→0，银行 -300，支出仅300")
    func t06_creditCardPurchaseAndRepayment() async throws {
        let w = try await makeM1World()
        let bank = try await w.addAccount(name: "工资卡", initial: 100_000, typeName: "银行卡")
        let card = try await w.addAccount(name: "信用卡", initial: 0, typeName: "信用卡", creditLimit: 200_000, statementDay: 10, repaymentDay: 20)

        let purchase = try await w.addExpense(account: card, amount: 30_000, category: "购物")
        #expect(w.store.currentBalance(for: card.id) == -30_000)
        #expect(purchase.allocations.filter { $0.direction == .expense }.reduce(0) { $0 + $1.signedAmountMinor } == 30_000)
        let beforeRepay = try #require(w.store.netWorthByCurrency().first(where: { $0.currencyCode == "CNY" }))
        #expect(beforeRepay.assetMinor == 100_000)
        #expect(beforeRepay.liabilityMinor == 30_000)
        #expect(beforeRepay.netMinor == 70_000)

        let repay = try await w.transfer(from: bank, to: card, amount: 30_000)
        #expect(repay.allocations.isEmpty)
        #expect(w.store.currentBalance(for: card.id) == 0)
        #expect(w.store.currentBalance(for: bank.id) == 70_000)
        let afterRepay = try #require(w.store.netWorthByCurrency().first(where: { $0.currencyCode == "CNY" }))
        #expect(afterRepay.assetMinor == 70_000)
        #expect(afterRepay.liabilityMinor == 0)
        #expect(afterRepay.netMinor == 70_000)
        let expense = w.store.transactions.flatMap(\.allocations).filter { $0.direction == .expense }.reduce(0) { $0 + $1.signedAmountMinor }
        #expect(expense == 30_000)
    }

    @Test("T07 现金1000校准至950，后删除校准：余额950→1000；均不计支出，可撤销")
    func t07_adjustmentAndDelete() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        let adjustment = try await w.adjust(account: cash, actual: 95_000, reason: "盘点")
        #expect(adjustment.adjustmentDetails?.bookBalanceMinor == 100_000)
        #expect(adjustment.adjustmentDetails?.differenceMinor == -5_000)
        #expect(w.store.currentBalance(for: cash.id) == 95_000)
        #expect(adjustment.allocations.isEmpty)
        #expect(w.store.transactions.flatMap(\.allocations).filter { $0.direction == .expense }.isEmpty)

        try await w.store.deleteTransaction(id: adjustment.logicalID, requestID: UUID())
        #expect(w.store.currentBalance(for: cash.id) == 100_000)
        #expect(w.store.transactions.flatMap(\.allocations).filter { $0.direction == .expense }.isEmpty)

        let restored = try await w.store.restoreDeletedTransaction(id: adjustment.logicalID, requestID: UUID())
        #expect(restored.deletedAt == nil)
        #expect(w.store.currentBalance(for: cash.id) == 95_000)
    }

    @Test("T08 支出100拆分为食品60/日用品40：账户仅 -100，分类分别60/40，总计100")
    func t08_splitExpense() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        let foodID = try w.categoryID("餐饮")
        let dailyID = try w.categoryID("日用品")
        let draft = TransactionDraft(
            kind: .expense,
            occurredAt: w.now,
            amountMinor: 10_000,
            accountID: cash.id,
            allocations: [
                AllocationDraft(categoryID: foodID, amountMinor: 6_000, note: "食品"),
                AllocationDraft(categoryID: dailyID, amountMinor: 4_000, note: "日品")
            ]
        )
        let tx = try await w.store.createTransaction(draft, requestID: UUID())
        #expect(tx.postings.count == 1)
        #expect(tx.postings.first?.signedAmountMinor == -10_000)
        #expect(tx.allocations.filter { $0.categoryID == foodID }.reduce(0) { $0 + $1.signedAmountMinor } == 6_000)
        #expect(tx.allocations.filter { $0.categoryID == dailyID }.reduce(0) { $0 + $1.signedAmountMinor } == 4_000)
        #expect(tx.allocations.reduce(0) { $0 + $1.signedAmountMinor } == 10_000)
        #expect(w.store.currentBalance(for: cash.id) == 90_000)
    }

    @Test("T09 上月支出100，本月退款30和20：本月净支出 -50；超额退款、改/删原交易均被拒绝")
    func t09_partialRefundsAndNegativeNetExpense() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        let mayDate = w.date(2026, 5, 15)
        let original = try await w.addExpense(account: cash, amount: 10_000, category: "餐饮", at: mayDate, note: "上月消费")
        let allocationID = try #require(original.allocations.first?.id)

        func refundDraft(_ amount: Int64, day: Int) -> TransactionDraft {
            TransactionDraft(
                kind: .refund,
                occurredAt: w.date(2026, 6, day),
                amountMinor: amount,
                accountID: cash.id,
                refundOriginalTransactionID: original.logicalID,
                refundLines: [RefundLineDraft(originalAllocationID: allocationID, amountMinor: amount)]
            )
        }

        _ = try await w.store.createTransaction(refundDraft(3_000, day: 5), requestID: UUID())
        _ = try await w.store.createTransaction(refundDraft(2_000, day: 10), requestID: UUID())

        let mayRange = try #require(try w.calendar.dateRange(preset: .custom, now: w.now, custom: DateRange(start: w.date(2026, 5, 1), end: w.date(2026, 6, 1))))
        let juneRange = try #require(try w.calendar.dateRange(preset: .custom, now: w.now, custom: DateRange(start: w.date(2026, 6, 1), end: w.date(2026, 7, 1))))
        let mayNet = w.store.transactions.filter { mayRange.contains($0.occurredAt) }.flatMap(\.allocations).filter { $0.direction == .expense }.reduce(0) { $0 + $1.signedAmountMinor }
        let juneNet = w.store.transactions.filter { juneRange.contains($0.occurredAt) }.flatMap(\.allocations).filter { $0.direction == .expense }.reduce(0) { $0 + $1.signedAmountMinor }
        #expect(mayNet == 10_000)
        #expect(juneNet == -5_000)
        #expect(w.store.currentBalance(for: cash.id) == 95_000)

        let tooMuch = refundDraft(6_000, day: 12)
        await #expect(throws: TransactionValidationError.refundExceedsAvailable(category: "餐饮", remaining: 5_000, requested: 6_000)) {
            try await w.store.createTransaction(tooMuch, requestID: UUID())
        }

        var edit = original.editDraft()
        edit.note = "试图修改原交易"
        await #expect(throws: TransactionValidationError.editBlockedByRefunds(count: 2)) {
            try await w.store.updateTransaction(id: original.logicalID, draft: edit, requestID: UUID())
        }
        await #expect(throws: TransactionValidationError.deleteBlockedByRefunds(count: 2)) {
            try await w.store.deleteTransaction(id: original.logicalID, requestID: UUID())
        }
        #expect(w.store.currentBalance(for: cash.id) == 95_000)
    }

    @Test("T10 支出100从A改为B支出80：A恢复、B-80、统计80、历史正确")
    func t10_editTransactionAccountAndAmount() async throws {
        let w = try await makeM1World()
        let a = try await w.addAccount(name: "A", initial: 100_000)
        let b = try await w.addAccount(name: "B", initial: 50_000)
        let original = try await w.addExpense(account: a, amount: 10_000)
        #expect(w.store.currentBalance(for: a.id) == 90_000)

        var draft = original.editDraft()
        draft.accountID = b.id
        draft.amountMinor = 8_000
        draft.allocations = [AllocationDraft(categoryID: try w.categoryID("餐饮"), amountMinor: 8_000)]
        let updated = try await w.store.updateTransaction(id: original.logicalID, draft: draft, requestID: UUID())
        #expect(updated.logicalID == original.logicalID)
        #expect(updated.postings.first?.accountID == b.id)
        #expect(w.store.currentBalance(for: a.id) == 100_000)
        #expect(w.store.currentBalance(for: b.id) == 42_000)
        let expense = w.store.transactions.flatMap(\.allocations).filter { $0.direction == .expense }.reduce(0) { $0 + $1.signedAmountMinor }
        #expect(expense == 8_000)
        #expect(w.store.transactions.filter { $0.logicalID == original.logicalID }.count == 1)

        let allRecords = await w.repository.snapshot().filter { $0.entityType == .transaction && $0.logicalID == original.logicalID }
        #expect(allRecords.count == 2)
        #expect(allRecords.allSatisfy { $0.revisionID != $0.parentRevisionID })
    }

    @Test("T11/T12 我先付300，本人100、甲120、乙80；收款50后70：应收清零、无收入、拒绝多收")
    func t11_t12_sharedExpenseAndSettlement() async throws {
        let w = try await makeM1World()
        let payer = try await w.addAccount(name: "付款卡", initial: 100_000, typeName: "银行卡")
        let jia = try await w.store.addCounterparty(Counterparty(name: "甲", kind: .person))
        let yi = try await w.store.addCounterparty(Counterparty(name: "乙", kind: .person))
        let food = try w.categoryID("餐饮")

        let draft = TransactionDraft(
            kind: .sharedExpense,
            occurredAt: w.now,
            amountMinor: 30_000,
            accountID: payer.id,
            allocations: [AllocationDraft(categoryID: food, amountMinor: 10_000)],
            sharedExpense: SharedExpenseDraft(
                payerKind: .iPaid,
                currencyCode: "CNY",
                participants: [
                    ShareParticipantDraft(counterpartyID: jia.id, allocatedMinor: 12_000),
                    ShareParticipantDraft(counterpartyID: yi.id, allocatedMinor: 8_000)
                ]
            )
        )
        let shared = try await w.store.createTransaction(draft, requestID: UUID())
        let receivableID = DeterministicID.systemAccountID(kind: .receivable, currencyCode: "CNY")
        #expect(w.store.currentBalance(for: payer.id) == 70_000)
        #expect(w.store.currentBalance(for: receivableID) == 20_000)
        #expect(shared.allocations.filter { $0.direction == .expense }.reduce(0) { $0 + $1.signedAmountMinor } == 10_000)
        #expect(shared.sharedExpenseDetails?.ownMinor == 10_000)
        let worthAfterShare = try #require(w.store.netWorthByCurrency().first(where: { $0.currencyCode == "CNY" }))
        #expect(worthAfterShare.assetMinor == 90_000)
        #expect(worthAfterShare.liabilityMinor == 0)
        #expect(worthAfterShare.netMinor == 90_000)
        let jiaParticipant = try #require(shared.sharedExpenseDetails?.participants.first(where: { $0.counterpartyID == jia.id }))

        func settle(_ amount: Int64, participantID: UUID?) -> TransactionDraft {
            TransactionDraft(
                kind: .sharedSettlement,
                occurredAt: w.now,
                amountMinor: amount,
                accountID: payer.id,
                settlement: SharedSettlementDraft(originalTransactionID: shared.logicalID, participantID: participantID)
            )
        }

        let first = try await w.store.createTransaction(settle(5_000, participantID: jiaParticipant.id), requestID: UUID())
        #expect(first.settlementDetails?.direction == .receive)
        #expect(first.allocations.isEmpty)
        #expect(w.store.currentBalance(for: payer.id) == 75_000)
        #expect(w.store.currentBalance(for: receivableID) == 15_000)
        #expect(w.store.netWorthByCurrency().first(where: { $0.currencyCode == "CNY" })?.netMinor == 90_000)

        let second = try await w.store.createTransaction(settle(7_000, participantID: jiaParticipant.id), requestID: UUID())
        #expect(second.settlementDetails?.direction == .receive)
        #expect(w.store.currentBalance(for: payer.id) == 82_000)
        #expect(w.store.currentBalance(for: receivableID) == 8_000)
        #expect(w.store.netWorthByCurrency().first(where: { $0.currencyCode == "CNY" })?.netMinor == 90_000)
        let income = w.store.transactions.flatMap(\.allocations).filter { $0.direction == .income }.reduce(0) { $0 + $1.signedAmountMinor }
        let expense = w.store.transactions.flatMap(\.allocations).filter { $0.direction == .expense }.reduce(0) { $0 + $1.signedAmountMinor }
        #expect(income == 0)
        #expect(expense == 10_000)

        await #expect(throws: TransactionValidationError.settlementExceedsOutstanding(remaining: 0, requested: 1)) {
            try await w.store.createTransaction(settle(1, participantID: jiaParticipant.id), requestID: UUID())
        }

        // 已结算的原分账不能编辑或删除；撤销结算后恢复应收并重新校验。
        var editShared = shared.editDraft()
        editShared.note = "改金额"
        await #expect(throws: TransactionValidationError.editBlockedBySettlements(count: 2)) {
            try await w.store.updateTransaction(id: shared.logicalID, draft: editShared, requestID: UUID())
        }
        await #expect(throws: TransactionValidationError.deleteBlockedBySettlements(count: 2)) {
            try await w.store.deleteTransaction(id: shared.logicalID, requestID: UUID())
        }
        try await w.store.deleteTransaction(id: second.logicalID, requestID: UUID())
        #expect(w.store.currentBalance(for: receivableID) == 15_000)
        #expect(w.store.currentBalance(for: payer.id) == 75_000)
    }

    @Test("T13 别人先付：本人应付60，支出仅60一次；还60后应付0、现金-60，拒绝多还")
    func t13_otherPaidAndRepay() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        let wang = try await w.store.addCounterparty(Counterparty(name: "小王", kind: .person))
        let li = try await w.store.addCounterparty(Counterparty(name: "小李", kind: .person))
        let food = try w.categoryID("餐饮")
        let draft = TransactionDraft(
            kind: .sharedExpense,
            occurredAt: w.now,
            amountMinor: 10_000,
            allocations: [AllocationDraft(categoryID: food, amountMinor: 6_000)],
            sharedExpense: SharedExpenseDraft(
                payerKind: .otherPaid,
                payerCounterpartyID: wang.id,
                currencyCode: "CNY",
                participants: [ShareParticipantDraft(counterpartyID: li.id, allocatedMinor: 4_000)]
            )
        )
        let shared = try await w.store.createTransaction(draft, requestID: UUID())
        let payableID = DeterministicID.systemAccountID(kind: .payable, currencyCode: "CNY")
        #expect(shared.sharedExpenseDetails?.ownMinor == 6_000)
        #expect(shared.postings.count == 1)
        #expect(shared.postings.first?.accountID == payableID)
        #expect(shared.postings.first?.signedAmountMinor == -6_000)
        #expect(w.store.currentBalance(for: payableID) == -6_000)
        #expect(w.store.currentBalance(for: cash.id) == 100_000)
        let expenseBefore = w.store.transactions.flatMap(\.allocations).filter { $0.direction == .expense }.reduce(0) { $0 + $1.signedAmountMinor }
        #expect(expenseBefore == 6_000)

        let repayDraft = TransactionDraft(
            kind: .sharedSettlement,
            occurredAt: w.now,
            amountMinor: 6_000,
            accountID: cash.id,
            settlement: SharedSettlementDraft(originalTransactionID: shared.logicalID, participantID: nil)
        )
        let repay = try await w.store.createTransaction(repayDraft, requestID: UUID())
        #expect(repay.settlementDetails?.direction == .pay)
        #expect(repay.settlementDetails?.counterpartyID == wang.id)
        #expect(w.store.currentBalance(for: cash.id) == 94_000)
        #expect(w.store.currentBalance(for: payableID) == 0)
        let expenseAfter = w.store.transactions.flatMap(\.allocations).filter { $0.direction == .expense }.reduce(0) { $0 + $1.signedAmountMinor }
        let incomeAfter = w.store.transactions.flatMap(\.allocations).filter { $0.direction == .income }.reduce(0) { $0 + $1.signedAmountMinor }
        #expect(expenseAfter == 6_000)
        #expect(incomeAfter == 0)

        await #expect(throws: TransactionValidationError.settlementExceedsOutstanding(remaining: 0, requested: 1)) {
            try await w.store.createTransaction(
                TransactionDraft(
                    kind: .sharedSettlement,
                    occurredAt: w.now,
                    amountMinor: 1,
                    accountID: cash.id,
                    settlement: SharedSettlementDraft(originalTransactionID: shared.logicalID, participantID: nil)
                ),
                requestID: UUID()
            )
        }
    }

    @Test("T18 CNY/AUD 同时存在：独立展示，禁止合并成总额200")
    func t18_currencyIsolation() async throws {
        let w = try await makeM1World()
        _ = try await w.addAccount(name: "CNY 现金", currency: "CNY", initial: 10_000)
        _ = try await w.addAccount(name: "AUD 现金", currency: "AUD", initial: 10_000, typeName: "银行卡")
        let worth = w.store.netWorthByCurrency()
        #expect(worth.count == 2)
        #expect(worth.first(where: { $0.currencyCode == "CNY" })?.netMinor == 10_000)
        #expect(worth.first(where: { $0.currencyCode == "AUD" })?.netMinor == 10_000)
        #expect(worth.map(\.currencyCode).sorted() == ["AUD", "CNY"])
    }

    @Test("T19 归档/隐藏仍有余额的账户：历史与净资产保留；归档阻止普通新交易")
    func t19_archiveAndHide() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        try await w.addExpense(account: cash, amount: 10_000)
        #expect(w.store.currentBalance(for: cash.id) == 90_000)

        await #expect(throws: LedgerStoreError.self) {
            try await w.store.setAccountArchived(id: cash.id, archived: true)
        }
        #expect(w.store.projection.accountsByID[cash.id]?.isArchived == false)
        try await w.store.setAccountArchived(id: cash.id, archived: true, confirmNonZero: true)
        #expect(w.store.projection.accountsByID[cash.id]?.isArchived == true)
        #expect(w.store.currentBalance(for: cash.id) == 90_000)
        #expect(w.store.netWorthByCurrency().first(where: { $0.currencyCode == "CNY" })?.netMinor == 90_000)
        #expect(w.store.transactions.count == 1)

        await #expect(throws: TransactionValidationError.archivedAccount("现金")) {
            try await w.store.createTransaction(
                TransactionDraft(
                    kind: .expense,
                    occurredAt: w.now,
                    amountMinor: 1_000,
                    accountID: cash.id,
                    allocations: [AllocationDraft(categoryID: try w.categoryID("餐饮"), amountMinor: 1_000)]
                ),
                requestID: UUID()
            )
        }

        try await w.store.setAccountHidden(id: cash.id, hidden: true)
        #expect(w.store.projection.accountsByID[cash.id]?.isHidden == true)
        #expect(w.store.currentBalance(for: cash.id) == 90_000)
        #expect(w.store.netWorthByCurrency().first(where: { $0.currencyCode == "CNY" })?.netMinor == 90_000)

        try await w.store.setAccountArchived(id: cash.id, archived: false)
        #expect(w.store.projection.accountsByID[cash.id]?.isArchived == false)
        try await w.addExpense(account: cash, amount: 1_000)
        #expect(w.store.currentBalance(for: cash.id) == 89_000)
    }

    @Test("T35 信用卡正余额计资产、普通资产透支计负债：按符号准确分类")
    func t35_signBasedNetWorth() async throws {
        let w = try await makeM1World()
        let bank = try await w.addAccount(name: "银行", initial: 100_000, typeName: "银行卡")
        let card = try await w.addAccount(name: "信用卡", initial: 0, typeName: "信用卡", creditLimit: 200_000)
        let overdraft = try await w.addAccount(name: "可透支现金", initial: 0, typeName: "现金")
        _ = try await w.transfer(from: bank, to: card, amount: 20_000)
        try await w.addExpense(account: overdraft, amount: 5_000)
        let worth = try #require(w.store.netWorthByCurrency().first(where: { $0.currencyCode == "CNY" }))
        #expect(w.store.currentBalance(for: card.id) == 20_000)
        #expect(w.store.currentBalance(for: overdraft.id) == -5_000)
        #expect(worth.assetMinor == 100_000) // bank 80,000 + card positive 20,000
        #expect(worth.liabilityMinor == 5_000) // overdrawn asset account
        #expect(worth.netMinor == 95_000)
    }

    @Test("T31 保存失败不留半笔；同一 requestID 重试/重复提交只入账一次；校准重复保存不双记")
    func t31_failureAndIdempotency() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        let requestID = UUID()
        let draft = try w.expenseDraft(account: cash, amount: 1_234)
        await w.repository.setFailNextCommit(true)
        await #expect(throws: LedgerStoreError.self) {
            try await w.store.createTransaction(draft, requestID: requestID)
        }
        #expect(w.store.transactions.isEmpty)
        #expect(w.store.currentBalance(for: cash.id) == 100_000)

        let first = try await w.store.createTransaction(draft, requestID: requestID)
        let retry = try await w.store.createTransaction(draft, requestID: requestID)
        #expect(first.logicalID == retry.logicalID)
        #expect(w.store.transactions.count == 1)
        #expect(w.store.currentBalance(for: cash.id) == 98_766)

        let adjustmentRequest = UUID()
        let adjustmentDraft = TransactionDraft(
            kind: .adjustment,
            occurredAt: w.now,
            accountID: cash.id,
            adjustment: AdjustmentDraft(actualBalanceMinor: 90_000, reason: "幂等校准")
        )
        let adj1 = try await w.store.createTransaction(adjustmentDraft, requestID: adjustmentRequest)
        let adj2 = try await w.store.createTransaction(adjustmentDraft, requestID: adjustmentRequest)
        #expect(adj1.logicalID == adj2.logicalID)
        #expect(w.store.transactions.filter { $0.kind == .adjustment }.count == 1)
        #expect(w.store.currentBalance(for: cash.id) == 90_000)
        // 使用新请求再次校准到相同余额：账面已一致，不应生成 0 差额记录。
        await #expect(throws: TransactionValidationError.zeroAdjustment) {
            try await w.store.createTransaction(adjustmentDraft, requestID: UUID())
        }
        #expect(w.store.transactions.filter { $0.kind == .adjustment }.count == 1)
    }

    @Test("交易合法性校验：未来、开户日前、拆分不平衡、同账户转账、错方向分类、归档分类")
    func validationBoundaries() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        let other = try await w.addAccount(name: "另一账户", initial: 100_000)
        let food = try w.categoryID("餐饮")

        await #expect(throws: TransactionValidationError.futureDateNotAllowed) {
            try await w.store.createTransaction(
                TransactionDraft(kind: .expense, occurredAt: w.now.addingTimeInterval(3_600), amountMinor: 100, accountID: cash.id, allocations: [AllocationDraft(categoryID: food, amountMinor: 100)]),
                requestID: UUID()
            )
        }
        await #expect(throws: TransactionValidationError.beforeAccountOpening("现金")) {
            try await w.store.createTransaction(
                TransactionDraft(kind: .expense, occurredAt: w.date(2025, 12, 31), amountMinor: 100, accountID: cash.id, allocations: [AllocationDraft(categoryID: food, amountMinor: 100)]),
                requestID: UUID()
            )
        }
        await #expect(throws: TransactionValidationError.allocationSumMismatch(expected: 10_000, actual: 9_000)) {
            try await w.store.createTransaction(
                TransactionDraft(kind: .expense, occurredAt: w.now, amountMinor: 10_000, accountID: cash.id, allocations: [AllocationDraft(categoryID: food, amountMinor: 6_000), AllocationDraft(categoryID: try w.categoryID("日用品"), amountMinor: 3_000)]),
                requestID: UUID()
            )
        }
        await #expect(throws: TransactionValidationError.amountMustBePositive("交易")) {
            try await w.store.createTransaction(
                TransactionDraft(kind: .expense, occurredAt: w.now, amountMinor: 0, accountID: cash.id, allocations: [AllocationDraft(categoryID: food, amountMinor: 0)]),
                requestID: UUID()
            )
        }
        await #expect(throws: TransactionValidationError.sameTransferAccount) {
            try await w.transfer(from: cash, to: cash, amount: 1_000)
        }
        await #expect(throws: TransactionValidationError.sameCurrencyTransferMismatch) {
            try await w.transfer(from: cash, to: other, amount: 1_000, targetAmount: 999)
        }
        await #expect(throws: TransactionValidationError.categoryDirectionMismatch(category: "工资", expected: .expense)) {
            try await w.store.createTransaction(
                TransactionDraft(kind: .expense, occurredAt: w.now, amountMinor: 1_000, accountID: cash.id, allocations: [AllocationDraft(categoryID: try w.categoryID("工资", direction: .income), amountMinor: 1_000)]),
                requestID: UUID()
            )
        }
        try await w.store.setCategoryArchived(id: try w.categoryID("娱乐"), archived: true)
        await #expect(throws: TransactionValidationError.archivedCategory("娱乐")) {
            try await w.store.createTransaction(
                TransactionDraft(kind: .expense, occurredAt: w.now, amountMinor: 1_000, accountID: cash.id, allocations: [AllocationDraft(categoryID: try w.categoryID("娱乐"), amountMinor: 1_000)]),
                requestID: UUID()
            )
        }
        #expect(w.store.transactions.isEmpty)
        #expect(w.store.currentBalance(for: cash.id) == 100_000)
        #expect(w.store.currentBalance(for: other.id) == 100_000)
    }
}
