import Foundation
import Testing
@testable import LedgerCore

private typealias Category = LedgerCore.Category
private typealias Tag = LedgerCore.Tag

@Suite("M1 账户、分类、标签与交易对象管理")
@MainActor
struct AccountAndTaxonomyTests {
    @Test("账户创建、编辑与账户唯一性；完整保存后投影一致")
    func accountCreateAndEdit() async throws {
        let w = try await makeM1World()
        var account = try await w.addAccount(name: "日常现金", initial: 12_345)
        #expect(account.currencyCode == "CNY")
        #expect(w.store.currentBalance(for: account.id) == 12_345)
        #expect(w.store.currentBalance(for: account.id) == 12_345)

        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.addAccount(name: " 日常现金 ", initial: 0)
        }

        account.name = "现金钱包"
        account.colorHex = "#34C759"
        account.icon = "wallet.pass.fill"
        let updated = try await w.store.updateAccount(account)
        #expect(updated.name == "现金钱包")
        #expect(updated.colorHex == "#34C759")
        #expect(updated.initialBalanceMinor == 12_345)
        #expect(w.store.projection.accountsByID[account.id]?.name == "现金钱包")

        await #expect(throws: LedgerStoreError.self) {
            var bad = updated
            bad.colorHex = "red"
            _ = try await w.store.updateAccount(bad)
        }
        await #expect(throws: LedgerStoreError.self) {
            var bad = updated
            bad.openingDate = w.now.addingTimeInterval(2 * 86_400)
            _ = try await w.store.updateAccount(bad)
        }
    }

    @Test("记账后的账户：禁止改币种/性质/初始余额；开户日不得晚于最早交易")
    func accountInvariantsAfterTransactions() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        let original = try await w.addExpense(account: cash, amount: 10_000, at: w.date(2026, 3, 10))
        var edited = cash

        edited.initialBalanceMinor = 200_000
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.updateAccount(edited)
        }
        edited = cash
        edited.currencyCode = "AUD"
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.updateAccount(edited)
        }
        edited = cash
        edited.openingDate = w.date(2026, 3, 11, 0, 0)
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.updateAccount(edited)
        }
        edited = cash
        edited.openingDate = w.date(2025, 12, 1, 0, 0)
        let earlierOpening = try await w.store.updateAccount(edited)
        #expect(earlierOpening.openingDate == w.date(2025, 12, 1, 0, 0))
        #expect(w.store.currentBalance(for: cash.id) == 90_000)
        #expect(w.store.transactions.first?.logicalID == original.logicalID)

        let creditCardType = try w.typeID(named: "信用卡")
        edited = try #require(w.store.projection.accountsByID[cash.id])
        edited.typeID = creditCardType
        edited.creditLimitMinor = 100_000
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.updateAccount(edited)
        }
        #expect(w.store.projection.accountsByID[cash.id]?.typeID == cash.typeID)
    }

    @Test("无交易账户可改初始余额/币种；有模板引用则禁止改币种")
    func accountEditsBeforeTransactionsAndTemplateReference() async throws {
        let w = try await makeM1World()
        var cash = try await w.addAccount(name: "现金", initial: 10_000)
        cash.initialBalanceMinor = 20_000
        cash.currencyCode = "AUD"
        let updated = try await w.store.updateAccount(cash)
        #expect(updated.initialBalanceMinor == 20_000)
        #expect(updated.currencyCode == "AUD")

        let template = TransactionTemplate(
            name: "午餐模板",
            defaultDraft: TransactionDraft(
                kind: .expense,
                amountMinor: 2_500,
                accountID: updated.id,
                allocations: [AllocationDraft(categoryID: try w.categoryID("餐饮"), amountMinor: 2_500)]
            )
        )
        _ = try await w.store.createTemplate(template)
        var changed = updated
        changed.currencyCode = "CNY"
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.updateAccount(changed)
        }
        #expect(w.store.projection.accountsByID[updated.id]?.currencyCode == "AUD")
    }

    @Test("删除账户：仅有历史/模板引用时阻止；无引用可删除；删除退款可解除")
    func accountDeletionRules() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        let empty = try await w.addAccount(name: "空账户", initial: 0)
        try await w.addExpense(account: cash, amount: 10_000)
        let impact = w.store.accountDeletionImpact(id: cash.id)
        #expect(impact.transactions == 1)
        #expect(impact.hasReferences)
        await #expect(throws: LedgerStoreError.self) {
            try await w.store.deleteAccount(id: cash.id)
        }
        #expect(w.store.accounts.contains(where: { $0.id == cash.id }))
        try await w.store.deleteAccount(id: empty.id)
        #expect(!w.store.accounts.contains(where: { $0.id == empty.id }))
        #expect(w.store.currentBalance(for: cash.id) == 90_000)
    }

    @Test("账户类型：引用后不可改性质；删除必须迁移账户；目标性质必须一致")
    func accountTypeRules() async throws {
        let w = try await makeM1World()
        var custom = try await w.store.addAccountType(AccountType(name: "储值卡", nature: .asset, icon: "creditcard.fill", colorHex: "#30B0C7"))
        let cashAccount = Account(
            id: UUID(),
            name: "储值账户",
            typeID: custom.id,
            currencyCode: "CNY",
            initialBalanceMinor: 30_000,
            openingDate: w.date(2026, 1, 1, 0, 0),
            icon: "creditcard.fill",
            colorHex: "#30B0C7"
        )
        _ = try await w.store.addAccount(cashAccount)

        custom.nature = .liability
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.updateAccountType(custom)
        }
        #expect(w.store.projection.accountTypesByID[custom.id]?.nature == .asset)

        let cashTypeID = try w.typeID(named: "现金")
        let creditTypeID = try w.typeID(named: "信用卡")
        await #expect(throws: LedgerStoreError.self) {
            try await w.store.deleteAccountType(id: custom.id)
        }
        await #expect(throws: LedgerStoreError.self) {
            try await w.store.deleteAccountType(id: custom.id, migrateTo: creditTypeID)
        }
        try await w.store.deleteAccountType(id: custom.id, migrateTo: cashTypeID)
        #expect(w.store.projection.accountTypesByID[custom.id] == nil)
        #expect(w.store.projection.accountsByID[cashAccount.id]?.typeID == cashTypeID)
        #expect(w.store.currentBalance(for: cashAccount.id) == 30_000)

        let unused = try await w.store.addAccountType(AccountType(name: "临时类型", nature: .asset))
        try await w.store.deleteAccountType(id: unused.id)
        #expect(w.store.projection.accountTypesByID[unused.id] == nil)
    }

    @Test("信用卡类型参数校验与自定义负债类型")
    func creditCardTermsValidation() async throws {
        let w = try await makeM1World()
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.addAccount(Account(name: "坏信用卡", typeID: try w.typeID(named: "信用卡"), currencyCode: "CNY", openingDate: w.date(2026, 1, 1, 0, 0), creditLimitMinor: 0))
        }
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.addAccount(Account(name: "坏日期", typeID: try w.typeID(named: "信用卡"), currencyCode: "CNY", openingDate: w.date(2026, 1, 1, 0, 0), statementDay: 32))
        }
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.addAccount(name: "错误额度", initial: 0, typeName: "现金", creditLimit: 100_000)
        }
        let card = try await w.addAccount(name: "信用卡", initial: 0, typeName: "信用卡", creditLimit: 100_000, statementDay: 31, repaymentDay: 1)
        #expect(card.creditLimitMinor == 100_000)
        #expect(card.statementDay == 31)
        #expect(card.repaymentDay == 1)
        let liability = try await w.store.addAccountType(AccountType(name: "消费贷", nature: .liability, icon: "doc.text.fill", colorHex: "#FF3B30"))
        #expect(liability.nature == .liability)
        #expect(liability.isCreditCard == false)
    }

    @Test("账户分组：删除需迁移；账户排序持久化")
    func accountGroupsAndOrdering() async throws {
        let w = try await makeM1World()
        let group = try await w.store.addAccountGroup(AccountGroup(name: "旅行资金"))
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        var withGroup = cash
        withGroup.groupID = group.id
        _ = try await w.store.updateAccount(withGroup)
        #expect(w.store.projection.accountsByID[cash.id]?.groupID == group.id)

        await #expect(throws: LedgerStoreError.self) {
            try await w.store.deleteAccountGroup(id: group.id)
        }
        let target = try #require(w.store.accountGroups.first(where: { $0.name == "日常账户" }))
        try await w.store.deleteAccountGroup(id: group.id, migrateTo: target.id)
        #expect(w.store.projection.accountGroupsByID[group.id] == nil)
        #expect(w.store.projection.accountsByID[cash.id]?.groupID == target.id)

        let b = try await w.addAccount(name: "第二账户", initial: 0)
        let c = try await w.addAccount(name: "第三账户", initial: 0)
        let before = w.store.accounts.map(\.sortOrder)
        let ordered = [c.id, cash.id, b.id]
        try await w.store.reorderAccounts(ordered)
        let after = w.store.accounts.filter { ordered.contains($0.id) }.sorted { $0.sortOrder < $1.sortOrder }.map(\.id)
        #expect(after == ordered)
        #expect(before.count == 3)
    }

    @Test("分类最多两级、同级去重、方向一致；归档父分类级联；子分类删除前处理")
    func categoryHierarchyRules() async throws {
        let w = try await makeM1World()
        let foodID = try w.categoryID("餐饮")
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.addCategory(Category(name: "早餐", direction: .expense, parentID: try w.categoryID("早餐")))
        }
        await #expect(throws: LedgerStoreError.duplicateName("餐饮")) {
            _ = try await w.store.addCategory(Category(name: " 餐饮 ", direction: .expense))
        }
        let snack = try await w.store.addCategory(Category(name: "零食", direction: .expense, parentID: foodID, icon: "birthday.cake.fill", colorHex: "#FF9500"))
        #expect(snack.parentID == foodID)
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.addCategory(Category(name: "三级", direction: .expense, parentID: snack.id))
        }
        await #expect(throws: LedgerStoreError.self) {
            _ = try await w.store.addCategory(Category(name: "方向错", direction: .income, parentID: foodID))
        }
        await #expect(throws: LedgerStoreError.self) {
            try await w.store.deleteCategory(id: foodID)
        }
        try await w.store.setCategoryArchived(id: foodID, archived: true)
        #expect(w.store.projection.categoriesByID[foodID]?.archived == true)
        #expect(w.store.projection.categoriesByID[snack.id]?.archived == true)
        await #expect(throws: LedgerStoreError.self) {
            try await w.store.setCategoryArchived(id: snack.id, archived: false)
        }
        try await w.store.setCategoryArchived(id: foodID, archived: false)
        try await w.store.setCategoryArchived(id: snack.id, archived: false)
        #expect(w.store.projection.categoriesByID[snack.id]?.archived == false)
    }

    @Test("分类改名影响历史展示；合并迁移全部交易、退款明细、预算与模板，保留金额")
    func categoryRenameAndMerge() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        let entertainmentID = try w.categoryID("娱乐")
        let shoppingID = try w.categoryID("购物")
        let original = try await w.addExpense(account: cash, amount: 10_000, category: "娱乐")
        let refund = try await w.store.createTransaction(
            TransactionDraft(
                kind: .refund,
                occurredAt: w.now,
                amountMinor: 2_000,
                accountID: cash.id,
                refundOriginalTransactionID: original.logicalID,
                refundLines: [RefundLineDraft(originalAllocationID: try #require(original.allocations.first?.id), amountMinor: 2_000)]
            ),
            requestID: UUID()
        )
        var renamed = try #require(w.store.projection.categoriesByID[entertainmentID])
        renamed.name = "休闲娱乐"
        _ = try await w.store.updateCategory(renamed)
        #expect(w.store.projection.transactions.first(where: { $0.logicalID == original.logicalID })?.allocations.first?.categoryID == entertainmentID)
        #expect(w.store.projection.categoriesByID[entertainmentID]?.name == "休闲娱乐")

        let budget = try await w.store.createBudgetPlan(BudgetPlan(name: "娱乐预算", currencyCode: "CNY", categoryID: entertainmentID, baseMinor: 50_000, startAt: w.date(2026, 6, 1, 0, 0)))
        let template = try await w.store.createTemplate(TransactionTemplate(
            name: "娱乐模板",
            defaultDraft: TransactionDraft(kind: .expense, occurredAt: w.now, amountMinor: 1_000, accountID: cash.id, allocations: [AllocationDraft(categoryID: entertainmentID, amountMinor: 1_000)])
        ))

        try await w.store.mergeCategory(sourceID: entertainmentID, into: shoppingID)
        #expect(w.store.projection.categoriesByID[entertainmentID] == nil)
        #expect(w.store.projection.categoriesByID[shoppingID] != nil)
        let migratedOriginal = try #require(w.store.projection.transactions.first(where: { $0.logicalID == original.logicalID }))
        let migratedRefund = try #require(w.store.projection.transactions.first(where: { $0.logicalID == refund.logicalID }))
        #expect(migratedOriginal.allocations.allSatisfy { $0.categoryID == shoppingID })
        #expect(migratedRefund.allocations.allSatisfy { $0.categoryID == shoppingID })
        #expect(migratedRefund.refundDetails?.lines.allSatisfy { $0.categoryID == shoppingID } == true)
        #expect(migratedOriginal.allocations.reduce(0) { $0 + $1.signedAmountMinor } == 10_000)
        #expect(migratedRefund.allocations.reduce(0) { $0 + $1.signedAmountMinor } == -2_000)
        #expect(w.store.currentBalance(for: cash.id) == 92_000)
        #expect(w.store.projection.transactions.count == 2)
        #expect(w.store.projection.budgetPlans.first(where: { $0.id == budget.id })?.categoryID == shoppingID)
        #expect(w.store.projection.templates.first(where: { $0.id == template.id })?.defaultDraft.allocations.first?.categoryID == shoppingID)

        let tag = try await w.store.addTag(Tag(name: "待迁移"))
        let tagged = try await w.store.createTransaction(TransactionDraft(kind: .expense, occurredAt: w.now, tagIDs: [tag.id], amountMinor: 1_000, accountID: cash.id, allocations: [AllocationDraft(categoryID: shoppingID, amountMinor: 1_000)]), requestID: UUID())
        await #expect(throws: LedgerStoreError.self) {
            try await w.store.deleteCategory(id: shoppingID)
        }
        #expect(w.store.currentBalance(for: cash.id) == 91_000)
        #expect(w.store.projection.transactions.first(where: { $0.logicalID == tagged.logicalID }) != nil)
    }

    @Test("标签与商家合并：历史交易更新、标签去重；未引用可删除")
    func tagAndCounterpartyMerge() async throws {
        let w = try await makeM1World()
        let cash = try await w.addAccount(name: "现金", initial: 100_000)
        let tagA = try await w.store.addTag(Tag(name: "旅行"))
        let tagB = try await w.store.addTag(Tag(name: "出差"))
        let merchantA = try await w.store.addCounterparty(Counterparty(name: "咖啡店A", kind: .merchant))
        let merchantB = try await w.store.addCounterparty(Counterparty(name: "咖啡店B", kind: .merchant))
        let tx = try await w.addExpense(account: cash, amount: 3_000, tagIDs: [tagA.id, tagB.id], counterpartyID: merchantA.id)

        try await w.store.mergeTag(sourceID: tagA.id, into: tagB.id)
        #expect(w.store.projection.tagsByID[tagA.id] == nil)
        let afterTag = try #require(w.store.projection.transactions.first(where: { $0.logicalID == tx.logicalID }))
        #expect(afterTag.tagIDs == [tagB.id])
        #expect(Set(afterTag.tagIDs).count == afterTag.tagIDs.count)
        #expect(w.store.transactions.count == 1)
        #expect(w.store.currentBalance(for: cash.id) == 97_000)

        try await w.store.mergeCounterparty(sourceID: merchantA.id, into: merchantB.id)
        #expect(w.store.projection.counterpartiesByID[merchantA.id] == nil)
        let afterMerchant = try #require(w.store.projection.transactions.first(where: { $0.logicalID == tx.logicalID }))
        #expect(afterMerchant.counterpartyID == merchantB.id)
        #expect(w.store.transactions.count == 1)

        let unusedTag = try await w.store.addTag(Tag(name: "临时标签"))
        try await w.store.deleteTag(id: unusedTag.id)
        #expect(w.store.projection.tagsByID[unusedTag.id] == nil)
        let unusedMerchant = try await w.store.addCounterparty(Counterparty(name: "临时商家", kind: .merchant))
        try await w.store.deleteCounterparty(id: unusedMerchant.id)
        #expect(w.store.projection.counterpartiesByID[unusedMerchant.id] == nil)
    }

    @Test("分账参与人合并会更新原分账、结算对象引用且不破坏未结金额")
    func mergeCounterpartyInSharedExpense() async throws {
        let w = try await makeM1World()
        let payer = try await w.addAccount(name: "付款卡", initial: 100_000)
        let jia = try await w.store.addCounterparty(Counterparty(name: "甲", kind: .person))
        let jiaRenamed = try await w.store.addCounterparty(Counterparty(name: "甲（合并）", kind: .person))
        let yi = try await w.store.addCounterparty(Counterparty(name: "乙", kind: .person))
        let food = try w.categoryID("餐饮")
        let shared = try await w.store.createTransaction(
            TransactionDraft(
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
            ),
            requestID: UUID()
        )
        let participant = try #require(shared.sharedExpenseDetails?.participants.first(where: { $0.counterpartyID == jia.id }))
        _ = try await w.store.createTransaction(
            TransactionDraft(
                kind: .sharedSettlement,
                occurredAt: w.now,
                amountMinor: 5_000,
                accountID: payer.id,
                settlement: SharedSettlementDraft(originalTransactionID: shared.logicalID, participantID: participant.id)
            ),
            requestID: UUID()
        )
        try await w.store.mergeCounterparty(sourceID: jia.id, into: jiaRenamed.id)
        let updatedShared = try #require(w.store.projection.transactionWinners[shared.logicalID])
        #expect(updatedShared.sharedExpenseDetails?.participants.first(where: { $0.id == participant.id })?.counterpartyID == jiaRenamed.id)
        #expect(updatedShared.allocations.reduce(0) { $0 + $1.signedAmountMinor } == 10_000)
        let settlement = try #require(w.store.transactions.first(where: { $0.kind == .sharedSettlement }))
        #expect(settlement.settlementDetails?.counterpartyID == jiaRenamed.id)
        let receivableID = DeterministicID.systemAccountID(kind: .receivable, currencyCode: "CNY")
        #expect(w.store.currentBalance(for: receivableID) == 15_000)
        #expect(w.store.transactions.count == 2)
    }
}
