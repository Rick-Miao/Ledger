import Foundation
import Testing
@testable import LedgerCore

@Suite("BILL 账单查询：搜索、筛选叠加、账户转账命中、金额币种与汇总")
@MainActor
struct BillQueryTests {
    struct Fixture {
        let w: M1World
        let cash: Account
        let bank: Account
        let aud: Account
        let travelTag: LedgerCore.Tag
        let workTag: LedgerCore.Tag
        let coffee: Counterparty
        let bookstore: Counterparty
        let breakfast: LedgerCore.Category
        let food: LedgerCore.Category
        let shared: TransactionAggregate
        let refund: TransactionAggregate
    }

    private func makeFixture() async throws -> Fixture {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金钱包", initial: 100_000)
        let bank = try await w.addAccount(name: "工资卡", initial: 50_000, typeName: "银行卡")
        let aud = try await w.addAccount(name: "AUD账户", currency: "AUD", initial: 20_000, typeName: "银行卡")
        let travelTag = try await w.store.addTag(LedgerCore.Tag(name: "旅行"))
        let workTag = try await w.store.addTag(LedgerCore.Tag(name: "出差"))
        let coffee = try await w.store.addCounterparty(Counterparty(name: "咖啡店", kind: .merchant))
        let bookstore = try await w.store.addCounterparty(Counterparty(name: "书店", kind: .merchant))
        let breakfastCandidates = w.store.categories.filter { $0.direction == .expense && $0.name == "早餐" }
        let breakfast = try #require(breakfastCandidates.first)
        let foodCandidates = w.store.categories.filter { $0.direction == .expense && $0.name == "餐饮" }
        let food = try #require(foodCandidates.first)
        let dailyCandidates = w.store.categories.filter { $0.direction == .expense && $0.name == "日用品" }
        let daily = try #require(dailyCandidates.first)

        let breakfastTx = try await w.addExpense(
            account: cash, amount: 2_500, category: "早餐",
            at: w.date(2026, 6, 10, 8), note: "早餐咖啡",
            tagIDs: [travelTag.id], counterpartyID: coffee.id
        )
        _ = try await w.store.createTransaction(
            TransactionDraft(
                kind: .expense, occurredAt: w.date(2026, 6, 11, 9), note: "超市日用品",
                tagIDs: [workTag.id], counterpartyID: bookstore.id, amountMinor: 3_000,
                accountID: bank.id, allocations: [AllocationDraft(categoryID: daily.id, amountMinor: 3_000)]
            ),
            requestID: UUID()
        )
        _ = try await w.addIncome(account: bank, amount: 10_000, category: "工资", at: w.date(2026, 6, 1, 10), note: "六月工资")
        _ = try await w.transfer(from: cash, to: bank, amount: 5_000, at: w.date(2026, 6, 5, 11), note: "现金存银行")
        _ = try await w.addExpense(
            account: aud, amount: 7_000, category: "餐饮",
            at: w.date(2026, 6, 12, 12), note: "AUD lunch", tagIDs: [travelTag.id], counterpartyID: coffee.id
        )
        let refund = try await w.store.createTransaction(
            TransactionDraft(
                kind: .refund, occurredAt: w.date(2026, 6, 12, 14), note: "咖啡退款",
                amountMinor: 500, accountID: cash.id,
                refundOriginalTransactionID: breakfastTx.logicalID,
                refundLines: [RefundLineDraft(originalAllocationID: try #require(breakfastTx.allocations.first?.id), amountMinor: 500)]
            ),
            requestID: UUID()
        )
        let jia = try await w.store.addCounterparty(Counterparty(name: "甲", kind: .person))
        let shared = try await w.store.createTransaction(
            TransactionDraft(
                kind: .sharedExpense, occurredAt: w.date(2026, 6, 13, 18), note: "聚餐我先付",
                amountMinor: 10_000, accountID: cash.id,
                allocations: [AllocationDraft(categoryID: food.id, amountMinor: 6_000)],
                sharedExpense: SharedExpenseDraft(
                    payerKind: .iPaid, currencyCode: "CNY",
                    participants: [ShareParticipantDraft(counterpartyID: jia.id, allocatedMinor: 4_000)]
                )
            ),
            requestID: UUID()
        )
        return Fixture(w: w, cash: cash, bank: bank, aud: aud, travelTag: travelTag, workTag: workTag, coffee: coffee, bookstore: bookstore, breakfast: breakfast, food: food, shared: shared, refund: refund)
    }

    @Test("默认列表：交易日倒序、同日稳定、分日分组；各币种汇总独立且无混币")
    func defaultListGroupsAndSummaries() async throws {
        let f = try await makeFixture()
        let result = try f.w.store.queryTransactions(.all)
        #expect(result.totalCount == 7)
        #expect(result.transactions.count == 7)
        #expect(result.groups.map(\.dayKey) == ["2026-06-13", "2026-06-12", "2026-06-11", "2026-06-10", "2026-06-05", "2026-06-01"])
        // 同一天: 14:00 退款先于 12:00 AUD 支出。
        let june12 = try #require(result.groups.first(where: { $0.dayKey == "2026-06-12" }))
        #expect(june12.transactions.map(\.logicalID) == [f.refund.logicalID, result.transactions.first(where: { $0.note == "AUD lunch" })!.logicalID])
        #expect(result.transactions.map(\.occurredAt) == result.transactions.map(\.occurredAt).sorted(by: >))

        #expect(result.currencySummaries.map(\.currencyCode) == ["AUD", "CNY"])
        let cny = try #require(result.currencySummaries.first(where: { $0.currencyCode == "CNY" }))
        #expect(cny.grossIncomeMinor == 10_000)
        #expect(cny.incomeReversalMinor == 0)
        #expect(cny.netIncomeMinor == 10_000)
        #expect(cny.grossExpenseMinor == 11_500) // 2,500 + 3,000 + 本人在分账支出 6,000
        #expect(cny.refundMinor == 500)
        #expect(cny.netExpenseMinor == 11_000)
        #expect(cny.balanceMinor == -1_000)
        let aud = try #require(result.currencySummaries.first(where: { $0.currencyCode == "AUD" }))
        #expect(aud.grossExpenseMinor == 7_000)
        #expect(aud.netExpenseMinor == 7_000)
        #expect(aud.grossIncomeMinor == 0)
        #expect(aud.netIncomeMinor == 0)
        #expect(aud.balanceMinor == -7_000)
        // 转账本金、分账应收部分不计入收支汇总。
        #expect(cny.grossExpenseMinor != 11_500 + 5_000 + 4_000)
    }

    @Test("搜索覆盖备注、商家、账户名、分类与标签；多个词为 AND；空结果正确")
    func searchCoverage() async throws {
        let f = try await makeFixture()
        let w = f.w

        // 三笔都关联“咖啡店”（早餐、AUD 午餐、退款快照）；搜索覆盖商家名称。
        #expect(try w.store.transactions(matching: TransactionFilter(searchText: "咖啡")).compactMap(\.note).sorted() == ["AUD lunch", "咖啡退款", "早餐咖啡"])
        #expect(try w.store.transactions(matching: TransactionFilter(searchText: "咖啡 旅行")).count == 3)
        #expect(try w.store.transactions(matching: TransactionFilter(searchText: "超市")).count == 1)
        #expect(try w.store.transactions(matching: TransactionFilter(searchText: "书店")).count == 1)
        #expect(try w.store.transactions(matching: TransactionFilter(searchText: "AUD账户")).count == 1)
        #expect(try w.store.transactions(matching: TransactionFilter(searchText: "早餐")).compactMap(\.note).sorted() == ["咖啡退款", "早餐咖啡"])
        #expect(try w.store.transactions(matching: TransactionFilter(searchText: "出差")).count == 1)
        #expect(try w.store.transactions(matching: TransactionFilter(searchText: "工资卡")).count == 3) // 超市、工资、转账
        let empty = try w.store.queryTransactions(TransactionFilter(searchText: "不存在的关键词"))
        #expect(empty.totalCount == 0)
        #expect(empty.transactions.isEmpty)
        #expect(empty.groups.isEmpty)
        #expect(empty.currencySummaries.isEmpty)
    }

    @Test("类型、账户、币种、分类父子、标签、商家与日期筛选可叠加；转账命中任一端且只出现一次")
    func filtersAndCombinations() async throws {
        let f = try await makeFixture()
        let w = f.w

        #expect(try w.store.transactions(matching: TransactionFilter(kinds: [.expense])).count == 3)
        #expect(try w.store.transactions(matching: TransactionFilter(kinds: [.refund])).count == 1)
        #expect(try w.store.transactions(matching: TransactionFilter(kinds: [.transfer])).count == 1)
        #expect(try w.store.transactions(matching: TransactionFilter(kinds: [.sharedExpense])).count == 1)

        let cashTx = try w.store.transactions(matching: TransactionFilter(accountIDs: [f.cash.id]))
        #expect(cashTx.count == 4) // 早餐、转账、退款、分账我先付；转账只命中一次
        #expect(cashTx.filter { $0.kind == .transfer }.count == 1)
        let bankTx = try w.store.transactions(matching: TransactionFilter(accountIDs: [f.bank.id]))
        #expect(bankTx.count == 3)
        let either = try w.store.transactions(matching: TransactionFilter(accountIDs: [f.cash.id, f.bank.id]))
        #expect(either.count == 6)
        #expect(Set(either.map(\.logicalID)).count == either.count)

        #expect(try w.store.transactions(matching: TransactionFilter(currencyCode: "AUD")).count == 1)
        #expect(try w.store.transactions(matching: TransactionFilter(currencyCode: "CNY")).count == 6)
        #expect(try w.store.transactions(matching: TransactionFilter(currencyCode: "JPY")).isEmpty)

        let parentFood = try w.store.transactions(matching: TransactionFilter(categoryIDs: [f.food.id]))
        #expect(parentFood.count == 4) // 早餐、AUD 餐饮、退款、分账本人餐饮
        let childBreakfast = try w.store.transactions(matching: TransactionFilter(categoryIDs: [f.breakfast.id]))
        let breakfastTx = try #require(parentFood.first(where: { $0.note == "早餐咖啡" }))
        #expect(Set(childBreakfast.map(\.logicalID)) == Set([f.refund.logicalID, breakfastTx.logicalID]))
        #expect(try w.store.transactions(matching: TransactionFilter(kinds: [.expense], categoryIDs: [f.food.id])).count == 2)

        #expect(try w.store.transactions(matching: TransactionFilter(tagIDs: [f.travelTag.id])).count == 3) // 早餐、AUD lunch、退款（原标签快照）
        #expect(try w.store.transactions(matching: TransactionFilter(tagIDs: [f.travelTag.id, f.workTag.id])).count == 4)
        #expect(try w.store.transactions(matching: TransactionFilter(counterpartyIDs: [f.coffee.id])).count == 3)
        #expect(try w.store.transactions(matching: TransactionFilter(kinds: [.expense], counterpartyIDs: [f.coffee.id, f.bookstore.id])).count == 3)

        let june10to12 = DateRange(start: w.date(2026, 6, 10, 0), end: w.date(2026, 6, 12, 0))
        let ranged = try w.store.transactions(matching: TransactionFilter(occurredAt: june10to12))
        #expect(ranged.compactMap(\.note) == ["超市日用品", "早餐咖啡"]) // 6/10 00:00 包含、6/12 00:00 不包含
        let exactBoundary = try w.store.transactions(matching: TransactionFilter(occurredAt: DateRange(start: w.date(2026, 6, 12, 12), end: w.date(2026, 6, 12, 14))))
        #expect(exactBoundary.compactMap(\.note) == ["AUD lunch"])
        let combined = try w.store.transactions(matching: TransactionFilter(searchText: "咖啡", kinds: [.expense], currencyCode: "CNY", occurredAt: june10to12))
        #expect(combined.compactMap(\.note) == ["早餐咖啡"])
    }

    @Test("金额区间必须先有币种、范围含端点；账户过滤按该账户一端金额；错误区间被拒绝")
    func amountRangeSemantics() async throws {
        let f = try await makeFixture()
        let w = f.w

        let rangeWithin = try w.store.transactions(matching: TransactionFilter(currencyCode: "CNY", amountRange: AmountRangeFilter(minMinor: 2_000, maxMinor: 3_000, currencyCode: "CNY")))
        #expect(rangeWithin.compactMap(\.note).sorted() == ["早餐咖啡", "超市日用品"])
        let inclusive = try w.store.transactions(matching: TransactionFilter(amountRange: AmountRangeFilter(minMinor: 3_000, maxMinor: 3_000, currencyCode: "CNY")))
        #expect(inclusive.compactMap(\.note) == ["超市日用品"])
        let audRange = try w.store.transactions(matching: TransactionFilter(amountRange: AmountRangeFilter(minMinor: 6_500, maxMinor: 7_500, currencyCode: "AUD")))
        #expect(audRange.compactMap(\.note) == ["AUD lunch"])
        #expect(try w.store.transactions(matching: TransactionFilter(currencyCode: "CNY", amountRange: AmountRangeFilter(minMinor: 7_000, maxMinor: 7_000, currencyCode: "CNY"))).isEmpty)

        // 账户端金额：现金在 CNY 500–5,000 内命中早餐(2,500)、转账(5,000)、退款(500)，不命中分账(10,000)。
        let cashRange = try w.store.transactions(matching: TransactionFilter(accountIDs: [f.cash.id], amountRange: AmountRangeFilter(minMinor: 500, maxMinor: 5_000, currencyCode: "CNY")))
        #expect(cashRange.compactMap(\.note).sorted() == ["咖啡退款", "早餐咖啡", "现金存银行"])
        // 同一转账从银行一端看也是 5,000：命中。
        let bankRange = try w.store.transactions(matching: TransactionFilter(accountIDs: [f.bank.id], amountRange: AmountRangeFilter(minMinor: 5_000, maxMinor: 5_000, currencyCode: "CNY")))
        #expect(bankRange.compactMap(\.note) == ["现金存银行"])

        let currencyMismatch = TransactionFilter(currencyCode: "USD", amountRange: AmountRangeFilter(minMinor: 0, maxMinor: 100, currencyCode: "CNY"))
        #expect(throws: BillQueryError.self) {
            _ = try w.store.transactions(matching: currencyMismatch)
        }
        #expect(throws: BillQueryError.self) {
            _ = try w.store.transactions(matching: TransactionFilter(amountRange: AmountRangeFilter(minMinor: 5_000, maxMinor: 1_000, currencyCode: "CNY")))
        }
        #expect(throws: BillQueryError.invalidDateRange) {
            _ = try w.store.transactions(matching: TransactionFilter(occurredAt: DateRange(start: w.date(2026, 6, 2), end: w.date(2026, 6, 1))))
        }
        #expect(throws: BillQueryError.unsupportedCurrency("XXX")) {
            _ = try w.store.transactions(matching: TransactionFilter(amountRange: AmountRangeFilter(minMinor: 0, maxMinor: 100, currencyCode: "XXX")))
        }
        await #expect(throws: BillQueryError.unsupportedCurrency("XXX")) {
            _ = try w.store.transactions(matching: TransactionFilter(currencyCode: "XXX"))
        }
    }

    @Test("空账本查询与清空过滤：无数据返回空结果、不除零；筛选金额与过滤后的币种汇总一致")
    func emptyAndFilteredSummaries() async throws {
        let emptyWorld = try await makeM1World()
        let empty = try emptyWorld.store.queryTransactions(.all)
        #expect(empty.totalCount == 0)
        #expect(empty.currencySummaries.isEmpty)
        #expect(empty.groups.isEmpty)

        let f = try await makeFixture()
        let filtered = try f.w.store.queryTransactions(TransactionFilter(currencyCode: "AUD"))
        #expect(filtered.currencySummaries.count == 1)
        #expect(filtered.currencySummaries.first?.currencyCode == "AUD")
        #expect(filtered.currencySummaries.first?.netExpenseMinor == 7_000)
        #expect(filtered.currencySummaries.first?.balanceMinor == -7_000)
        let clear = try f.w.store.queryTransactions(.all)
        #expect(clear.totalCount == 7)
        #expect(clear.currencySummaries.count == 2)
    }
}
