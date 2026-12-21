import Foundation

public enum TransactionValidationError: Error, LocalizedError, Equatable, Sendable {
    case amountRequired(String)
    case amountMustBePositive(String)
    case amountOverflow
    case futureDateNotAllowed
    case invalidTimeZone(String)
    case accountMissing(String)
    case accountNotFound(String)
    case archivedAccount(String)
    case systemAccountNotAllowed(String)
    case beforeAccountOpening(String)
    case invalidCurrency(String)
    case currencyMismatch(String)
    case tagNotFound
    case archivedTag(String)
    case counterpartyNotFound
    case archivedCounterparty(String)
    case allocationsRequired
    case categoryRequired
    case categoryNotFound
    case archivedCategory(String)
    case categoryDirectionMismatch(category: String, expected: CategoryDirection)
    case allocationAmountInvalid(category: String)
    case allocationSumMismatch(expected: Int64, actual: Int64)
    case transferAmountRequired
    case sameTransferAccount
    case sameCurrencyTransferMismatch
    case feeAmountInvalid
    case refundOriginalRequired
    case refundOriginalNotFound
    case refundOriginalUnsupported(String)
    case refundLinesRequired
    case refundOriginalAllocationNotFound
    case refundLineAmountInvalid
    case refundDuplicateAllocation
    case refundExceedsAvailable(category: String, remaining: Int64, requested: Int64)
    case refundBeforeOriginal
    case adjustmentActualRequired
    case zeroAdjustment
    case sharedExpenseDetailsRequired
    case sharedExpenseAccountRequired
    case sharedExpenseCurrencyRequired
    case sharedExpensePayerCounterpartyRequired
    case sharedExpenseParticipantsRequired
    case sharedExpenseParticipantCounterpartyRequired
    case sharedExpenseParticipantAmountInvalid
    case ownShareMustBePositive
    case ownShareAllocationsRequired
    case allocationsNotAllowedForZeroOwnShare
    case internalAccountMissing(String)
    case settlementOriginalRequired
    case settlementOriginalNotFound
    case settlementParticipantRequired
    case settlementParticipantNotFound
    case settlementParticipantNotAllowed
    case settlementCounterpartyMissing
    case settlementExceedsOutstanding(remaining: Int64, requested: Int64)
    case editBlockedByRefunds(count: Int)
    case editBlockedBySettlements(count: Int)
    case deleteBlockedByRefunds(count: Int)
    case deleteBlockedBySettlements(count: Int)
    case originalHasInvalidStructure(String)

