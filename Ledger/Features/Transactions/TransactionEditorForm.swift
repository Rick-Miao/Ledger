import Foundation
import LedgerCore

// MARK: - Editable form state

struct TxCategoryRow: Identifiable, Equatable {
    var id = UUID()
    var categoryID: UUID?
    var amountText: String = ""
    var note: String = ""
}

struct TxShareParticipantRow: Identifiable, Equatable {
    var id = UUID()
    var participantID: UUID?
    var counterpartyID: UUID?
    var amountText: String = ""
}

/// 交易表单的全部可编辑字段（纯值类型，便于与初始快照比较判断是否有改动）。
struct TxEditorForm: Equatable {
    var kind: TransactionKind = .expense
    var amountText: String = ""
    var accountID: UUID?
    var targetAccountID: UUID?
    var targetAmountText: String = ""
    var date: Date = Date()
    var categoryRows: [TxCategoryRow] = [TxCategoryRow()]
    var tagIDs: [UUID] = []
    var counterpartyID: UUID?
    var note: String = ""
    var feeEnabled: Bool = false
    var feeAmountText: String = ""
    var feeAccountID: UUID?
    var feeCategoryID: UUID?
    var feeNote: String = ""
    var actualBalanceText: String = ""
    var adjustmentReason: String = ""
    var sharePayerKind: SharePayerKind = .iPaid
    var shareCurrencyCode: String = ""
    var sharePayerCounterpartyID: UUID?
    var shareParticipants: [TxShareParticipantRow] = []
    /// 用于“单行明细自动跟随总额/本人份额”的判断，不属于用户输入。
    var lastAutoAllocationText: String = ""
}

struct TxEditorError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// MARK: - Preview math (pure display helpers)

struct TxSharePreview: Equatable {
    var totalMinor: Int64?
    var othersMinor: Int64 = 0
    var ownMinor: Int64?
    var invalidParticipantRows: Bool = false
}

struct TxAllocationPreview: Equatable {
    var targetMinor: Int64?
    var allocatedMinor: Int64 = 0
    var remainingMinor: Int64?
    var invalidRowCount: Int = 0
}

struct TxAdjustmentPreview: Equatable {
    var bookMinor: Int64
    var actualMinor: Int64?
    var differenceMinor: Int64?
}

struct TxEqualSplitResult: Equatable {
    var ownMinor: Int64
    var participantMinors: [Int64]
    var isValid: Bool
}

@MainActor
enum TxEditorMath {
    static func accountCurrency(_ id: UUID?, store: LedgerStore) -> String? {
        guard let id, let account = store.projection.accountsByID[id] else { return nil }
        return account.currencyCode
    }

    /// 当前“分类明细 / 主金额”使用的币种。
    static func allocationCurrency(form: TxEditorForm, store: LedgerStore) -> String {
        switch form.kind {
        case .expense, .income, .adjustment, .transfer:
            return accountCurrency(form.accountID, store: store) ?? store.settings.defaultCurrencyCode
        case .sharedExpense:
            if form.sharePayerKind == .iPaid {
                return accountCurrency(form.accountID, store: store) ?? store.settings.defaultCurrencyCode
            }
            return form.shareCurrencyCode.isEmpty ? store.settings.defaultCurrencyCode : form.shareCurrencyCode
        default:
            return store.settings.defaultCurrencyCode
        }
    }

    static func parsedPositive(_ raw: String, currency: String) -> Int64? {
        let text = TxFormat.trimmed(raw)
        guard !text.isEmpty else { return nil }
        return try? MoneyParser.parse(text, currencyCode: currency, allowNegative: false, allowZero: false)
    }

    static func parsedActualBalance(_ raw: String, currency: String) -> Int64? {
        let text = TxFormat.trimmed(raw)
        guard !text.isEmpty else { return nil }
        return try? MoneyParser.parse(text, currencyCode: currency, allowNegative: true, allowZero: true)
    }

    static func sharePreview(form: TxEditorForm, store: LedgerStore) -> TxSharePreview {
        let currency = allocationCurrency(form: form, store: store)
        var preview = TxSharePreview()
        let total = parsedPositive(form.amountText, currency: currency)
        preview.totalMinor = total
        var others: Int64 = 0
        for row in form.shareParticipants {
            let text = TxFormat.trimmed(row.amountText)
            if text.isEmpty { continue }
            if let value = parsedPositive(text, currency: currency) {
                others = others &+ value
            } else {
                preview.invalidParticipantRows = true
            }
        }
        preview.othersMinor = others
        if let total {
            preview.ownMinor = total &- others
        }
        return preview
    }

