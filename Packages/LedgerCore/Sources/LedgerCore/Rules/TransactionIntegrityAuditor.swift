import Foundation

public struct TransactionIntegrityAuditResult: Sendable {
    public var validTransactions: [TransactionAggregate]
    public var invalidIDs: Set<UUID>
    public var issues: [ProjectionIntegrityIssue]

    public init(validTransactions: [TransactionAggregate], invalidIDs: Set<UUID>, issues: [ProjectionIntegrityIssue]) {
        self.validTransactions = validTransactions
        self.invalidIDs = invalidIDs
        self.issues = issues
    }
}

/// 针对“已持久化/同步/导入后的完整聚合”的只读完整性审计。
///
/// 与 TransactionValidator（写入草稿校验）互补：这里不因为账户/分类已归档而拒绝历史交易，
/// 但检查引用是否存在、资金腿与详情是否一致、退款/结算累计是否越界；任何异常交易不进入余额。
public enum TransactionIntegrityAuditor {
    private struct Context {
        let accounts: [UUID: Account]
        let categories: [UUID: Category]
        let tags: [UUID: Tag]
        let counterparties: [UUID: Counterparty]
        let now: Date
        let all: [UUID: TransactionAggregate]
    }

    public static func audit(
        candidates: [TransactionAggregate],
        accounts: [Account],
        accountTypes: [AccountType],
        categories: [Category],
        tags: [Tag],
        counterparties: [Counterparty],
        now: Date
    ) -> TransactionIntegrityAuditResult {
        let ctx = Context(
            accounts: Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) }),
            categories: Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) }),
            tags: Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0) }),
            counterparties: Dictionary(uniqueKeysWithValues: counterparties.map { ($0.id, $0) }),
            now: now,
            all: Dictionary(candidates.map { ($0.logicalID, $0) }, uniquingKeysWith: { first, _ in first })
        )

        var messages: [UUID: [String]] = [:]
        var invalid: Set<UUID> = []

        func reject(_ id: UUID, _ message: String) {
            invalid.insert(id)
            if !(messages[id]?.contains(message) ?? false) {
                messages[id, default: []].append(message)
            }
        }

        // 1) 每笔聚合自身结构。
        for transaction in candidates {
            let findings = baseMessages(transaction, context: ctx)
            if !findings.isEmpty {
                invalid.insert(transaction.logicalID)
                messages[transaction.logicalID, default: []].append(contentsOf: findings)
            }
        }

        // 2) occurrence key 全局唯一：同一 key 只允许一笔有效交易。
        let withOccurrence = candidates.filter { !invalid.contains($0.logicalID) && $0.occurrenceKey != nil }
        let groupedByOccurrence = Dictionary(grouping: withOccurrence) { $0.occurrenceKey! }
        for (key, group) in groupedByOccurrence where group.count > 1 {
            let ordered = group.sorted {
                if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                return $0.logicalID.uuidString < $1.logicalID.uuidString
            }
            for duplicate in ordered.dropFirst() {
                reject(duplicate.logicalID, "重复的周期 occurrence key：\(key)；仅最早一笔有效")
            }
        }

        // 3) 原交易非法时，关联退款/结算一并排除，不做半套投影。
        for transaction in candidates where !invalid.contains(transaction.logicalID) {
            if transaction.kind == .refund, let originalID = transaction.refundDetails?.originalTransactionID,
               invalid.contains(originalID) || ctx.all[originalID] == nil {
                reject(transaction.logicalID, "原交易缺失或当前非法，退款/冲回暂不生效")
            }
            if transaction.kind == .sharedSettlement, let originalID = transaction.settlementDetails?.originalTransactionID,
               invalid.contains(originalID) || ctx.all[originalID] == nil {
                reject(transaction.logicalID, "原分账缺失或当前非法，结算暂不生效")
            }
        }

        // 4) 退款累计上限：按发生时间与稳定 ID 顺序分配可退额；越界退款整笔不生效。
        let refundsByOriginal = Dictionary(grouping: candidates.filter { $0.kind == .refund }, by: {
            $0.refundDetails?.originalTransactionID ?? UUID()
        })
        for (originalID, refunds) in refundsByOriginal {
            guard let original = ctx.all[originalID], !invalid.contains(originalID),
                  original.kind == .expense || original.kind == .income else { continue }
            var remaining: [UUID: Int64] = [:]
            for allocation in original.allocations where allocation.signedAmountMinor > 0 {
                remaining[allocation.id] = allocation.signedAmountMinor
            }
            let ordered = refunds.sorted {
                if $0.occurredAt != $1.occurredAt { return $0.occurredAt < $1.occurredAt }
                return $0.logicalID.uuidString < $1.logicalID.uuidString
            }
            for refund in ordered where !invalid.contains(refund.logicalID) {
                guard let details = refund.refundDetails else { continue }
                var working = remaining
                var ok = true
                var problem = ""
                var seen: Set<UUID> = []
                for line in details.lines {
                    if seen.contains(line.originalAllocationID) {
                        ok = false; problem = "退款明细重复引用同一原分类分配"; break
                    }
                    seen.insert(line.originalAllocationID)
                    guard let available = working[line.originalAllocationID], line.amountMinor > 0 else {
                        ok = false; problem = "退款引用的原分类分配不存在或金额非法"; break
                    }
                    if line.amountMinor > available {
                        ok = false
                        problem = "退款累计超过原分类可退金额（剩余 \(CurrencyCatalog.decimalString(minor: available, currencyCode: refund.primaryCurrencyCode))）"
                        break
                    }
                    working[line.originalAllocationID] = available - line.amountMinor
                }
                if ok {
                    remaining = working
                } else {
                    reject(refund.logicalID, problem.isEmpty ? "退款累计超过原交易可退金额" : problem)
                }
            }
        }

        // 5) 分账结算累计上限：按发生时间与稳定 ID 顺序校验。
        let settlementsByOriginal = Dictionary(grouping: candidates.filter { $0.kind == .sharedSettlement }, by: {
            $0.settlementDetails?.originalTransactionID ?? UUID()
        })
        for (originalID, settlements) in settlementsByOriginal {
            guard let original = ctx.all[originalID], !invalid.contains(originalID),
                  original.kind == .sharedExpense, let shared = original.sharedExpenseDetails else { continue }
            var remainingByParticipant: [UUID: Int64] = [:]
            for participant in shared.participants {
                remainingByParticipant[participant.id] = participant.allocatedMinor
            }
            var remainingOwn = shared.ownMinor
            let ordered = settlements.sorted {
                if $0.occurredAt != $1.occurredAt { return $0.occurredAt < $1.occurredAt }
                return $0.logicalID.uuidString < $1.logicalID.uuidString
            }
            for settlement in ordered where !invalid.contains(settlement.logicalID) {
                guard let details = settlement.settlementDetails, details.amountMinor > 0 else { continue }
                switch shared.payerKind {
                case .iPaid:
                    guard let pid = details.participantID, let available = remainingByParticipant[pid] else {
                        reject(settlement.logicalID, "结算对应的分账参与人不存在")
                        continue
                    }
                    if details.amountMinor > available {
                        reject(settlement.logicalID, "结算累计超过参与人未结金额（剩余 \(CurrencyCatalog.decimalString(minor: available, currencyCode: shared.currencyCode))）")
                    } else {
                        remainingByParticipant[pid] = available - details.amountMinor
                    }
                case .otherPaid:
                    if details.amountMinor > remainingOwn {
                        reject(settlement.logicalID, "结算累计超过本人应付未结金额（剩余 \(CurrencyCatalog.decimalString(minor: remainingOwn, currencyCode: shared.currencyCode))）")
                    } else {
                        remainingOwn -= details.amountMinor
                    }
                }
            }
        }

        // 6) 上一步新增的非法原交易（理论上不存在）再次影响关联项，保持封闭。
        for transaction in candidates where !invalid.contains(transaction.logicalID) {
            if transaction.kind == .refund, let originalID = transaction.refundDetails?.originalTransactionID,
               invalid.contains(originalID) {
                reject(transaction.logicalID, "原交易当前非法，退款/冲回暂不生效")
            }
            if transaction.kind == .sharedSettlement, let originalID = transaction.settlementDetails?.originalTransactionID,
               invalid.contains(originalID) {
                reject(transaction.logicalID, "原分账当前非法，结算暂不生效")
            }
        }

        let valid = candidates.filter { !invalid.contains($0.logicalID) }.sorted(by: LedgerProjection.transactionSort)
        let issues = invalid.sorted { $0.uuidString < $1.uuidString }.map { id in
            ProjectionIntegrityIssue(
                id: "transaction-invalid-\(id.uuidString.lowercased())",
                logicalID: id,
                entityType: .transaction,
                message: (messages[id] ?? ["交易数据不完整"]).joined(separator: "；")
            )
        }
        return TransactionIntegrityAuditResult(validTransactions: valid, invalidIDs: invalid, issues: issues)
    }

    // MARK: - Base structural checks

    private static func baseMessages(_ tx: TransactionAggregate, context: Context) -> [String] {
        var findings: [String] = []
        if tx.occurredAt > context.now { findings.append("交易发生时间晚于当前时间") }
        if TimeZone(identifier: tx.eventTimeZoneID) == nil { findings.append("交易时区标识无效") }
        if tx.postings.isEmpty { findings.append("交易没有任何账户变动") }

        var postingAccounts: Set<UUID> = []
        for posting in tx.postings {
            if !postingAccounts.insert(posting.accountID).inserted {
                findings.append("同一账户出现多次资金变动（应合并为一次）")
            }
            guard let account = context.accounts[posting.accountID] else {
                findings.append("账户变动引用的账户不存在")
                continue
            }
            if posting.currencyCode != account.currencyCode {
                findings.append("账户变动币种与账户币种不一致")
            }
            if posting.signedAmountMinor == 0 { findings.append("账户变动金额不能为 0") }
            if account.openingDate > tx.occurredAt {
                findings.append("交易发生时间早于相关账户的开户日期")
            }
        }

        for tagID in tx.tagIDs where context.tags[tagID] == nil {
            findings.append("引用的标签不存在")
        }
        if let counterpartyID = tx.counterpartyID, context.counterparties[counterpartyID] == nil {
            findings.append("引用的商家或联系人不存在")
        }

        switch tx.kind {
        case .expense, .income:
            findings.append(contentsOf: incomeExpenseMessages(tx, context: context))
        case .transfer:
            findings.append(contentsOf: transferMessages(tx, context: context))
        case .refund:
            findings.append(contentsOf: refundMessages(tx, context: context))
        case .adjustment:
            findings.append(contentsOf: adjustmentMessages(tx, context: context))
        case .sharedExpense:
            findings.append(contentsOf: sharedExpenseMessages(tx, context: context))
        case .sharedSettlement:
            findings.append(contentsOf: settlementMessages(tx, context: context))
        }
        return findings
    }

    private static func incomeExpenseMessages(_ tx: TransactionAggregate, context: Context) -> [String] {
        var findings: [String] = []
        guard tx.postings.count == 1, let posting = tx.postings.first else {
            return ["收入/支出必须恰有一个账户资金变动"]
        }
        guard let account = context.accounts[posting.accountID] else { return findings }
        if account.isSystem { findings.append("普通收支不能直接使用系统分账往来账户") }
        let direction: CategoryDirection = tx.kind == .expense ? .expense : .income
        let expectedSign = tx.kind == .expense ? -1 : 1
        if (posting.signedAmountMinor > 0 ? 1 : -1) != expectedSign {
            findings.append("收入/支出的账户变动方向错误")
        }
        guard absSafe(posting.signedAmountMinor) != nil else { return findings + ["金额超出可精确表示范围"] }
        let magnitude = posting.signedAmountMinor == Int64.min ? Int64.max : Swift.abs(posting.signedAmountMinor)
        if tx.allocations.isEmpty { findings.append("收入/支出缺少分类分配") }
        var total: Int64 = 0
        var overflow = false
        for allocation in tx.allocations {
            if allocation.direction != direction { findings.append("分类分配方向与交易类型不一致") }
            if allocation.signedAmountMinor <= 0 { findings.append("收入/支出分类分配金额必须为正") }
            if allocation.currencyCode != account.currencyCode { findings.append("分类分配币种与账户币种不一致") }
            if let category = context.categories[allocation.categoryID] {
                if category.direction != direction { findings.append("分类方向与交易类型不一致") }
            } else {
                findings.append("分类分配引用的分类不存在")
            }
            if let next = addChecked(total, allocation.signedAmountMinor) { total = next } else { overflow = true }
        }
        if !overflow && total != magnitude { findings.append("分类分配合计与账户变动金额不一致") }
        if overflow { findings.append("分类分配合计溢出") }
        if tx.transferDetails != nil || tx.adjustmentDetails != nil || tx.refundDetails != nil
            || tx.sharedExpenseDetails != nil || tx.settlementDetails != nil || tx.originalTransactionID != nil {
            findings.append("收入/支出包含不相关的关联详情")
        }
        return findings
    }

    private static func transferMessages(_ tx: TransactionAggregate, context: Context) -> [String] {
        var findings: [String] = []
        guard let details = tx.transferDetails else { return ["转账缺少转账详情"] }
        guard let source = context.accounts[details.sourceAccountID],
              let target = context.accounts[details.targetAccountID] else {
            return ["转账源或目标账户不存在"]
        }
        if source.isSystem || target.isSystem { findings.append("普通转账不能使用系统分账往来账户") }
        if source.id == target.id { findings.append("转账源与目标不能相同") }
        if source.currencyCode != details.sourceCurrencyCode { findings.append("转出账户币种与转账详情不一致") }
        if target.currencyCode != details.targetCurrencyCode { findings.append("转入账户币种与转账详情不一致") }
        if details.sourceAmountMinor <= 0 || details.targetAmountMinor <= 0 { findings.append("转账金额必须大于 0") }
        if details.sourceCurrencyCode == details.targetCurrencyCode
            && details.sourceAmountMinor != details.targetAmountMinor {
            findings.append("同币种转账两端金额必须相等")
        }
        guard let sourceNeg = negateChecked(details.sourceAmountMinor) else {
            return findings + ["转账金额超出可精确表示范围"]
        }
        var expected: [UUID: Int64] = [:]
        addTo(&expected, accountID: source.id, amount: sourceNeg)
        addTo(&expected, accountID: target.id, amount: details.targetAmountMinor)
        if let fee = details.fee {
            if fee.amountMinor <= 0 { findings.append("转账手续费必须大于 0") }
            guard let feeAccount = context.accounts[fee.accountID] else {
                return findings + ["手续费账户不存在"]
            }
            if feeAccount.isSystem { findings.append("手续费不能使用系统分账往来账户") }
            if feeAccount.currencyCode != fee.currencyCode { findings.append("手续费账户币种不匹配") }
            guard let category = context.categories[fee.categoryID] else {
                return findings + ["手续费分类不存在"]
            }
            if category.direction != .expense { findings.append("手续费必须使用支出分类") }
            if let neg = negateChecked(fee.amountMinor) { addTo(&expected, accountID: feeAccount.id, amount: neg) }
            else { findings.append("手续费超出可精确表示范围") }
            let feeAllocations = tx.allocations.filter { $0.signedAmountMinor > 0 && $0.categoryID == fee.categoryID }
            if feeAllocations.count != 1 || feeAllocations.first?.signedAmountMinor != fee.amountMinor
                || feeAllocations.first?.direction != .expense
                || feeAllocations.first?.currencyCode != fee.currencyCode {
                findings.append("手续费缺少唯一且一致的支出分类分配")
            }
        } else if !tx.allocations.isEmpty {
            findings.append("无手续费的转账不应包含分类分配")
        }
        if tx.allocations.contains(where: { $0.signedAmountMinor <= 0 || $0.direction != .expense }) {
            findings.append("转账只允许正金额的手续费支出分配")
        }
        if postingMap(tx.postings) != normalized(expected) { findings.append("转账账户变动与两端金额/手续费不一致") }
        if tx.originalTransactionID != nil || tx.refundDetails != nil || tx.adjustmentDetails != nil
            || tx.sharedExpenseDetails != nil || tx.settlementDetails != nil {
            findings.append("转账包含不相关的关联详情")
        }
        return findings
    }

    private static func refundMessages(_ tx: TransactionAggregate, context: Context) -> [String] {
        var findings: [String] = []
        guard let details = tx.refundDetails else { return ["退款/冲回缺少关联详情"] }
        guard let original = context.all[details.originalTransactionID] else {
            return ["退款/冲回对应的原交易不存在"]
        }
        if tx.originalTransactionID != details.originalTransactionID { findings.append("退款原交易 ID 不一致") }
        guard original.kind == .expense || original.kind == .income else {
            return findings + ["退款/冲回只能关联支出或收入原交易"]
        }
        if details.originalKind != original.kind { findings.append("退款方向与原交易类型不一致") }
        if tx.kind != .refund { findings.append("退款详情与交易类型不一致") }
        guard let posting = tx.postings.first, tx.postings.count == 1, let account = context.accounts[posting.accountID] else {
            return findings + ["退款/冲回必须恰有一个到账账户变动"]
        }
        if account.isSystem { findings.append("退款/冲回不能使用系统分账往来账户") }
        guard let originalCurrency = original.allocations.first?.currencyCode else {
            return findings + ["原交易缺少分类分配"]
        }
        if account.currencyCode != originalCurrency || posting.currencyCode != originalCurrency {
            findings.append("退款账户币种必须与原交易一致")
        }
        if details.lines.isEmpty { findings.append("退款明细为空") }
        let expectedDirection: CategoryDirection = original.kind == .expense ? .expense : .income
        let originalAllocations = Dictionary(uniqueKeysWithValues: original.allocations.map { ($0.id, $0) })
        var total: Int64 = 0
        for allocation in tx.allocations {
            guard let originalAllocationID = allocation.originalAllocationID,
                  let originalAllocation = originalAllocations[originalAllocationID] else {
                findings.append("退款分类分配缺少对应的原分类分配")
                continue
            }
            if allocation.signedAmountMinor >= 0 { findings.append("退款分类分配必须为负金额") }
            if allocation.direction != expectedDirection || originalAllocation.direction != expectedDirection {
                findings.append("退款分类方向与原交易不一致")
            }
            if allocation.categoryID != originalAllocation.categoryID {
                findings.append("退款分类必须是原分类（统计快照）")
            }
            if allocation.currencyCode != originalCurrency { findings.append("退款分类币种不一致") }
            guard let magnitude = magnitudeChecked(allocation.signedAmountMinor) else {
                findings.append("退款金额超出范围"); continue
            }
            if let next = addChecked(total, magnitude) { total = next } else { findings.append("退款合计溢出") }
        }
        let lineTotal = checkedSum(details.lines.map(\.amountMinor))
        if lineTotal == nil || total != lineTotal { findings.append("退款分类分配合计与退款明细不一致") }
        let expectedPosting: Int64
        if original.kind == .expense {
            expectedPosting = lineTotal ?? 0
            if posting.signedAmountMinor <= 0 { findings.append("支出退款的到账金额应为正") }
        } else {
            expectedPosting = lineTotal.map { $0 == Int64.min ? Int64.min : -$0 } ?? 0
            if posting.signedAmountMinor >= 0 { findings.append("收入冲回的账户变动应为负") }
        }
        if let lineTotal, posting.signedAmountMinor != expectedPosting || total != lineTotal {
            findings.append("退款账户变动金额与退款明细不一致")
        }
        if tx.allocations.count != details.lines.count { findings.append("退款分类分配数量与明细不一致") }
        if tx.transferDetails != nil || tx.adjustmentDetails != nil || tx.sharedExpenseDetails != nil || tx.settlementDetails != nil {
            findings.append("退款包含不相关详情")
        }
        return findings
    }

    private static func adjustmentMessages(_ tx: TransactionAggregate, context: Context) -> [String] {
        var findings: [String] = []
        guard let details = tx.adjustmentDetails else { return ["余额校准缺少校准详情"] }
        guard tx.postings.count == 1, let posting = tx.postings.first else { return ["余额校准必须恰有一个账户变动"] }
        guard let account = context.accounts[details.accountID] else { return ["校准账户不存在"] }
        if account.isSystem { findings.append("余额校准不能用于系统分账往来账户") }
        if posting.accountID != details.accountID { findings.append("校准账户变动与详情账户不一致") }
        if posting.currencyCode != account.currencyCode { findings.append("校准账户变动币种不一致") }
        if details.differenceMinor == 0 { findings.append("校准差额不能为 0") }
        if let diff = subtractChecked(details.actualBalanceMinor, details.bookBalanceMinor), diff != details.differenceMinor {
            findings.append("实际余额、账面余额与差额不相等")
        } else if subtractChecked(details.actualBalanceMinor, details.bookBalanceMinor) == nil {
            findings.append("校准差额溢出")
        }
        if posting.signedAmountMinor != details.differenceMinor { findings.append("校准账户变动金额与差额不一致") }
        if !tx.allocations.isEmpty { findings.append("余额校准不应产生收支分类分配") }
        if tx.transferDetails != nil || tx.refundDetails != nil || tx.sharedExpenseDetails != nil || tx.settlementDetails != nil {
            findings.append("余额校准包含不相关详情")
        }
        return findings
    }

    private static func sharedExpenseMessages(_ tx: TransactionAggregate, context: Context) -> [String] {
        var findings: [String] = []
        guard let details = tx.sharedExpenseDetails else { return ["分账交易缺少分账详情"] }
        if details.totalMinor <= 0 { findings.append("分账总额必须大于 0") }
        if details.ownMinor < 0 || details.ownMinor > details.totalMinor { findings.append("本人分账份额非法") }
        if CurrencyCatalog.currency(for: details.currencyCode) == nil { findings.append("分账币种不受支持") }
        if details.participants.isEmpty { findings.append("分账没有参与人") }
        var participantIDs: Set<UUID> = []
        var participantsTotal: Int64 = 0
        for participant in details.participants {
            if !participantIDs.insert(participant.id).inserted { findings.append("分账参与人 ID 重复") }
            if context.counterparties[participant.counterpartyID] == nil { findings.append("分账参与人联系人不存在") }
            if participant.allocatedMinor <= 0 { findings.append("分账参与人份额必须大于 0") }
            if let next = addChecked(participantsTotal, participant.allocatedMinor) { participantsTotal = next }
            else { findings.append("分账参与人份额溢出") }
        }
        if let total = addChecked(details.ownMinor, participantsTotal), total != details.totalMinor {
            findings.append("本人份额与参与人份额合计不等于分账总额")
        }

        var ownAllocationsTotal: Int64 = 0
        if details.ownMinor > 0 && tx.allocations.isEmpty { findings.append("本人份额缺少支出分类") }
        if details.ownMinor == 0 && !tx.allocations.isEmpty { findings.append("本人份额为 0 时不应有支出分类分配") }
        for allocation in tx.allocations {
            if allocation.direction != .expense { findings.append("分账本人份额必须使用支出分类") }
            if allocation.signedAmountMinor <= 0 { findings.append("分账本人份额分类金额必须为正") }
            if allocation.currencyCode != details.currencyCode { findings.append("分账分类分配币种不一致") }
            if let category = context.categories[allocation.categoryID] {
                if category.direction != .expense { findings.append("分账本人份额分类方向错误") }
            } else {
                findings.append("分账本人份额引用的分类不存在")
            }
            if let next = addChecked(ownAllocationsTotal, allocation.signedAmountMinor) { ownAllocationsTotal = next }
            else { findings.append("分账本人份额分类合计溢出") }
        }
        if ownAllocationsTotal != details.ownMinor { findings.append("分账本人份额分类合计不等于本人份额") }

        var expected: [UUID: Int64] = [:]
        switch details.payerKind {
        case .iPaid:
            if let payerID = details.payerAccountID, let payer = context.accounts[payerID] {
                if payer.isSystem { findings.append("我先付的付款账户不能是系统账户") }
                if payer.currencyCode != details.currencyCode { findings.append("我先付的付款账户币种不匹配") }
                if let neg = negateChecked(details.totalMinor) { addTo(&expected, accountID: payerID, amount: neg) }
            } else {
                findings.append("我先付缺少有效付款账户")
            }
            let receivableID = DeterministicID.systemAccountID(kind: .receivable, currencyCode: details.currencyCode)
            if let receivable = context.accounts[receivableID], receivable.systemKind == .receivable {
                addTo(&expected, accountID: receivableID, amount: participantsTotal)
            } else {
                findings.append("分账应收系统账户不存在")
            }
        case .otherPaid:
            if details.payerAccountID != nil { findings.append("别人先付不应记录本人付款账户") }
            if let payerID = details.payerCounterpartyID, context.counterparties[payerID] == nil {
                findings.append("别人先付的垫付联系人不存在")
            } else if details.payerCounterpartyID == nil {
                findings.append("别人先付缺少垫付联系人")
            }
            let payableID = DeterministicID.systemAccountID(kind: .payable, currencyCode: details.currencyCode)
            if let payable = context.accounts[payableID], payable.systemKind == .payable {
                if let neg = negateChecked(details.ownMinor) { addTo(&expected, accountID: payableID, amount: neg) }
            } else {
                findings.append("分账应付系统账户不存在")
            }
        }
        if postingMap(tx.postings) != normalized(expected) { findings.append("分账账户变动与分账详情不一致") }
        if tx.originalTransactionID != nil || tx.refundDetails != nil || tx.adjustmentDetails != nil
            || tx.transferDetails != nil || tx.settlementDetails != nil {
            findings.append("分账交易包含不相关详情")
        }
        return findings
    }

    private static func settlementMessages(_ tx: TransactionAggregate, context: Context) -> [String] {
        var findings: [String] = []
        guard let details = tx.settlementDetails else { return ["分账结算缺少结算详情"] }
        guard let original = context.all[details.originalTransactionID], original.kind == .sharedExpense,
              let shared = original.sharedExpenseDetails else {
            return ["结算对应的原分账不存在"]
        }
        if tx.originalTransactionID != details.originalTransactionID { findings.append("结算原分账 ID 不一致") }
        if details.currencyCode != shared.currencyCode { findings.append("结算币种与原分账不一致") }
        if details.amountMinor <= 0 { findings.append("结算金额必须大于 0") }
        if !tx.allocations.isEmpty { findings.append("分账结算不应产生收支分类分配") }
        guard tx.postings.count == 2,
              let cashPosting = tx.postings.first(where: { context.accounts[$0.accountID]?.isSystem == false }),
              let cash = context.accounts[cashPosting.accountID] else {
            return findings + ["分账结算缺少有效现金账户"]
        }
        if cash.currencyCode != details.currencyCode || cashPosting.currencyCode != details.currencyCode {
            findings.append("结算现金账户币种与原分账不一致")
        }
        var expected: [UUID: Int64] = [:]
        switch details.direction {
        case .receive:
            if shared.payerKind != .iPaid { findings.append("别人先付的分账不应使用收款结算方向") }
            guard let pid = details.participantID,
                  let participant = shared.participants.first(where: { $0.id == pid }) else {
                findings.append("应收结算缺少有效参与人")
                break
            }
            if details.counterpartyID != participant.counterpartyID { findings.append("结算联系人与参与人不一致") }
            if cashPosting.signedAmountMinor != details.amountMinor { findings.append("收款现金账户变动金额不一致") }
            addTo(&expected, accountID: cash.id, amount: details.amountMinor)
            let receivableID = DeterministicID.systemAccountID(kind: .receivable, currencyCode: details.currencyCode)
            if let acc = context.accounts[receivableID], acc.systemKind == .receivable {
                if let neg = negateChecked(details.amountMinor) { addTo(&expected, accountID: receivableID, amount: neg) }
            } else { findings.append("分账应收系统账户不存在") }
        case .pay:
            if shared.payerKind != .otherPaid { findings.append("我先付的分账不应使用还款结算方向") }
            if details.participantID != nil { findings.append("别人先付的还款不应指定参与人") }
            if let payerID = shared.payerCounterpartyID, details.counterpartyID != payerID {
                findings.append("还款联系人与原垫付人不一致")
            }
            if cashPosting.signedAmountMinor != (details.amountMinor == Int64.min ? 0 : -details.amountMinor) {
                findings.append("还款现金账户变动金额不一致")
            }
            if let neg = negateChecked(details.amountMinor) { addTo(&expected, accountID: cash.id, amount: neg) }
            let payableID = DeterministicID.systemAccountID(kind: .payable, currencyCode: details.currencyCode)
            if let acc = context.accounts[payableID], acc.systemKind == .payable {
                addTo(&expected, accountID: payableID, amount: details.amountMinor)
            } else { findings.append("分账应付系统账户不存在") }
        }
        if postingMap(tx.postings) != normalized(expected) { findings.append("分账结算账户变动与结算详情不一致") }
        if tx.transferDetails != nil || tx.adjustmentDetails != nil || tx.refundDetails != nil || tx.sharedExpenseDetails != nil {
            findings.append("分账结算包含不相关详情")
        }
        return findings
    }

    // MARK: - Checked arithmetic helpers

    private static func absSafe(_ value: Int64) -> Int64? {
        value == Int64.min ? nil : Swift.abs(value)
    }

    private static func magnitudeChecked(_ value: Int64) -> Int64? {
        value == Int64.min ? nil : Swift.abs(value)
    }

    private static func addChecked(_ lhs: Int64, _ rhs: Int64) -> Int64? {
        let (value, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? nil : value
    }

    private static func subtractChecked(_ lhs: Int64, _ rhs: Int64) -> Int64? {
        let (value, overflow) = lhs.subtractingReportingOverflow(rhs)
        return overflow ? nil : value
    }

    private static func negateChecked(_ value: Int64) -> Int64? {
        value == Int64.min ? nil : -value
    }

    private static func checkedSum(_ values: [Int64]) -> Int64? {
        var total: Int64 = 0
        for value in values {
            guard let next = addChecked(total, value) else { return nil }
            total = next
        }
        return total
    }

    private static func addTo(_ map: inout [UUID: Int64], accountID: UUID, amount: Int64) {
        map[accountID] = addChecked(map[accountID] ?? 0, amount) ?? 0
    }

    private static func normalized(_ map: [UUID: Int64]) -> [UUID: Int64] {
        map.filter { $0.value != 0 }
    }

    /// 返回按账户合并后的带符号变动；重复账户或溢出返回 nil（会在基础检查中报错）。
    private static func postingMap(_ postings: [Posting]) -> [UUID: Int64]? {
        var map: [UUID: Int64] = [:]
        var seen: Set<UUID> = []
        for posting in postings {
            if !seen.insert(posting.accountID).inserted { return nil }
            guard let next = addChecked(map[posting.accountID] ?? 0, posting.signedAmountMinor) else { return nil }
            map[posting.accountID] = next
        }
        return map.filter { $0.value != 0 }
    }
}
