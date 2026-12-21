import Foundation
import LedgerCore

// MARK: - Refund remaining

struct TxRefundRemaining: Identifiable, Equatable {
    var id: UUID { allocationID }
    let allocationID: UUID
    let categoryID: UUID
    let originalMinor: Int64
    let refundedMinor: Int64

    var remainingMinor: Int64 {
        max(0, originalMinor - refundedMinor)
    }
}

/// 退款可退额展示口径：直接复用 `TransactionValidator.linkedRefunds` 与退款明细里的 allocation 链接，
/// 不另做一套账务判断；最终上限仍由 `LedgerStore` 校验。
enum TxRefundMath {
    static func originalPositiveAllocations(_ original: TransactionAggregate) -> [Allocation] {
        original.allocations.filter { $0.signedAmountMinor > 0 }
    }

    static func linkedRefunds(for originalID: UUID, in transactions: [TransactionAggregate]) -> [TransactionAggregate] {
        TransactionValidator.linkedRefunds(for: originalID, in: transactions)
    }

    static func remaining(for original: TransactionAggregate, in transactions: [TransactionAggregate]) -> [TxRefundRemaining] {
        let refunds = linkedRefunds(for: original.logicalID, in: transactions)
        var refunded: [UUID: Int64] = [:]
        for refund in refunds {
            for line in refund.refundDetails?.lines ?? [] {
                refunded[line.originalAllocationID] = (refunded[line.originalAllocationID] ?? 0) &+ line.amountMinor
            }
        }
        return originalPositiveAllocations(original).map { allocation in
            TxRefundRemaining(
                allocationID: allocation.id,
                categoryID: allocation.categoryID,
                originalMinor: allocation.signedAmountMinor,
                refundedMinor: refunded[allocation.id] ?? 0
            )
        }
    }

    static func totalRefunded(for original: TransactionAggregate, in transactions: [TransactionAggregate]) -> Int64 {
        remaining(for: original, in: transactions).reduce(Int64(0)) { $0 &+ $1.refundedMinor }
    }

    static func totalRemaining(for original: TransactionAggregate, in transactions: [TransactionAggregate]) -> Int64 {
        remaining(for: original, in: transactions).reduce(Int64(0)) { $0 &+ $1.remainingMinor }
    }

    static func isFullyRefunded(for original: TransactionAggregate, in transactions: [TransactionAggregate]) -> Bool {
        let list = remaining(for: original, in: transactions)
        return !list.isEmpty && list.allSatisfy { $0.remainingMinor == 0 }
    }
}

// MARK: - Shared-expense outstanding

struct TxShareOutstanding: Identifiable, Equatable {
    var id: UUID { participant.id }
    let participant: ShareParticipant
    let settledMinor: Int64

    var outstandingMinor: Int64 {
        max(0, participant.allocatedMinor - settledMinor)
    }
}

/// 分账未结额展示口径：与 `TransactionValidator.buildSettlement` 一致。
enum TxShareMath {
    static func linkedSettlements(for originalID: UUID, in transactions: [TransactionAggregate]) -> [TransactionAggregate] {
        TransactionValidator.linkedSettlements(for: originalID, in: transactions)
    }

    /// “我先付”：按参与人列出已结算与未结额；其他付款方式返回空数组。
    static func participantOutstanding(for original: TransactionAggregate, in transactions: [TransactionAggregate]) -> [TxShareOutstanding] {
        guard let shared = original.sharedExpenseDetails, shared.payerKind == .iPaid else { return [] }
        let settlements = linkedSettlements(for: original.logicalID, in: transactions).filter { $0.sharedExpenseDetails == nil && $0.settlementDetails != nil }
        return shared.participants.map { participant in
            var settled: Int64 = 0
            for settlement in settlements where settlement.settlementDetails?.participantID == participant.id {
                settled = settled &+ (settlement.settlementDetails?.amountMinor ?? 0)
            }
            return TxShareOutstanding(participant: participant, settledMinor: settled)
        }
    }

    /// “别人先付”：本人应还垫付联系人的未结额。
    static func otherPaidOutstanding(for original: TransactionAggregate, in transactions: [TransactionAggregate]) -> Int64 {
        guard let shared = original.sharedExpenseDetails, shared.payerKind == .otherPaid else { return 0 }
        let settlements = linkedSettlements(for: original.logicalID, in: transactions)
        var settled: Int64 = 0
        for settlement in settlements {
            settled = settled &+ (settlement.settlementDetails?.amountMinor ?? 0)
        }
        return max(0, shared.ownMinor - settled)
    }