    public var errorDescription: String? {
        switch self {
        case .amountRequired(let label): return "请输入\(label)金额"
        case .amountMustBePositive(let label): return "\(label)金额必须大于 0"
        case .amountOverflow: return "金额超出可精确表示的范围"
        case .futureDateNotAllowed: return "普通记账不能选择未来时间；未来收支请使用周期规则"
        case .invalidTimeZone(let id): return "无法识别时区：\(id)"
        case .accountMissing(let label): return "请选择\(label)"
        case .accountNotFound(let label): return "所选\(label)不存在，请重新选择"
        case .archivedAccount(let name): return "账户“\(name)”已归档；请先恢复账户或选择其他有效账户"
        case .systemAccountNotAllowed(let name): return "“\(name)”是系统分账往来账户，不能用于普通记账或转账"
        case .beforeAccountOpening(let name): return "交易时间早于账户“\(name)”的开户日期；请调整日期或先修改账户开户日"
        case .invalidCurrency(let code): return "不支持的币种：\(code)"
        case .currencyMismatch(let detail): return "币种不匹配：\(detail)"
        case .tagNotFound: return "所选标签不存在，请刷新后重试"
        case .archivedTag(let name): return "标签“\(name)”已归档，不能用于新交易"
        case .counterpartyNotFound: return "所选商家或联系人不存在，请刷新后重试"
        case .archivedCounterparty(let name): return "交易对象“\(name)”已归档，不能用于新交易"
        case .allocationsRequired: return "请至少选择一个收支分类"
        case .categoryRequired: return "请选择分类"
        case .categoryNotFound: return "所选分类不存在，请刷新后重试"
        case .archivedCategory(let name): return "分类“\(name)”已归档，不能用于新交易"
        case .categoryDirectionMismatch(let category, let expected):
            return "分类“\(category)”不是\(expected.title)分类"
        case .allocationAmountInvalid(let category): return "分类“\(category)”的金额必须大于 0"
        case .allocationSumMismatch(let expected, let actual):
            return "分类明细合计 \(CurrencyCatalog.decimalString(minor: actual, currencyCode: "CNY")) 与金额 \(CurrencyCatalog.decimalString(minor: expected, currencyCode: "CNY")) 不一致"
        case .transferAmountRequired: return "请输入转出与转入金额"
        case .sameTransferAccount: return "转出账户与转入账户不能相同"
        case .sameCurrencyTransferMismatch: return "同币种转账的转出与转入金额必须相等"
        case .feeAmountInvalid: return "手续费必须大于 0；无手续费请关闭该项"
        case .refundOriginalRequired: return "请选择要退款或冲回的原交易"
        case .refundOriginalNotFound: return "找不到可退款的原交易，或原交易已删除"
        case .refundOriginalUnsupported(let detail): return "该交易不支持退款/冲回：\(detail)"
        case .refundLinesRequired: return "请填写至少一条退款明细"
        case .refundOriginalAllocationNotFound: return "退款明细对应的原分类分配不存在"
        case .refundLineAmountInvalid: return "每条退款金额必须大于 0"
        case .refundDuplicateAllocation: return "同一条原分类分配不能重复退款"
        case .refundExceedsAvailable(let category, let remaining, let requested):
            return "分类“\(category)”剩余可退 \(CurrencyCatalog.decimalString(minor: remaining, currencyCode: "CNY"))，本次填写 \(CurrencyCatalog.decimalString(minor: requested, currencyCode: "CNY"))，超出可退金额"
        case .refundBeforeOriginal: return "退款发生时间不能早于原交易时间"
        case .adjustmentActualRequired: return "请输入实际余额"
        case .zeroAdjustment: return "账面余额与实际余额一致，无需校准"
        case .sharedExpenseDetailsRequired: return "分账信息不完整"
        case .sharedExpenseAccountRequired: return "“我先付”需要选择付款账户"
        case .sharedExpenseCurrencyRequired: return "“别人先付”需要选择币种"
        case .sharedExpensePayerCounterpartyRequired: return "“别人先付”需要选择垫付联系人"
        case .sharedExpenseParticipantsRequired: return "请至少添加一位参与分账的人"
        case .sharedExpenseParticipantCounterpartyRequired: return "请为每位参与人选择联系人"
        case .sharedExpenseParticipantAmountInvalid: return "每位参与人的分摊金额必须大于 0"
        case .ownShareMustBePositive: return "“别人先付”时本人份额必须大于 0"
        case .ownShareAllocationsRequired: return "本人份额需要至少选择一个支出分类"
        case .allocationsNotAllowedForZeroOwnShare: return "本人份额为 0 时不需要填写本人支出分类"
        case .internalAccountMissing(let detail): return "系统分账往来账户尚未建立：\(detail)；请重试"
        case .settlementOriginalRequired: return "请选择要结算的分账交易"
        case .settlementOriginalNotFound: return "找不到待结算的分账交易，可能已被删除"
        case .settlementParticipantRequired: return "请选择要结算的分账参与人"
        case .settlementParticipantNotFound: return "该分账参与人不存在或不属于原分账"
        case .settlementParticipantNotAllowed: return "“别人先付”的还款不需要选择参与人"
        case .settlementCounterpartyMissing: return "原分账缺少垫付联系人，无法结算"
        case .settlementExceedsOutstanding(let remaining, let requested):
            return "剩余未结 \(CurrencyCatalog.decimalString(minor: remaining, currencyCode: "CNY"))，本次结算 \(CurrencyCatalog.decimalString(minor: requested, currencyCode: "CNY")) 超出未结金额"
        case .editBlockedByRefunds(let count):
            return "该交易有 \(count) 笔退款/冲回关联，不能直接修改；请先处理关联退款"
        case .editBlockedBySettlements(let count):
            return "该分账有 \(count) 笔结算关联，不能直接修改；请先撤销相关结算"
        case .deleteBlockedByRefunds(let count):
            return "该交易有 \(count) 笔退款/冲回关联，不能删除；请先删除关联退款"
        case .deleteBlockedBySettlements(let count):
            return "该分账有 \(count) 笔结算关联，不能删除；请先撤销相关结算"
        case .originalHasInvalidStructure(let detail): return "原交易数据不完整：\(detail)"
        }
    }
}

public struct TransactionValidationContext: Sendable {
    public let accounts: [UUID: Account]
    public let accountTypes: [UUID: AccountType]
    public let categories: [UUID: Category]
    public let tags: [UUID: Tag]
    public let counterparties: [UUID: Counterparty]
    public let existingTransactions: [TransactionAggregate]
    public let now: Date
    public let reportingTimeZoneID: String

    public init(
        accounts: [Account],
        accountTypes: [AccountType],
        categories: [Category],
        tags: [Tag],
        counterparties: [Counterparty],
        existingTransactions: [TransactionAggregate],
        now: Date,
        reportingTimeZoneID: String
    ) {
        self.accounts = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
        self.accountTypes = Dictionary(uniqueKeysWithValues: accountTypes.map { ($0.id, $0) })
        self.categories = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
        self.tags = Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0) })
        self.counterparties = Dictionary(uniqueKeysWithValues: counterparties.map { ($0.id, $0) })
        self.existingTransactions = existingTransactions
        self.now = now
        self.reportingTimeZoneID = reportingTimeZoneID
    }
}

/// 所有写入路径的统一交易规则。不直接访问持久化或 UI；输入草稿与当前有效事实，输出完整聚合或明确错误。
public enum TransactionValidator {
    // MARK: - Links

    public static func linkedRefunds(
        for originalID: UUID,
        in transactions: [TransactionAggregate],
        excluding: UUID? = nil
    ) -> [TransactionAggregate] {
        transactions.filter {
            $0.deletedAt == nil &&
            $0.logicalID != excluding &&
            $0.kind == .refund &&
            ($0.refundDetails?.originalTransactionID == originalID || $0.originalTransactionID == originalID)
        }
    }