    /// 等额辅助：按“我 + 参与人”均分总额，余数按 1 个最小货币单位依次分给“我、参与人 1、参与人 2…”，
    /// 预览可看到每人结果；合计始终精确等于总额。
    static func equalSplit(totalMinor: Int64, participantCount: Int) -> TxEqualSplitResult {
        let count = participantCount + 1
        guard count > 0, totalMinor > 0 else {
            return TxEqualSplitResult(ownMinor: 0, participantMinors: Array(repeating: 0, count: max(0, participantCount)), isValid: false)
        }
        let base = totalMinor / Int64(count)
        let remainder = Int(totalMinor % Int64(count))
        var amounts: [Int64] = []
        for index in 0..<count {
            amounts.append(base + (index < remainder ? 1 : 0))
        }
        let own = amounts.first ?? 0
        let participants = Array(amounts.dropFirst())
        let allPositive = own >= 0 && participants.allSatisfy { $0 > 0 }
        return TxEqualSplitResult(ownMinor: own, participantMinors: participants, isValid: allPositive)
    }

    /// 分类分配实时预览：目标金额（普通收支为总额，分账为本人份额）与各行已解析金额之和、剩余待分配。
    static func allocationPreview(form: TxEditorForm, store: LedgerStore) -> TxAllocationPreview {
        let currency = allocationCurrency(form: form, store: store)
        var preview = TxAllocationPreview()
        switch form.kind {
        case .expense, .income:
            preview.targetMinor = parsedPositive(form.amountText, currency: currency)
        case .sharedExpense:
            preview.targetMinor = sharePreview(form: form, store: store).ownMinor
        default:
            preview.targetMinor = nil
        }
        let rows = form.categoryRows
        var allocated: Int64 = 0
        for row in rows {
            let text = TxFormat.trimmed(row.amountText)
            if text.isEmpty, rows.count == 1, let target = preview.targetMinor {
                // 单行明细金额留空时视为跟随目标金额。
                allocated = allocated &+ target
                continue
            }
            if text.isEmpty { continue }
            if let value = parsedPositive(text, currency: currency) {
                allocated = allocated &+ value
            } else {
                preview.invalidRowCount += 1
            }
        }
        preview.allocatedMinor = allocated
        if let target = preview.targetMinor {
            preview.remainingMinor = target &- allocated
        }
        return preview
    }

    static func adjustmentPreview(form: TxEditorForm, store: LedgerStore, existingID: UUID?) -> TxAdjustmentPreview? {
        guard let accountID = form.accountID, let account = store.projection.accountsByID[accountID] else { return nil }
        let others = store.projection.transactions.filter { $0.logicalID != existingID }
        guard let book = try? BalanceEngine.balance(for: account, transactions: others, at: form.date, includeAtDate: true) else { return nil }
        let actual = parsedActualBalance(form.actualBalanceText, currency: account.currencyCode)
        var preview = TxAdjustmentPreview(bookMinor: book, actualMinor: actual, differenceMinor: nil)
        if let actual {
            preview.differenceMinor = actual &- book
        }
        return preview
    }
}

// MARK: - Draft builder (strict parsing; final validation stays in LedgerStore)