    static func totalOutstanding(for original: TransactionAggregate, in transactions: [TransactionAggregate]) -> Int64 {
        guard let shared = original.sharedExpenseDetails else { return 0 }
        switch shared.payerKind {
        case .iPaid:
            return participantOutstanding(for: original, in: transactions).reduce(Int64(0)) { $0 &+ $1.outstandingMinor }
        case .otherPaid:
            return otherPaidOutstanding(for: original, in: transactions)
        }
    }
}

// MARK: - Draft reference diagnostics (templates & recurring)

/// 模板/周期规则引用的本地体检，只用于展示“需修复”提示；最终仍由 `LedgerStore` 校验。
@MainActor
enum TxReferenceDiagnostics {
    static func draftIssues(
        _ draft: TransactionDraft,
        store: LedgerStore,
        allowEmptyAmount: Bool
    ) -> [String] {
        var issues: [String] = []
        let accounts = store.projection.accountsByID
        let categories = store.projection.categoriesByID
        let tags = store.projection.tagsByID
        let counterparties = store.projection.counterpartiesByID

        func checkAccount(_ id: UUID?, label: String) {
            guard let id else {
                if draft.kind == .expense || draft.kind == .income || draft.kind == .transfer {
                    issues.append("未选择\(label)")
                }
                return
            }
            guard let account = accounts[id] else {
                issues.append("\(label)不存在")
                return
            }
            if account.isSystem { issues.append("\(label)“\(account.name)”是系统分账账户，不能使用") }
            if account.isArchived { issues.append("\(label)“\(account.name)”已归档") }
        }

        checkAccount(draft.accountID, label: draft.kind == .transfer ? "转出账户" : (draft.kind == .sharedExpense ? "付款账户" : "账户"))
        if draft.kind == .transfer {
            if draft.targetAccountID == nil {
                issues.append("未选择转入账户")
            } else {
                checkAccount(draft.targetAccountID, label: "转入账户")
                if let src = draft.accountID, let dst = draft.targetAccountID, src == dst {
                    issues.append("转出与转入账户不能相同")
                }
            }
        }
        if draft.kind == .transfer, let fee = draft.fee, let feeAccountID = fee.accountID {
            checkAccount(feeAccountID, label: "手续费账户")
            if let cat = fee.categoryID {
                if let category = categories[cat] {
                    if category.direction != .expense { issues.append("手续费分类必须是支出分类") }
                    if category.archived { issues.append("手续费分类“\(category.name)”已归档") }
                } else {
                    issues.append("手续费分类不存在")
                }
            }
        }
        if draft.kind == .expense || draft.kind == .income || (draft.kind == .sharedExpense && draft.sharedExpense?.payerKind == .iPaid) {
            let direction: CategoryDirection = draft.kind == .income ? .income : .expense
            if draft.kind != .sharedExpense || draft.amountMinor != nil {
                if draft.allocations.isEmpty {
                    issues.append("至少需要选择一个\(direction.title)分类")
                }
            }
            for item in draft.allocations {
                guard let categoryID = item.categoryID else {
                    issues.append("存在未选择分类的明细")
                    continue
                }
                guard let category = categories[categoryID] else {
                    issues.append("引用的分类不存在")
                    continue
                }
                if category.direction != direction {
                    issues.append("分类“\(category.name)”不是\(direction.title)分类")
                }
                if category.archived {
                    issues.append("分类“\(category.name)”已归档")
                }
            }
        }
        for tagID in draft.tagIDs {
            guard let tag = tags[tagID] else {
                issues.append("引用的标签不存在")
                continue
            }
            if tag.archived { issues.append("标签“\(tag.name)”已归档") }
        }
        if let cp = draft.counterpartyID {
            if let counterparty = counterparties[cp] {
                if counterparty.archived { issues.append("交易对象“\(counterparty.name)”已归档") }
            } else {
                issues.append("引用的商家或交易对象不存在")
            }
        }
        if draft.kind == .transfer {
            if let src = draft.accountID, let dst = draft.targetAccountID,
               let source = accounts[src], let target = accounts[dst],
               source.currencyCode == target.currencyCode,
               let a = draft.amountMinor, let b = draft.targetAmountMinor, a != b {
                issues.append("同币种转账两端金额必须相等")
            }
            if (!allowEmptyAmount) && (draft.targetAmountMinor ?? 0) <= 0 {
                issues.append("未填写转入金额")
            }
        }
        if (!allowEmptyAmount) && (draft.amountMinor ?? 0) <= 0 {
            issues.append("未填写金额")
        }
        if draft.kind == .expense || draft.kind == .income, let amount = draft.amountMinor {
            let amounts = draft.allocations.compactMap(\.amountMinor)
            if amounts.count == draft.allocations.count {
                let sum = amounts.reduce(Int64(0)) { $0 &+ $1 }
                if sum != amount { issues.append("分类明细合计与总金额不一致") }
            }
        }
        return issues
    }
}