    public static func linkedSettlements(
        for originalID: UUID,
        in transactions: [TransactionAggregate],
        excluding: UUID? = nil
    ) -> [TransactionAggregate] {
        transactions.filter {
            $0.deletedAt == nil &&
            $0.logicalID != excluding &&
            $0.kind == .sharedSettlement &&
            ($0.settlementDetails?.originalTransactionID == originalID || $0.originalTransactionID == originalID)
        }
    }

    /// 删除前校验：关联退款或结算未处理时阻止；删除退款/结算本身允许，以释放原交易关联。
    public static func validateDeletion(
        transaction: TransactionAggregate,
        in transactions: [TransactionAggregate]
    ) throws {
        if transaction.kind == .expense || transaction.kind == .income {
            let count = linkedRefunds(for: transaction.logicalID, in: transactions, excluding: transaction.logicalID).count
            if count > 0 { throw TransactionValidationError.deleteBlockedByRefunds(count: count) }
        }
        if transaction.kind == .sharedExpense {
            let count = linkedSettlements(for: transaction.logicalID, in: transactions, excluding: transaction.logicalID).count
            if count > 0 { throw TransactionValidationError.deleteBlockedBySettlements(count: count) }
        }
    }

    // MARK: - Build

    public static func build(
        draft: TransactionDraft,
        logicalID: UUID,
        existing: TransactionAggregate? = nil,
        idempotencyKey: String?,
        occurrenceKey: String? = nil,
        importBatchID: UUID? = nil,
        importExternalID: String? = nil,
        templateID: UUID? = nil,
        recurringRuleID: UUID? = nil,
        context: TransactionValidationContext
    ) throws -> TransactionAggregate {
        if let existing {
            if existing.kind == .expense || existing.kind == .income {
                let count = linkedRefunds(for: existing.logicalID, in: context.existingTransactions, excluding: existing.logicalID).count
                if count > 0 { throw TransactionValidationError.editBlockedByRefunds(count: count) }
            }
            if existing.kind == .sharedExpense {
                let count = linkedSettlements(for: existing.logicalID, in: context.existingTransactions, excluding: existing.logicalID).count
                if count > 0 { throw TransactionValidationError.editBlockedBySettlements(count: count) }
            }
        }

        if draft.occurredAt > context.now {
            throw TransactionValidationError.futureDateNotAllowed
        }
        let eventTimeZoneID = try resolveTimeZone(draft: draft, existing: existing, context: context)
        let note = normalizedText(draft.note)
        let tagIDs = try validatedTags(draft.tagIDs, existing: existing, context: context)
        var counterpartyID = try validatedCounterparty(draft.counterpartyID, existing: existing, context: context)

        var aggregate = TransactionAggregate(
            logicalID: logicalID,
            kind: draft.kind,
            occurredAt: draft.occurredAt,
            eventTimeZoneID: eventTimeZoneID,
            note: note,
            counterpartyID: counterpartyID,
            tagIDs: tagIDs,
            source: draft.source,
            payloadVersion: 1,
            postings: [],
            allocations: [],
            originalTransactionID: nil,
            occurrenceKey: occurrenceKey ?? existing?.occurrenceKey,
            importBatchID: importBatchID ?? existing?.importBatchID,
            importExternalID: importExternalID ?? existing?.importExternalID,
            idempotencyKey: idempotencyKey,
            templateID: templateID ?? existing?.templateID ?? draft.templateID,
            recurringRuleID: recurringRuleID ?? existing?.recurringRuleID,
            createdAt: existing?.createdAt ?? context.now,
            updatedAt: context.now,
            deletedAt: nil
        )

        switch draft.kind {
        case .expense, .income:
            try buildIncomeOrExpense(
                draft: draft, existing: existing, context: context, aggregate: &aggregate
            )

        case .transfer:
            try buildTransfer(draft: draft, existing: existing, context: context, aggregate: &aggregate)

        case .refund:
            try buildRefund(draft: draft, existing: existing, context: context, aggregate: &aggregate)
            // 退款统计快照：强制继承原交易的标签与商家，而非采用草稿中的修改。
            if let original = originalForRefund(draft: draft, existing: existing, context: context) {
                aggregate.tagIDs = original.tagIDs
                aggregate.counterpartyID = original.counterpartyID
            }

        case .adjustment:
            try buildAdjustment(draft: draft, existing: existing, context: context, aggregate: &aggregate)

        case .sharedExpense:
            try buildSharedExpense(draft: draft, existing: existing, context: context, aggregate: &aggregate)

        case .sharedSettlement:
            try buildSettlement(draft: draft, existing: existing, context: context, aggregate: &aggregate)
            counterpartyID = aggregate.counterpartyID
        }

        // 单一账户变动去重合并由各 builder 使用 addOrMerge 完成。
        aggregate.updatedAt = context.now
        aggregate.deletedAt = nil
        _ = counterpartyID
        return aggregate
    }

    // MARK: - Expense / Income