@MainActor
enum TxEditorBuilder {
    static func draft(
        from form: TxEditorForm,
        store: LedgerStore,
        existing: TransactionAggregate?,
        templateID: UUID?,
        hidden: Bool
    ) throws -> TransactionDraft {
        let note = optionalText(form.note)
        var draft = TransactionDraft(kind: form.kind, occurredAt: form.date)
        draft.eventTimeZoneID = existing?.eventTimeZoneID ?? store.settings.reportingTimeZoneID
        draft.note = note
        draft.tagIDs = form.tagIDs
        draft.counterpartyID = form.counterpartyID
        draft.source = existing?.source ?? (templateID != nil ? .template : .manual)
        draft.templateID = templateID ?? existing?.templateID

        switch form.kind {
        case .expense, .income:
            guard let accountID = form.accountID else { throw TxEditorError("请选择账户") }
            let currency = TxEditorMath.accountCurrency(accountID, store: store) ?? store.settings.defaultCurrencyCode
            let amount = try parseAmount(form.amountText, currency: currency, label: "交易")
            let direction: CategoryDirection = form.kind == .income ? .income : .expense
            let allocations = try buildAllocations(
                rows: form.categoryRows,
                store: store,
                currency: currency,
                direction: direction,
                requiredTotal: amount,
                singleRowFallbackText: form.amountText,
                hidden: hidden
            )
            draft.amountMinor = amount
            draft.accountID = accountID
            draft.allocations = allocations

        case .transfer:
            guard let accountID = form.accountID else { throw TxEditorError("请选择转出账户") }
            guard let targetAccountID = form.targetAccountID else { throw TxEditorError("请选择转入账户") }
            let sourceCurrency = TxEditorMath.accountCurrency(accountID, store: store) ?? store.settings.defaultCurrencyCode
            let targetCurrency = TxEditorMath.accountCurrency(targetAccountID, store: store) ?? store.settings.defaultCurrencyCode
            let sourceAmount = try parseAmount(form.amountText, currency: sourceCurrency, label: "转出")
            let targetAmount: Int64
            if sourceCurrency == targetCurrency {
                targetAmount = sourceAmount
            } else {
                targetAmount = try parseAmount(form.targetAmountText, currency: targetCurrency, label: "转入")
            }
            draft.amountMinor = sourceAmount
            draft.accountID = accountID
            draft.targetAccountID = targetAccountID
            draft.targetAmountMinor = targetAmount
            if form.feeEnabled {
                let feeAccountID = form.feeAccountID ?? accountID
                let feeCurrency = TxEditorMath.accountCurrency(feeAccountID, store: store) ?? sourceCurrency
                let feeAmount = try parseAmount(form.feeAmountText, currency: feeCurrency, label: "手续费")
                draft.fee = TransferFeeDraft(
                    accountID: feeAccountID,
                    amountMinor: feeAmount,
                    categoryID: form.feeCategoryID ?? defaultExpenseCategoryID(store: store),
                    note: optionalText(form.feeNote)
                )
            }

        case .adjustment:
            guard let accountID = form.accountID else { throw TxEditorError("请选择校准账户") }
            let currency = TxEditorMath.accountCurrency(accountID, store: store) ?? store.settings.defaultCurrencyCode
            let actual = try parseActualBalance(form.actualBalanceText, currency: currency)
            draft.accountID = accountID
            draft.adjustment = AdjustmentDraft(actualBalanceMinor: actual, reason: optionalText(form.adjustmentReason))

        case .sharedExpense:
            let payerKind = form.sharePayerKind
            let currency: String
            if payerKind == .iPaid {
                guard let accountID = form.accountID else { throw TxEditorError("“我先付”需要选择付款账户") }
                currency = TxEditorMath.accountCurrency(accountID, store: store) ?? store.settings.defaultCurrencyCode
                draft.accountID = accountID
            } else {
                guard !form.shareCurrencyCode.isEmpty else { throw TxEditorError("“别人先付”需要选择币种") }
                currency = form.shareCurrencyCode
                guard form.sharePayerCounterpartyID != nil else { throw TxEditorError("“别人先付”需要选择垫付联系人") }
                // “别人先付”不对应本人付款账户，必须为 nil。
                draft.accountID = nil
            }
            let total = try parseAmount(form.amountText, currency: currency, label: "分账总额")
            guard !form.shareParticipants.isEmpty else { throw TxEditorError("请至少添加一位参与分账的人") }
            var participants: [ShareParticipantDraft] = []
            var seenCounterparties = Set<UUID>()
            var othersTotal: Int64 = 0
            for (index, row) in form.shareParticipants.enumerated() {
                guard let counterpartyID = row.counterpartyID else {
                    throw TxEditorError("请为第 \(index + 1) 位参与人选择联系人")
                }
                let name = store.projection.counterpartiesByID[counterpartyID]?.name ?? "参与人 \(index + 1)"
                guard seenCounterparties.insert(counterpartyID).inserted else {
                    throw TxEditorError("参与人“\(name)”重复，请合并为一位再保存")
                }
                let allocated = try parseAmount(row.amountText, currency: currency, label: "参与人“\(name)”的分摊", allowZero: false)
                do {
                    othersTotal = try MoneyMath.add(othersTotal, allocated)
                } catch {
                    throw TxEditorError("参与人分摊金额合计超出可表示范围")
                }
                participants.append(ShareParticipantDraft(id: row.participantID, counterpartyID: counterpartyID, allocatedMinor: allocated))
            }
            guard othersTotal <= total else {
                throw TxEditorError("参与人分摊合计 \(TxFormat.money(othersTotal, currency, hidden: hidden)) 已超过分账总额 \(TxFormat.money(total, currency, hidden: hidden))；请调低参与人分摊或提高总额")
            }
            let own = total &- othersTotal
            if payerKind == .otherPaid && own <= 0 {
                throw TxEditorError("“别人先付”时本人份额必须大于 0；请调低参与人分摊，使本人仍有应承担份额")
            }
            draft.amountMinor = total
            draft.sharedExpense = SharedExpenseDraft(
                payerKind: payerKind,
                payerCounterpartyID: payerKind == .otherPaid ? form.sharePayerCounterpartyID : nil,
                currencyCode: currency,
                participants: participants
            )
            if own > 0 {
                draft.allocations = try buildAllocations(
                    rows: form.categoryRows,
                    store: store,
                    currency: currency,
                    direction: .expense,
                    requiredTotal: own,
                    singleRowFallbackText: nil,
                    hidden: hidden
                )
            } else {
                draft.allocations = []
            }
            if payerKind == .iPaid {
                // 校验 currencyCode 与付款账户币种一致（由账户推导，必然一致）。
                draft.sharedExpense?.currencyCode = currency
            }

        case .refund, .sharedSettlement:
            throw TxEditorError("退款/冲回与分账结算由专用流程维护，不支持常规编辑。")
        }
        return draft
    }

