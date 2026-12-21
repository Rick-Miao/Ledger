import Foundation

extension LedgerStore {
    /// 模板只允许收入/支出/转账；引用必须有效且未归档，绝不静默替换。
    func validatedTemplateDraft(_ input: TransactionDraft) throws -> TransactionDraft {
        guard input.kind == .expense || input.kind == .income || input.kind == .transfer else {
            throw LedgerStoreError.invalidInput("快速记账模板仅支持收入、支出与转账")
        }
        var draft = input
        draft.source = .manual
        draft.templateID = nil
        draft.occurredAt = nowProvider()
        draft.eventTimeZoneID = nil
        draft.note = normalizedOptionalText(input.note)
        draft.tagIDs = try validatedActiveTagIDs(input.tagIDs)
        if let cp = input.counterpartyID {
            guard let counterparty = projection.counterpartiesByID[cp], !counterparty.archived else {
                throw LedgerStoreError.invalidInput("模板引用的商家或交易对象不存在或已归档")
            }
            draft.counterpartyID = cp
        }

        switch input.kind {
        case .expense, .income:
            guard let accountID = input.accountID else {
                throw LedgerStoreError.invalidInput("模板需要选择有效账户")
            }
            let account = try activeTemplateAccount(accountID, label: "账户")
            if let amount = input.amountMinor, amount <= 0 {
                throw LedgerStoreError.invalidInput("模板金额必须大于 0，或留空让使用时填写")
            }
            let direction: CategoryDirection = input.kind == .expense ? .expense : .income
            guard !input.allocations.isEmpty else {
                throw LedgerStoreError.invalidInput("模板需要至少选择一个\(direction.title)分类")
            }
            var normalizedAllocations: [AllocationDraft] = []
            var sum: Int64 = 0
            var sumOverflow = false
            var allAmountsPresent = true
            for item in input.allocations {
                guard let categoryID = item.categoryID, let category = projection.categoriesByID[categoryID] else {
                    throw LedgerStoreError.invalidInput("模板引用的分类不存在")
                }
                if category.direction != direction {
                    throw LedgerStoreError.invalidInput("模板分类“\(category.name)”不是\(direction.title)分类")
                }
                if category.archived {
                    throw LedgerStoreError.invalidInput("模板引用的分类“\(category.name)”已归档，请先修复模板")
                }
                if let amount = item.amountMinor {
                    guard amount > 0 else { throw LedgerStoreError.invalidInput("模板分类金额必须大于 0，或留空让使用时填写") }
                    if let next = try? MoneyMath.add(sum, amount) { sum = next } else { sumOverflow = true }
                } else {
                    allAmountsPresent = false
                }
                normalizedAllocations.append(AllocationDraft(
                    categoryID: categoryID,
                    amountMinor: item.amountMinor,
                    note: normalizedOptionalText(item.note)
                ))
            }
            if let amount = input.amountMinor, allAmountsPresent {
                if sumOverflow || sum != amount {
                    throw LedgerStoreError.invalidInput("模板分类金额合计与总金额不一致")
                }
            }
            draft.kind = input.kind
            draft.accountID = account.id
            draft.allocations = normalizedAllocations
            draft.amountMinor = input.amountMinor
            draft.targetAccountID = nil
            draft.targetAmountMinor = nil
            draft.fee = nil
            draft.refundOriginalTransactionID = nil
            draft.refundLines = []
            draft.sharedExpense = nil
            draft.settlement = nil
            draft.adjustment = nil
            if input.targetAccountID != nil || input.targetAmountMinor != nil || input.fee != nil {
                // 不保留与类型无关的陈旧字段。
            }

        case .transfer:
            guard let sourceID = input.accountID else { throw LedgerStoreError.invalidInput("转账模板需要选择转出账户") }
            guard let targetID = input.targetAccountID else { throw LedgerStoreError.invalidInput("转账模板需要选择转入账户") }
            let source = try activeTemplateAccount(sourceID, label: "转出账户")
            let target = try activeTemplateAccount(targetID, label: "转入账户")
            guard source.id != target.id else { throw LedgerStoreError.invalidInput("转出账户与转入账户不能相同") }
            if let amount = input.amountMinor, amount <= 0 {
                throw LedgerStoreError.invalidInput("模板金额必须大于 0，或留空让使用时填写")
            }
            if let targetAmount = input.targetAmountMinor, targetAmount <= 0 {
                throw LedgerStoreError.invalidInput("转入金额必须大于 0，或留空让使用时填写")
            }
            if let amount = input.amountMinor, let targetAmount = input.targetAmountMinor,
               source.currencyCode == target.currencyCode, amount != targetAmount {
                throw LedgerStoreError.invalidInput("同币种转账模板两端金额必须相等，或留空让使用时填写")
            }
            var feeDraft: TransferFeeDraft?
            if let feeInput = input.fee {
                let feeAccount: Account
                if let feeAccountID = feeInput.accountID {
                    feeAccount = try activeTemplateAccount(feeAccountID, label: "手续费账户")
                } else {
                    feeAccount = source
                }
                if let amount = feeInput.amountMinor, amount <= 0 {
                    throw LedgerStoreError.invalidInput("手续费金额必须大于 0，或留空让使用时填写")
                }
                let category = feeInput.categoryID ?? LedgerBootstrap.expenseUnclassifiedCategoryID
                guard let feeCategory = projection.categoriesByID[category], feeCategory.direction == .expense, !feeCategory.archived else {
                    throw LedgerStoreError.invalidInput("手续费模板引用的支出分类不存在或已归档")
                }
                feeDraft = TransferFeeDraft(
                    accountID: feeAccount.id,
                    amountMinor: feeInput.amountMinor,
                    categoryID: feeCategory.id,
                    note: normalizedOptionalText(feeInput.note)
                )
            }
            draft.kind = .transfer
            draft.accountID = source.id
            draft.amountMinor = input.amountMinor
            draft.targetAccountID = target.id
            draft.targetAmountMinor = input.targetAmountMinor
            draft.fee = feeDraft
            draft.allocations = []
            draft.refundOriginalTransactionID = nil
            draft.refundLines = []
            draft.sharedExpense = nil
            draft.settlement = nil
            draft.adjustment = nil

        default:
            throw LedgerStoreError.invalidInput("快速记账模板仅支持收入、支出与转账")
        }
        return draft
    }