    private static func buildIncomeOrExpense(
        draft: TransactionDraft,
        existing: TransactionAggregate?,
        context: TransactionValidationContext,
        aggregate: inout TransactionAggregate
    ) throws {
        guard let amount = draft.amountMinor else { throw TransactionValidationError.amountRequired("交易") }
        guard amount > 0 else { throw TransactionValidationError.amountMustBePositive("交易") }
        let account = try requireUserAccount(draft.accountID, label: "账户", context: context, occurredAt: draft.occurredAt)
        guard CurrencyCatalog.currency(for: account.currencyCode) != nil else {
            throw TransactionValidationError.invalidCurrency(account.currencyCode)
        }
        let direction: CategoryDirection = draft.kind == .expense ? .expense : .income
        let allocations = try buildAllocations(
            draft.allocations,
            direction: direction,
            currencyCode: account.currencyCode,
            requiredTotal: amount,
            allowEmpty: false,
            existing: existing,
            context: context
        )
        let signed = try checkedNegateIfNeeded(amount, negative: draft.kind == .expense)
        aggregate.postings = [Posting(accountID: account.id, currencyCode: account.currencyCode, signedAmountMinor: signed, role: .account)]
        aggregate.allocations = allocations
    }

    // MARK: - Transfer

    private static func buildTransfer(
        draft: TransactionDraft,
        existing: TransactionAggregate?,
        context: TransactionValidationContext,
        aggregate: inout TransactionAggregate
    ) throws {
        guard let sourceAmount = draft.amountMinor, let targetAmount = draft.targetAmountMinor else {
            throw TransactionValidationError.transferAmountRequired
        }
        guard sourceAmount > 0, targetAmount > 0 else {
            throw TransactionValidationError.amountMustBePositive("转账")
        }
        let source = try requireUserAccount(draft.accountID, label: "转出账户", context: context, occurredAt: draft.occurredAt)
        let target = try requireUserAccount(draft.targetAccountID, label: "转入账户", context: context, occurredAt: draft.occurredAt)
        guard source.id != target.id else { throw TransactionValidationError.sameTransferAccount }
        if source.currencyCode == target.currencyCode && sourceAmount != targetAmount {
            throw TransactionValidationError.sameCurrencyTransferMismatch
        }

        var postings: [Posting] = []
        addOrMergePosting(&postings, accountID: source.id, currencyCode: source.currencyCode, signedAmountMinor: try MoneyMath.negate(sourceAmount), role: .account)
        addOrMergePosting(&postings, accountID: target.id, currencyCode: target.currencyCode, signedAmountMinor: targetAmount, role: .account)

        var allocations: [Allocation] = []
        var feeDetails: TransferFeeDetails?

        if let fee = draft.fee {
            guard let feeAmount = fee.amountMinor else { throw TransactionValidationError.feeAmountInvalid }
            guard feeAmount > 0 else { throw TransactionValidationError.feeAmountInvalid }
            let feeAccount = try requireUserAccount(fee.accountID ?? source.id, label: "手续费账户", context: context, occurredAt: draft.occurredAt)
            guard CurrencyCatalog.currency(for: feeAccount.currencyCode) != nil else {
                throw TransactionValidationError.invalidCurrency(feeAccount.currencyCode)
            }
            let feeCategoryID = fee.categoryID ?? LedgerBootstrap.expenseUnclassifiedCategoryID
            let feeCategory = try validateCategory(
                feeCategoryID, direction: .expense, existing: existing, context: context
            )
            addOrMergePosting(&postings, accountID: feeAccount.id, currencyCode: feeAccount.currencyCode, signedAmountMinor: try MoneyMath.negate(feeAmount), role: .fee)
            allocations.append(Allocation(
                categoryID: feeCategory.id,
                direction: .expense,
                currencyCode: feeAccount.currencyCode,
                signedAmountMinor: feeAmount,
                note: normalizedText(fee.note) ?? "转账手续费"
            ))
            feeDetails = TransferFeeDetails(
                accountID: feeAccount.id,
                currencyCode: feeAccount.currencyCode,
                amountMinor: feeAmount,
                categoryID: feeCategory.id,
                note: normalizedText(fee.note)
            )
        }

        aggregate.postings = postings
        aggregate.allocations = allocations
        aggregate.transferDetails = TransferDetails(
            sourceAccountID: source.id,
            targetAccountID: target.id,
            sourceAmountMinor: sourceAmount,
            targetAmountMinor: targetAmount,
            sourceCurrencyCode: source.currencyCode,
            targetCurrencyCode: target.currencyCode,
            fee: feeDetails
        )
    }

    // MARK: - Refund

    private static func originalForRefund(
        draft: TransactionDraft,
        existing: TransactionAggregate?,
        context: TransactionValidationContext
    ) -> TransactionAggregate? {
        guard let originalID = draft.refundOriginalTransactionID else { return nil }
        return context.existingTransactions.first {
            $0.logicalID == originalID &&
            $0.deletedAt == nil &&
            $0.logicalID != existing?.logicalID
        }
    }