    private static func parseAmount(
        _ raw: String,
        currency: String,
        label: String,
        allowZero: Bool = false
    ) throws -> Int64 {
        let text = TxFormat.trimmed(raw)
        guard !text.isEmpty else { throw TxEditorError("请填写\(label)金额") }
        do {
            return try MoneyParser.parse(text, currencyCode: currency, allowNegative: false, allowZero: allowZero)
        } catch {
            throw TxEditorError("\(label)金额格式有误：\(error.localizedDescription)")
        }
    }

    private static func parseActualBalance(_ raw: String, currency: String) throws -> Int64 {
        let text = TxFormat.trimmed(raw)
        guard !text.isEmpty else { throw TxEditorError("请填写实际余额（可为负或为零）") }
        do {
            return try MoneyParser.parse(text, currencyCode: currency, allowNegative: true, allowZero: true)
        } catch {
            throw TxEditorError("实际余额格式有误：\(error.localizedDescription)")
        }
    }

    private static func optionalText(_ value: String) -> String? {
        let trimmed = TxFormat.trimmed(value)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func defaultExpenseCategoryID(store: LedgerStore) -> UUID {
        let unclassified = LedgerBootstrap.expenseUnclassifiedCategoryID
        if let category = store.projection.categoriesByID[unclassified], !category.archived {
            return unclassified
        }
        return store.expenseCategories.first(where: { !$0.archived })?.id ?? unclassified
    }

    private static func buildAllocations(
        rows: [TxCategoryRow],
        store: LedgerStore,
        currency: String,
        direction: CategoryDirection,
        requiredTotal: Int64,
        singleRowFallbackText: String?,
        hidden: Bool
    ) throws -> [AllocationDraft] {
        guard !rows.isEmpty else { throw TxEditorError("请至少添加一条分类明细") }
        var result: [AllocationDraft] = []
        var sum: Int64 = 0
        for (index, row) in rows.enumerated() {
            guard let categoryID = row.categoryID else {
                throw TxEditorError("第 \(index + 1) 条分类明细还没有选择分类")
            }
            guard let category = store.projection.categoriesByID[categoryID] else {
                throw TxEditorError("第 \(index + 1) 条分类明细引用的分类不存在，请重新选择")
            }
            guard category.direction == direction else {
                throw TxEditorError("分类“\(category.name)”不是\(direction.title)分类，请重新选择")
            }
            var raw = row.amountText
            if TxFormat.trimmed(raw).isEmpty, rows.count == 1, let fallback = singleRowFallbackText {
                raw = fallback
            }
            let amount = try parseAmount(raw, currency: currency, label: "分类“\(category.name)”的")
            do {
                sum = try MoneyMath.add(sum, amount)
            } catch {
                throw TxEditorError("分类明细金额合计超出可表示范围")
            }
            result.append(AllocationDraft(categoryID: categoryID, amountMinor: amount, note: optionalText(row.note)))
        }
        guard sum == requiredTotal else {
            let delta = requiredTotal >= sum ? requiredTotal &- sum : sum &- requiredTotal
            if sum < requiredTotal {
                throw TxEditorError("分类明细合计 \(TxFormat.money(sum, currency, hidden: hidden)) 少于目标 \(TxFormat.money(requiredTotal, currency, hidden: hidden))，还差 \(TxFormat.money(delta, currency, hidden: hidden))；请调整至精确相等后再保存")
            }
            throw TxEditorError("分类明细合计 \(TxFormat.money(sum, currency, hidden: hidden)) 超过目标 \(TxFormat.money(requiredTotal, currency, hidden: hidden)) \(TxFormat.money(delta, currency, hidden: hidden))；请调整至精确相等后再保存")
        }
        return result
    }
}