    private func activeTemplateAccount(_ id: UUID, label: String) throws -> Account {
        guard let account = projection.accountsByID[id] else {
            throw LedgerStoreError.invalidInput("模板引用的\(label)不存在")
        }
        if account.isSystem { throw LedgerStoreError.invalidInput("模板不能使用系统分账往来账户") }
        if account.isArchived {
            throw LedgerStoreError.invalidInput("模板引用的账户“\(account.name)”已归档，请先修复模板")
        }
        return account
    }

    private func validatedActiveTagIDs(_ ids: [UUID]) throws -> [UUID] {
        var result: [UUID] = []
        for id in ids where !result.contains(id) {
            guard let tag = projection.tagsByID[id] else {
                throw LedgerStoreError.invalidInput("模板引用的标签不存在")
            }
            if tag.archived { throw LedgerStoreError.invalidInput("模板引用的标签“\(tag.name)”已归档，请先修复模板") }
            result.append(id)
        }
        return result
    }

    private func normalizedOptionalText(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func validateTemplateName(_ raw: String, excluding id: UUID?) throws -> String {
        let name = try validateName(raw, label: "模板", maxLength: 40)
        let normalized = name.lowercased()
        if projection.templates.contains(where: { $0.id != id && $0.name.lowercased() == normalized }) {
            throw LedgerStoreError.duplicateName(name)
        }
        return name
    }

    @discardableResult
    public func createTemplate(_ template: TransactionTemplate) async throws -> TransactionTemplate {
        var candidate = template
        if candidate.id == UUID() { candidate.id = UUID() }
        if projection.templates.contains(where: { $0.id == candidate.id }) {
            throw LedgerStoreError.invalidInput("模板 ID 已存在，请重试")
        }
        candidate.name = try validateTemplateName(candidate.name, excluding: nil)
        candidate.defaultDraft = try validatedTemplateDraft(candidate.defaultDraft)
        candidate.archived = false
        candidate.sortOrder = (projection.templates.map(\.sortOrder).max() ?? -1) + 1
        let now = nowProvider()
        candidate.createdAt = now
        candidate.updatedAt = now
        let record = try makeEntityRecord(entityType: .template, logicalID: candidate.id, payload: candidate, now: now)
        try await commit(upserts: [record])
        return candidate
    }

    @discardableResult
    public func updateTemplate(_ template: TransactionTemplate) async throws -> TransactionTemplate {
        guard let existing = projection.templates.first(where: { $0.id == template.id }) else {
            throw LedgerStoreError.notFound("模板")
        }
        var candidate = template
        candidate.name = try validateTemplateName(candidate.name, excluding: existing.id)
        candidate.defaultDraft = try validatedTemplateDraft(candidate.defaultDraft)
        candidate.archived = existing.archived
        candidate.sortOrder = existing.sortOrder
        candidate.createdAt = existing.createdAt
        let now = nowProvider()
        candidate.updatedAt = now
        let record = try makeEntityRecord(entityType: .template, logicalID: candidate.id, payload: candidate, now: now)
        try await commit(upserts: [record])
        return candidate
    }

    public func setTemplateArchived(id: UUID, archived: Bool) async throws {
        guard var template = projection.templates.first(where: { $0.id == id }) else {
            throw LedgerStoreError.notFound("模板")
        }
        guard template.archived != archived else { return }
        template.archived = archived
        let now = nowProvider()
        template.updatedAt = now
        let record = try makeEntityRecord(entityType: .template, logicalID: id, payload: template, now: now)
        try await commit(upserts: [record])
    }

    /// 模板停用/删除不影响已生成交易；物理删除使用 tombstone，不产生额外账务。
    public func deleteTemplate(id: UUID) async throws {
        guard let template = projection.templates.first(where: { $0.id == id }) else {
            throw LedgerStoreError.notFound("模板")
        }
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .template, logicalID: id, payload: template, now: now, deletedAt: now)
        try await commit(upserts: [record])
    }

    public func reorderTemplates(_ orderedIDs: [UUID]) async throws {
        try await reorderSimpleEntity(
            orderedIDs,
            type: .template,
            items: projection.templates,
            id: \.id,
            sortOrder: \.sortOrder,
            update: { item, order in
                var copy = item
                copy.sortOrder = order
                return copy
            }
        )
    }

    /// 使用模板：仅生成预填草稿（金额可为空），不自动入账；引用失效时明确报错，不替换账户/分类。
    public func draftForUsingTemplate(id: UUID, now: Date? = nil) throws -> TransactionDraft {
        guard let template = projection.templates.first(where: { $0.id == id }) else {
            throw LedgerStoreError.notFound("模板")
        }
        guard !template.archived else {
            throw LedgerStoreError.notAllowed("模板“\(template.name)”已停用，请先启用或编辑模板")
        }
        let checked = try validatedTemplateDraft(template.defaultDraft)
        var draft = checked
        draft.occurredAt = now ?? nowProvider()
        draft.eventTimeZoneID = projection.settings.reportingTimeZoneID
        draft.source = .template
        draft.templateID = template.id
        return draft
    }
}