    private static func buildRefund(
        draft: TransactionDraft,
        existing: TransactionAggregate?,
        context: TransactionValidationContext,
        aggregate: inout TransactionAggregate
    ) throws {
        guard let originalID = draft.refundOriginalTransactionID else {
            throw TransactionValidationError.refundOriginalRequired
        }
        guard let original = context.existingTransactions.first(where: {
            $0.logicalID == originalID && $0.deletedAt == nil && $0.logicalID != existing?.logicalID
        }) else {
            throw TransactionValidationError.refundOriginalNotFound
        }
        guard original.kind == .expense || original.kind == .income else {
            if original.kind == .sharedExpense {
                throw TransactionValidationError.refundOriginalUnsupported("分账退款首版不支持自动分摊；请先撤销相关结算，再删除并按实际收付款重新录入分账")
            }
            throw TransactionValidationError.refundOriginalUnsupported("仅支出或收入交易可退款/冲回")
        }
        guard let amount = draft.amountMinor, amount > 0 else {
            throw TransactionValidationError.amountMustBePositive("退款")
        }
        guard draft.occurredAt >= original.occurredAt else {
            throw TransactionValidationError.refundBeforeOriginal
        }
        guard let originalCurrency = original.allocations.first?.currencyCode ?? original.postings.first?.currencyCode else {
            throw TransactionValidationError.originalHasInvalidStructure("没有金额或分类分配")
        }
        let originalAllocations = original.allocations.filter { $0.signedAmountMinor > 0 }
        guard !originalAllocations.isEmpty,
              originalAllocations.allSatisfy({ $0.currencyCode == originalCurrency }) else {
            throw TransactionValidationError.originalHasInvalidStructure("原分类分配为空或币种不一致")
        }
        let originalDirection: CategoryDirection = original.kind == .expense ? .expense : .income

        let account = try requireUserAccount(draft.accountID, label: "退款到账账户", context: context, occurredAt: draft.occurredAt)
        guard account.currencyCode == originalCurrency else {
            throw TransactionValidationError.currencyMismatch("退款账户为 \(account.currencyCode)，原交易为 \(originalCurrency)。跨币种退款请分别录入结算与转账")
        }
        guard !draft.refundLines.isEmpty else { throw TransactionValidationError.refundLinesRequired }

        let otherRefunds = linkedRefunds(for: originalID, in: context.existingTransactions, excluding: existing?.logicalID)
        var alreadyRefunded: [UUID: Int64] = [:]
        for refund in otherRefunds {
            for line in refund.refundDetails?.lines ?? [] {
                alreadyRefunded[line.originalAllocationID] = try checkedAdd(alreadyRefunded[line.originalAllocationID] ?? 0, line.amountMinor)
            }
        }

        var seen: Set<UUID> = []
        var builtAllocations: [Allocation] = []
        var lines: [RefundLine] = []
        var total: Int64 = 0

        for lineDraft in draft.refundLines {
            guard let originalAllocationID = lineDraft.originalAllocationID,
                  let originalAllocation = originalAllocations.first(where: { $0.id == originalAllocationID }) else {
                throw TransactionValidationError.refundOriginalAllocationNotFound
            }
            guard !seen.contains(originalAllocationID) else {
                throw TransactionValidationError.refundDuplicateAllocation
            }
            seen.insert(originalAllocationID)
            guard let lineAmount = lineDraft.amountMinor, lineAmount > 0 else {
                throw TransactionValidationError.refundLineAmountInvalid
            }
            let already = alreadyRefunded[originalAllocationID] ?? 0
            let remaining = try checkedSubtract(originalAllocation.signedAmountMinor, already)
            guard lineAmount <= remaining else {
                let categoryName = context.categories[originalAllocation.categoryID]?.name ?? "未知分类"
                throw TransactionValidationError.refundExceedsAvailable(category: categoryName, remaining: remaining, requested: lineAmount)
            }
            total = try checkedAdd(total, lineAmount)
            lines.append(RefundLine(originalAllocationID: originalAllocationID, categoryID: originalAllocation.categoryID, amountMinor: lineAmount))
            builtAllocations.append(Allocation(
                categoryID: originalAllocation.categoryID,
                direction: originalDirection,
                currencyCode: originalCurrency,
                signedAmountMinor: -lineAmount,
                note: normalizedText(lineDraft.note),
                originalAllocationID: originalAllocationID
            ))
        }
        guard total == amount else {
            throw TransactionValidationError.allocationSumMismatch(expected: amount, actual: total)
        }

        let postingAmount: Int64 = original.kind == .expense ? total : try MoneyMath.negate(total)
        aggregate.postings = [Posting(accountID: account.id, currencyCode: account.currencyCode, signedAmountMinor: postingAmount, role: .account)]
        aggregate.allocations = builtAllocations
        aggregate.originalTransactionID = originalID
        aggregate.refundDetails = RefundDetails(originalTransactionID: originalID, originalKind: original.kind, lines: lines)
    }

    // MARK: - Adjustment

    private static func buildAdjustment(
        draft: TransactionDraft,
        existing: TransactionAggregate?,
        context: TransactionValidationContext,
        aggregate: inout TransactionAggregate
    ) throws {
        guard let adjustment = draft.adjustment, let actual = adjustment.actualBalanceMinor else {
            throw TransactionValidationError.adjustmentActualRequired
        }
        let account = try requireUserAccount(draft.accountID, label: "校准账户", context: context, occurredAt: draft.occurredAt)
        let others = context.existingTransactions.filter { $0.logicalID != existing?.logicalID }
        let book = try BalanceEngine.balance(for: account, transactions: others, at: draft.occurredAt, includeAtDate: true)
        let difference = try checkedSubtract(actual, book)
        guard difference != 0 else { throw TransactionValidationError.zeroAdjustment }
        aggregate.postings = [Posting(accountID: account.id, currencyCode: account.currencyCode, signedAmountMinor: difference, role: .account)]
        aggregate.allocations = []
        aggregate.adjustmentDetails = AdjustmentDetails(
            accountID: account.id,
            actualBalanceMinor: actual,
            bookBalanceMinor: book,
            differenceMinor: difference,
            reason: normalizedText(adjustment.reason) ?? normalizedText(draft.note)
        )
    }

    // MARK: - Shared expense

    private static func buildSharedExpense(
        draft: TransactionDraft,
        existing: TransactionAggregate?,
        context: TransactionValidationContext,
        aggregate: inout TransactionAggregate
    ) throws {
        guard let shared = draft.sharedExpense else { throw TransactionValidationError.sharedExpenseDetailsRequired }
        guard let total = draft.amountMinor, total > 0 else {
            throw TransactionValidationError.amountMustBePositive("分账总额")
        }

        let currency: String
        let payerAccount: Account?
        switch shared.payerKind {
        case .iPaid:
            payerAccount = try requireUserAccount(draft.accountID, label: "付款账户", context: context, occurredAt: draft.occurredAt)
            currency = payerAccount!.currencyCode
            if let provided = shared.currencyCode?.uppercased(), provided != currency {
                throw TransactionValidationError.currencyMismatch("分账币种 \(provided) 与付款账户 \(currency) 不一致")
            }
            if shared.payerCounterpartyID != nil {
                throw TransactionValidationError.originalHasInvalidStructure("“我先付”不需要垫付联系人")
            }
        case .otherPaid:
            if draft.accountID != nil {
                throw TransactionValidationError.originalHasInvalidStructure("“别人先付”不对应本人付款账户")
            }
            guard let code = shared.currencyCode, CurrencyCatalog.currency(for: code) != nil else {
                throw TransactionValidationError.sharedExpenseCurrencyRequired
            }
            currency = code.uppercased()
            payerAccount = nil
            guard shared.payerCounterpartyID != nil else {
                throw TransactionValidationError.sharedExpensePayerCounterpartyRequired
            }
        }

        var payerCounterpartyID: UUID?
        if shared.payerKind == .otherPaid {
            guard let cp = try validatedCounterparty(shared.payerCounterpartyID, existing: existing, context: context) else {
                throw TransactionValidationError.sharedExpensePayerCounterpartyRequired
            }
            payerCounterpartyID = cp
        }

        guard !shared.participants.isEmpty else { throw TransactionValidationError.sharedExpenseParticipantsRequired }
        let existingParticipants = existing?.sharedExpenseDetails?.participants ?? []
        var participants: [ShareParticipant] = []
        var participantIDs: Set<UUID> = []
        var othersTotal: Int64 = 0
        for participantDraft in shared.participants {
            guard let counterpartyID = participantDraft.counterpartyID else {
                throw TransactionValidationError.sharedExpenseParticipantCounterpartyRequired
            }
            guard let counterparty = context.counterparties[counterpartyID] else {
                throw TransactionValidationError.counterpartyNotFound
            }
            if counterparty.archived && !existingParticipants.contains(where: { $0.counterpartyID == counterpartyID }) {
                throw TransactionValidationError.archivedCounterparty(counterparty.name)
            }
            guard let allocated = participantDraft.allocatedMinor, allocated > 0 else {
                throw TransactionValidationError.sharedExpenseParticipantAmountInvalid
            }
            let participantID: UUID
            if let requestedID = participantDraft.id, !participantIDs.contains(requestedID) {
                participantID = requestedID
            } else {
                participantID = UUID()
            }
            participantIDs.insert(participantID)
            othersTotal = try checkedAdd(othersTotal, allocated)
            participants.append(ShareParticipant(id: participantID, counterpartyID: counterpartyID, allocatedMinor: allocated))
        }
        guard othersTotal <= total else {
            throw TransactionValidationError.allocationSumMismatch(expected: total, actual: othersTotal)
        }
        let own = try checkedSubtract(total, othersTotal)
        if shared.payerKind == .otherPaid && own <= 0 {
            throw TransactionValidationError.ownShareMustBePositive
        }

        let ownAllocations: [Allocation]
        if own > 0 {
            ownAllocations = try buildAllocations(
                draft.allocations,
                direction: .expense,
                currencyCode: currency,
                requiredTotal: own,
                allowEmpty: false,
                existing: existing,
                context: context
            )
        } else {
            guard draft.allocations.isEmpty else {
                throw TransactionValidationError.allocationsNotAllowedForZeroOwnShare
            }
            ownAllocations = []
        }

        var postings: [Posting] = []
        switch shared.payerKind {
        case .iPaid:
            guard let payerAccount else { throw TransactionValidationError.sharedExpenseAccountRequired }
            let receivable = try requireSystemAccount(kind: .receivable, currencyCode: currency, context: context)
            addOrMergePosting(&postings, accountID: payerAccount.id, currencyCode: currency, signedAmountMinor: try MoneyMath.negate(total), role: .account)
            addOrMergePosting(&postings, accountID: receivable.id, currencyCode: currency, signedAmountMinor: othersTotal, role: .receivable)
        case .otherPaid:
            let payable = try requireSystemAccount(kind: .payable, currencyCode: currency, context: context)
            addOrMergePosting(&postings, accountID: payable.id, currencyCode: currency, signedAmountMinor: try MoneyMath.negate(own), role: .payable)
        }

        aggregate.postings = postings
        aggregate.allocations = ownAllocations
        aggregate.sharedExpenseDetails = SharedExpenseDetails(
            payerKind: shared.payerKind,
            payerAccountID: payerAccount?.id,
            payerCounterpartyID: payerCounterpartyID,
            totalMinor: total,
            ownMinor: own,
            participants: participants,
            currencyCode: currency
        )
    }

    // MARK: - Shared settlement

    private static func buildSettlement(
        draft: TransactionDraft,
        existing: TransactionAggregate?,
        context: TransactionValidationContext,
        aggregate: inout TransactionAggregate
    ) throws {
        guard let settlement = draft.settlement, let originalID = settlement.originalTransactionID else {
            throw TransactionValidationError.settlementOriginalRequired
        }
        guard let original = context.existingTransactions.first(where: {
            $0.logicalID == originalID && $0.deletedAt == nil && $0.logicalID != existing?.logicalID
        }), original.kind == .sharedExpense, let shared = original.sharedExpenseDetails else {
            throw TransactionValidationError.settlementOriginalNotFound
        }
        guard let amount = draft.amountMinor, amount > 0 else {
            throw TransactionValidationError.amountMustBePositive("结算")
        }
        let currency = shared.currencyCode
        let cash = try requireUserAccount(draft.accountID, label: "结算账户", context: context, occurredAt: draft.occurredAt)
        guard cash.currencyCode == currency else {
            throw TransactionValidationError.currencyMismatch("结算账户为 \(cash.currencyCode)，分账币种为 \(currency)。跨币种结算请分别录入转账")
        }

        let otherSettlements = linkedSettlements(for: originalID, in: context.existingTransactions, excluding: existing?.logicalID)
        let direction: SettlementDirection
        let participantID: UUID?
        let counterpartyID: UUID
        let remaining: Int64

        switch shared.payerKind {
        case .iPaid:
            direction = .receive
            guard let requestedID = settlement.participantID else {
                throw TransactionValidationError.settlementParticipantRequired
            }
            guard let participant = shared.participants.first(where: { $0.id == requestedID }) else {
                throw TransactionValidationError.settlementParticipantNotFound
            }
            participantID = participant.id
            counterpartyID = participant.counterpartyID
            var settled: Int64 = 0
            for item in otherSettlements {
                if item.settlementDetails?.participantID == participant.id {
                    settled = try checkedAdd(settled, item.settlementDetails?.amountMinor ?? 0)
                }
            }
            remaining = try checkedSubtract(participant.allocatedMinor, settled)
        case .otherPaid:
            direction = .pay
            guard settlement.participantID == nil else {
                throw TransactionValidationError.settlementParticipantNotAllowed
            }
            guard let payer = shared.payerCounterpartyID else {
                throw TransactionValidationError.settlementCounterpartyMissing
            }
            participantID = nil
            counterpartyID = payer
            var settled: Int64 = 0
            for item in otherSettlements {
                settled = try checkedAdd(settled, item.settlementDetails?.amountMinor ?? 0)
            }
            remaining = try checkedSubtract(shared.ownMinor, settled)
        }

        guard amount <= remaining else {
            throw TransactionValidationError.settlementExceedsOutstanding(remaining: remaining, requested: amount)
        }

        var postings: [Posting] = []
        switch direction {
        case .receive:
            let receivable = try requireSystemAccount(kind: .receivable, currencyCode: currency, context: context)
            addOrMergePosting(&postings, accountID: cash.id, currencyCode: currency, signedAmountMinor: amount, role: .account)
            addOrMergePosting(&postings, accountID: receivable.id, currencyCode: currency, signedAmountMinor: try MoneyMath.negate(amount), role: .receivable)
        case .pay:
            let payable = try requireSystemAccount(kind: .payable, currencyCode: currency, context: context)
            addOrMergePosting(&postings, accountID: cash.id, currencyCode: currency, signedAmountMinor: try MoneyMath.negate(amount), role: .account)
            addOrMergePosting(&postings, accountID: payable.id, currencyCode: currency, signedAmountMinor: amount, role: .payable)
        }

        aggregate.postings = postings
        aggregate.allocations = []
        aggregate.originalTransactionID = originalID
        aggregate.counterpartyID = counterpartyID
        aggregate.settlementDetails = SharedSettlementDetails(
            originalTransactionID: originalID,
            participantID: participantID,
            counterpartyID: counterpartyID,
            direction: direction,
            amountMinor: amount,
            currencyCode: currency
        )
    }

    // MARK: - Shared helpers

    private static func buildAllocations(
        _ drafts: [AllocationDraft],
        direction: CategoryDirection,
        currencyCode: String,
        requiredTotal: Int64,
        allowEmpty: Bool,
        existing: TransactionAggregate?,
        context: TransactionValidationContext
    ) throws -> [Allocation] {
        if drafts.isEmpty {
            if allowEmpty && requiredTotal == 0 { return [] }
            throw TransactionValidationError.allocationsRequired
        }
        var result: [Allocation] = []
        var total: Int64 = 0
        for item in drafts {
            guard let categoryID = item.categoryID else { throw TransactionValidationError.categoryRequired }
            let category = try validateCategory(categoryID, direction: direction, existing: existing, context: context)
            guard let amount = item.amountMinor, amount > 0 else {
                throw TransactionValidationError.allocationAmountInvalid(category: category.name)
            }
            total = try checkedAdd(total, amount)
            result.append(Allocation(
                categoryID: categoryID,
                direction: direction,
                currencyCode: currencyCode,
                signedAmountMinor: amount,
                note: normalizedText(item.note)
            ))
        }
        guard total == requiredTotal else {
            throw TransactionValidationError.allocationSumMismatch(expected: requiredTotal, actual: total)
        }
        return result
    }

    private static func validateCategory(
        _ id: UUID,
        direction: CategoryDirection,
        existing: TransactionAggregate?,
        context: TransactionValidationContext
    ) throws -> Category {
        guard let category = context.categories[id] else { throw TransactionValidationError.categoryNotFound }
        guard category.direction == direction else {
            throw TransactionValidationError.categoryDirectionMismatch(category: category.name, expected: direction)
        }
        let wasUsed = existing?.allocations.contains(where: { $0.categoryID == id }) ?? false
        if category.archived && !wasUsed {
            throw TransactionValidationError.archivedCategory(category.name)
        }
        if let parentID = category.parentID {
            guard let parent = context.categories[parentID] else {
                throw TransactionValidationError.categoryNotFound
            }
            guard parent.direction == direction else {
                throw TransactionValidationError.categoryDirectionMismatch(category: parent.name, expected: direction)
            }
            if parent.archived && !wasUsed {
                throw TransactionValidationError.archivedCategory(parent.name)
            }
        }
        return category
    }

    private static func requireUserAccount(
        _ id: UUID?,
        label: String,
        context: TransactionValidationContext,
        occurredAt: Date
    ) throws -> Account {
        guard let id else { throw TransactionValidationError.accountMissing(label) }
        guard let account = context.accounts[id] else { throw TransactionValidationError.accountNotFound(label) }
        if account.isSystem { throw TransactionValidationError.systemAccountNotAllowed(account.name) }
        if account.isArchived { throw TransactionValidationError.archivedAccount(account.name) }
        guard CurrencyCatalog.currency(for: account.currencyCode) != nil else {
            throw TransactionValidationError.invalidCurrency(account.currencyCode)
        }
        if account.openingDate > occurredAt {
            throw TransactionValidationError.beforeAccountOpening(account.name)
        }
        return account
    }

    private static func requireSystemAccount(
        kind: SystemAccountKind,
        currencyCode: String,
        context: TransactionValidationContext
    ) throws -> Account {
        let id = DeterministicID.systemAccountID(kind: kind, currencyCode: currencyCode)
        guard let account = context.accounts[id],
              account.systemKind == kind,
              account.currencyCode == currencyCode else {
            throw TransactionValidationError.internalAccountMissing("\(kind.accountNamePrefix) \(currencyCode)")
        }
        return account
    }

    private static func resolveTimeZone(
        draft: TransactionDraft,
        existing: TransactionAggregate?,
        context: TransactionValidationContext
    ) throws -> String {
        let id = draft.eventTimeZoneID ?? existing?.eventTimeZoneID ?? context.reportingTimeZoneID
        guard TimeZone(identifier: id) != nil else {
            throw TransactionValidationError.invalidTimeZone(id)
        }
        return id
    }

    private static func validatedTags(
        _ ids: [UUID],
        existing: TransactionAggregate?,
        context: TransactionValidationContext
    ) throws -> [UUID] {
        var result: [UUID] = []
        var seen: Set<UUID> = []
        for id in ids where !seen.contains(id) {
            seen.insert(id)
            guard let tag = context.tags[id] else { throw TransactionValidationError.tagNotFound }
            if tag.archived && !(existing?.tagIDs.contains(id) ?? false) {
                throw TransactionValidationError.archivedTag(tag.name)
            }
            result.append(id)
        }
        return result
    }

    private static func validatedCounterparty(
        _ id: UUID?,
        existing: TransactionAggregate?,
        context: TransactionValidationContext
    ) throws -> UUID? {
        guard let id else { return nil }
        guard let counterparty = context.counterparties[id] else {
            throw TransactionValidationError.counterpartyNotFound
        }
        if counterparty.archived && existing?.counterpartyID != id {
            throw TransactionValidationError.archivedCounterparty(counterparty.name)
        }
        return id
    }

    private static func normalizedText(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func checkedAdd(_ lhs: Int64, _ rhs: Int64) throws -> Int64 {
        do { return try MoneyMath.add(lhs, rhs) } catch { throw TransactionValidationError.amountOverflow }
    }

    private static func checkedSubtract(_ lhs: Int64, _ rhs: Int64) throws -> Int64 {
        do { return try MoneyMath.subtract(lhs, rhs) } catch { throw TransactionValidationError.amountOverflow }
    }

    private static func checkedNegateIfNeeded(_ amount: Int64, negative: Bool) throws -> Int64 {
        guard negative else { return amount }
        do { return try MoneyMath.negate(amount) } catch { throw TransactionValidationError.amountOverflow }
    }

    private static func addOrMergePosting(
        _ postings: inout [Posting],
        accountID: UUID,
        currencyCode: String,
        signedAmountMinor: Int64,
        role: PostingRole
    ) {
        if let index = postings.firstIndex(where: { $0.accountID == accountID }) {
            var merged = postings[index]
            let combined = (try? MoneyMath.add(merged.signedAmountMinor, signedAmountMinor)) ?? 0
            merged.signedAmountMinor = combined
            if merged.role == .fee && role == .account { merged.role = .account }
            postings[index] = merged
        } else {
            postings.append(Posting(accountID: accountID, currencyCode: currencyCode, signedAmountMinor: signedAmountMinor, role: role))
        }
    }
}
