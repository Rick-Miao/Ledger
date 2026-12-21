import Foundation

extension LedgerStore {
    // MARK: - Draft helpers

    func makeValidationContext(
        now: Date,
        extraAccounts: [Account] = [],
        existing: TransactionAggregate? = nil
    ) -> TransactionValidationContext {
        var transactions = projection.transactions
        if let existing, !transactions.contains(where: { $0.logicalID == existing.logicalID }) {
            transactions.append(existing)
        }
        return TransactionValidationContext(
            accounts: projection.accounts + extraAccounts,
            accountTypes: projection.accountTypes,
            categories: projection.categories,
            tags: projection.tags,
            counterparties: projection.counterparties,
            existingTransactions: transactions,
            now: now,
            reportingTimeZoneID: projection.settings.reportingTimeZoneID
        )
    }

    private struct PreparedInternalAccounts {
        var accounts: [Account] = []
        var records: [StoredRecord] = []
    }

    /// 为分账/结算按需准备内部应收/应付账户；只创建记录，不在此处提交，保证与交易原子成功/失败。
    private func prepareSystemAccounts(for draft: TransactionDraft, existing: TransactionAggregate?, now: Date) throws -> PreparedInternalAccounts {
        var required: [(SystemAccountKind, String)] = []
        switch draft.kind {
        case .sharedExpense:
            guard let shared = draft.sharedExpense else { return PreparedInternalAccounts() }
            switch shared.payerKind {
            case .iPaid:
                if let accountID = draft.accountID, let account = projection.accountsByID[accountID] {
                    required.append((.receivable, account.currencyCode))
                }
            case .otherPaid:
                if let code = shared.currencyCode, CurrencyCatalog.currency(for: code) != nil {
                    required.append((.payable, code.uppercased()))
                }
            }
        case .sharedSettlement:
            if let originalID = draft.settlement?.originalTransactionID,
               let original = projection.transactionWinners[originalID],
               let shared = original.sharedExpenseDetails {
                required.append((shared.payerKind == .iPaid ? .receivable : .payable, shared.currencyCode))
            }
        default:
            break
        }

        var prepared = PreparedInternalAccounts()
        for (kind, currency) in required {
            let deterministicID = DeterministicID.systemAccountID(kind: kind, currencyCode: currency)
            if let existingAccount = projection.accountsByID[deterministicID] {
                if existingAccount.systemKind == kind && existingAccount.currencyCode == currency { continue }
            }
            // 若已存在同 kind/currency 的系统账户（理论上只应是确定性 ID），不重复创建。
            if projection.accounts.contains(where: { $0.systemKind == kind && $0.currencyCode == currency }) { continue }

            let nature: AccountNature = kind == .receivable ? .asset : .liability
            let preferredTypeID = DeterministicID.uuid(kind == .receivable ? "accountType.otherAsset" : "accountType.otherLiability")
            let chosenType = projection.accountTypes.first(where: { $0.id == preferredTypeID && !$0.archived })
                ?? projection.accountTypes.first(where: { $0.nature == nature && !$0.archived && !$0.isCreditCard })
            guard let chosenType else {
                throw LedgerStoreError.dataIncomplete("没有可用的\(nature.title)类型账户来创建系统分账往来账户；请先在账户类型中恢复或新增一个\(nature.title)类型。")
            }
            let icon = kind == .receivable ? "arrow.down.left.circle.fill" : "arrow.up.right.circle.fill"
            let color = kind == .receivable ? "#34C759" : "#FF9500"
            let account = Account(
                id: deterministicID,
                name: "\(kind.accountNamePrefix) \(currency)",
                typeID: chosenType.id,
                groupID: nil,
                currencyCode: currency,
                initialBalanceMinor: 0,
                openingDate: .distantPast,
                icon: icon,
                colorHex: color,
                sortOrder: (projection.accounts.map(\.sortOrder).max() ?? 9_000) + 1,
                isHidden: false,
                isArchived: false,
                systemKind: kind
            )
            prepared.accounts.append(account)
            prepared.records.append(try makeEntityRecord(entityType: .account, logicalID: account.id, payload: account, now: now))
        }
        return prepared
    }

    // MARK: - Create / update / delete

    /// 新建交易。`requestID` 是调用方在一次保存尝试中固定的幂等键：双击、重试或网络失败重试只产生一笔逻辑交易。
    @discardableResult
    public func createTransaction(_ draft: TransactionDraft, requestID: UUID) async throws -> TransactionAggregate {
        let now = nowProvider()
        let key = requestID.uuidString
        if let mapped = projection.requestKeyToLogicalID[key] {
            if let existing = projection.transactionWinners[mapped], existing.deletedAt == nil {
                return existing
            }
            throw LedgerStoreError.notFound("请求对应的交易")
        }
        let prepared = try prepareSystemAccounts(for: draft, existing: nil, now: now)
        let context = makeValidationContext(now: now, extraAccounts: prepared.accounts)
        let logicalID = UUID()
        let aggregate = try TransactionValidator.build(
            draft: draft,
            logicalID: logicalID,
            existing: nil,
            idempotencyKey: key,
            context: context
        )
        let record = try makeTransactionRecord(aggregate: aggregate, parentRevisionID: nil, now: now)
        try await commit(upserts: prepared.records + [record])
        guard let winner = projection.transactionWinners[logicalID] else {
            throw LedgerStoreError.dataIncomplete("交易已保存但投影未找到，请刷新后重试")
        }
        return winner
    }

    /// 编辑交易。原交易有退款/冲回或结算关联时由 TransactionValidator 给出明确阻止原因。
    @discardableResult
    public func updateTransaction(id: UUID, draft: TransactionDraft, requestID: UUID) async throws -> TransactionAggregate {
        let now = nowProvider()
        let key = requestID.uuidString
        if let mapped = projection.requestKeyToLogicalID[key] {
            if mapped == id, let existing = projection.transactionWinners[id], existing.deletedAt == nil {
                return existing
            }
            throw LedgerStoreError.conflict("该保存请求已用于其他交易，请重新打开编辑")
        }
        guard let existing = projection.transactionWinners[id], existing.deletedAt == nil else {
            throw LedgerStoreError.notFound("交易，可能已被删除")
        }
        guard let parentRevisionID = projection.transactionWinnerRevisionIDs[id] else {
            throw LedgerStoreError.dataIncomplete("找不到当前有效 revision，请刷新后重试")
        }
        var normalized = draft
        normalized.source = existing.source
        normalized.templateID = existing.templateID
        normalized.occurredAt = draft.occurredAt
        let prepared = try prepareSystemAccounts(for: normalized, existing: existing, now: now)
        let context = makeValidationContext(now: now, extraAccounts: prepared.accounts, existing: existing)
        let aggregate = try TransactionValidator.build(
            draft: normalized,
            logicalID: id,
            existing: existing,
            idempotencyKey: key,
            occurrenceKey: existing.occurrenceKey,
            importBatchID: existing.importBatchID,
            importExternalID: existing.importExternalID,
            templateID: existing.templateID,
            recurringRuleID: existing.recurringRuleID,
            context: context
        )
        let record = try makeTransactionRecord(aggregate: aggregate, parentRevisionID: parentRevisionID, now: now)
        try await commit(upserts: prepared.records + [record])
        guard let winner = projection.transactionWinners[id], winner.deletedAt == nil else {
            throw LedgerStoreError.dataIncomplete("交易已保存但无法投影，请查看数据检查")
        }
        return winner
    }

    /// 删除交易：原交易有关联退款/结算时阻止；删除退款/结算本身允许以释放关联。删除为 tombstone revision，可撤销。
    public func deleteTransaction(id: UUID, requestID: UUID) async throws {
        let now = nowProvider()
        let key = requestID.uuidString
        if let mapped = projection.requestKeyToLogicalID[key] {
            if mapped == id { return }
            throw LedgerStoreError.conflict("该删除请求已用于其他交易")
        }
        guard let existing = projection.transactionWinners[id], existing.deletedAt == nil else {
            throw LedgerStoreError.notFound("交易，可能已被删除")
        }
        try TransactionValidator.validateDeletion(transaction: existing, in: projection.nonDeletedWinnerAggregates)
        guard let parent = projection.transactionWinnerRevisionIDs[id] else {
            throw LedgerStoreError.dataIncomplete("找不到当前有效 revision")
        }
        var tombstone = existing
        tombstone.deletedAt = now
        tombstone.updatedAt = now
        tombstone.idempotencyKey = key
        let record = try makeTransactionRecord(aggregate: tombstone, parentRevisionID: parent, now: now)
        try await commit(upserts: [record])
    }

    /// 撤销单笔删除（检查关联/余额约束后以新 revision 恢复同一逻辑交易，不创建重复记录）。
    @discardableResult
    public func restoreDeletedTransaction(id: UUID, requestID: UUID) async throws -> TransactionAggregate {
        let now = nowProvider()
        let key = requestID.uuidString
        if let mapped = projection.requestKeyToLogicalID[key], mapped == id,
           let current = projection.transactionWinners[id], current.deletedAt == nil {
            return current
        }
        guard let existing = projection.transactionWinners[id], existing.deletedAt != nil else {
            throw LedgerStoreError.notFound("已删除的交易")
        }
        guard let parent = projection.transactionWinnerRevisionIDs[id] else {
            throw LedgerStoreError.dataIncomplete("找不到当前 revision")
        }
        var restored = existing
        restored.deletedAt = nil
        restored.updatedAt = now
        restored.idempotencyKey = key
        let audit = TransactionIntegrityAuditor.audit(
            candidates: projection.nonDeletedWinnerAggregates + [restored],
            accounts: projection.accounts,
            accountTypes: projection.accountTypes,
            categories: projection.categories,
            tags: projection.tags,
            counterparties: projection.counterparties,
            now: now
        )
        if audit.invalidIDs.contains(id) {
            let message = audit.issues.first(where: { $0.logicalID == id })?.message ?? "数据约束已变化"
            throw LedgerStoreError.notAllowed("无法撤销删除：\(message)")
        }
        let record = try makeTransactionRecord(aggregate: restored, parentRevisionID: parent, now: now)
        try await commit(upserts: [record])
        guard let winner = projection.transactionWinners[id] else {
            throw LedgerStoreError.dataIncomplete("撤销后无法投影")
        }
        return winner
    }

    /// 批量撤销删除；全部恢复通过完整性审计后一次提交，任何一笔不合法则整批不执行。
    public func restoreDeletedTransactions(ids: [UUID], requestID: UUID) async throws {
        let uniqueIDs = stableUnique(ids)
        guard !uniqueIDs.isEmpty else { return }
        let now = nowProvider()
        let batchKeys = uniqueIDs.map { batchKey(requestID, $0) }
        if batchKeys.allSatisfy({ projection.requestKeyToLogicalID[$0] != nil }) { return }
        if batchKeys.contains(where: { projection.requestKeyToLogicalID[$0] != nil }) {
            throw LedgerStoreError.conflict("批量撤销请求状态不一致，请刷新后重试")
        }
        var restoredList: [TransactionAggregate] = []
        var records: [StoredRecord] = []
        for id in uniqueIDs {
            guard let existing = projection.transactionWinners[id], existing.deletedAt != nil else {
                throw LedgerStoreError.notFound("已删除的交易")
            }
            guard let parent = projection.transactionWinnerRevisionIDs[id] else {
                throw LedgerStoreError.dataIncomplete("找不到当前 revision")
            }
            var restored = existing
            restored.deletedAt = nil
            restored.updatedAt = now
            restored.idempotencyKey = batchKey(requestID, id)
            restoredList.append(restored)
            records.append(try makeTransactionRecord(aggregate: restored, parentRevisionID: parent, now: now))
        }
        let audit = TransactionIntegrityAuditor.audit(
            candidates: projection.nonDeletedWinnerAggregates + restoredList,
            accounts: projection.accounts,
            accountTypes: projection.accountTypes,
            categories: projection.categories,
            tags: projection.tags,
            counterparties: projection.counterparties,
            now: now
        )
        if let invalid = restoredList.first(where: { audit.invalidIDs.contains($0.logicalID) }) {
            let message = audit.issues.first(where: { $0.logicalID == invalid.logicalID })?.message ?? "数据约束已变化"
            throw LedgerStoreError.notAllowed("无法撤销删除：\(message)")
        }
        try await commit(upserts: records)
    }

    // MARK: - Batch operations

    private func stableUnique(_ ids: [UUID]) -> [UUID] {
        var seen: Set<UUID> = []
        var result: [UUID] = []
        for id in ids where seen.insert(id).inserted { result.append(id) }
        return result
    }

    private func batchKey(_ requestID: UUID, _ transactionID: UUID) -> String {
        "\(requestID.uuidString)#\(transactionID.uuidString)"
    }

    private func selectedTransactionsForBatch(_ ids: [UUID], requestID: UUID) throws -> [TransactionAggregate] {
        let uniqueIDs = stableUnique(ids)
        guard !uniqueIDs.isEmpty else { throw LedgerStoreError.batchNotApplicable("请先选择至少一笔交易") }
        var result: [TransactionAggregate] = []
        for id in uniqueIDs {
            guard let transaction = projection.transactionWinners[id], transaction.deletedAt == nil else {
                throw LedgerStoreError.batchNotApplicable("所选交易中有记录不存在或已被删除；整批未执行")
            }
            result.append(transaction)
        }
        let keys = uniqueIDs.map { batchKey(requestID, $0) }
        if keys.allSatisfy({ projection.requestKeyToLogicalID[$0] != nil }) {
            return result
        }
        if keys.contains(where: { projection.requestKeyToLogicalID[$0] != nil }) {
            throw LedgerStoreError.conflict("批量请求状态不一致，请刷新后重试")
        }
        return result
    }

    /// 校验交易是否适合“仅元数据/分类”的批量修改：退款与结算快照、已存在关联的原始交易必须由关联流程处理。
    private func ensureBatchEditable(_ transaction: TransactionAggregate, allowCategoryEdit: Bool) throws {
        switch transaction.kind {
        case .expense, .income:
            let refunds = TransactionValidator.linkedRefunds(for: transaction.logicalID, in: projection.nonDeletedWinnerAggregates, excluding: transaction.logicalID)
            if !refunds.isEmpty {
                throw LedgerStoreError.batchNotApplicable("交易存在关联退款/冲回，不能批量修改；请先处理关联项（整批未执行）")
            }
        case .sharedExpense:
            let settlements = TransactionValidator.linkedSettlements(for: transaction.logicalID, in: projection.nonDeletedWinnerAggregates, excluding: transaction.logicalID)
            if !settlements.isEmpty {
                throw LedgerStoreError.batchNotApplicable("分账交易已有结算，不能批量修改；请先撤销相关结算（整批未执行）")
            }
            if allowCategoryEdit {
                throw LedgerStoreError.batchNotApplicable("批量改分类仅适用于收入和支出交易；个人分账请逐笔编辑")
            }
        case .refund:
            throw LedgerStoreError.batchNotApplicable("退款/冲回的分类、标签和商家是原交易快照，不能批量修改；如需变更请删除退款后重新录入")
        case .sharedSettlement:
            throw LedgerStoreError.batchNotApplicable("分账结算不参与分类/标签/商家批量修改")
        case .transfer, .adjustment:
            if allowCategoryEdit {
                throw LedgerStoreError.batchNotApplicable("批量改分类仅适用于收入和支出交易；转账、校准没有收支分类")
            }
        }
    }

    /// 批量改分类：仅同类型（同为收入或同为支出）、同币种、无退款关联的交易。原子成功或整批拒绝。
    @discardableResult
    public func batchChangeCategory(ids: [UUID], categoryID: UUID, requestID: UUID) async throws -> [TransactionAggregate] {
        let uniqueIDs = stableUnique(ids)
        let selected = try selectedTransactionsForBatch(uniqueIDs, requestID: requestID)
        let now = nowProvider()
        let keys = uniqueIDs.map { batchKey(requestID, $0) }
        if keys.allSatisfy({ projection.requestKeyToLogicalID[$0] != nil }) {
            return uniqueIDs.compactMap { projection.transactionWinners[$0] }
        }
        guard let category = projection.categoriesByID[categoryID], !category.archived else {
            throw LedgerStoreError.batchNotApplicable("目标分类不存在或已归档；整批未执行")
        }
        let targetDirection: CategoryDirection
        switch selected[0].kind {
        case .expense: targetDirection = .expense
        case .income: targetDirection = .income
        default:
            throw LedgerStoreError.batchNotApplicable("批量改分类仅适用于收入和支出交易（且所选交易需同为收入或同为支出）；整批未执行")
        }
        guard category.direction == targetDirection else {
            throw LedgerStoreError.batchNotApplicable("目标分类必须是\(targetDirection.title)分类；整批未执行")
        }
        let currencies = Set(selected.compactMap { $0.allocations.first?.currencyCode })
        guard currencies.count == 1, let currency = currencies.first else {
            throw LedgerStoreError.batchNotApplicable("所选交易币种不一致或缺少分类分配；批量改分类要求同币种；整批未执行")
        }
        for transaction in selected {
            guard transaction.kind == selected[0].kind else {
                throw LedgerStoreError.batchNotApplicable("所选交易类型不一致；批量改分类要求同为收入或同为支出；整批未执行")
            }
            guard transaction.allocations.allSatisfy({ $0.currencyCode == currency }), !transaction.allocations.isEmpty else {
                throw LedgerStoreError.batchNotApplicable("所选交易币种或分类明细不一致；整批未执行")
            }
            try ensureBatchEditable(transaction, allowCategoryEdit: true)
        }
        var records: [StoredRecord] = []
        for (index, transaction) in selected.enumerated() {
            guard let parent = projection.transactionWinnerRevisionIDs[transaction.logicalID] else {
                throw LedgerStoreError.dataIncomplete("找不到当前 revision")
            }
            var copy = transaction
            for allocationIndex in copy.allocations.indices {
                copy.allocations[allocationIndex].categoryID = categoryID
            }
            copy.updatedAt = now
            copy.idempotencyKey = keys[index]
            records.append(try makeTransactionRecord(aggregate: copy, parentRevisionID: parent, now: now))
        }
        try await commit(upserts: records)
        return uniqueIDs.compactMap { projection.transactionWinners[$0] }
    }

    /// 批量修改标签：set 提供时替换整个标签集；否则在原有基础上增删。仅适用于无关联快照的普通交易。
    @discardableResult
    public func batchUpdateTags(
        ids: [UUID],
        setTagIDs: [UUID]? = nil,
        addTagIDs: [UUID] = [],
        removeTagIDs: [UUID] = [],
        requestID: UUID
    ) async throws -> [TransactionAggregate] {
        let uniqueIDs = stableUnique(ids)
        let selected = try selectedTransactionsForBatch(uniqueIDs, requestID: requestID)
        let now = nowProvider()
        let keys = uniqueIDs.map { batchKey(requestID, $0) }
        if keys.allSatisfy({ projection.requestKeyToLogicalID[$0] != nil }) {
            return uniqueIDs.compactMap { projection.transactionWinners[$0] }
        }
        if setTagIDs == nil && addTagIDs.isEmpty && removeTagIDs.isEmpty {
            throw LedgerStoreError.batchNotApplicable("请选择要替换、添加或移除的标签；整批未执行")
        }
        let addOrSet = setTagIDs ?? addTagIDs
        for tagID in stableUnique(addOrSet) {
            guard let tag = projection.tagsByID[tagID] else {
                throw LedgerStoreError.batchNotApplicable("所选标签不存在；整批未执行")
            }
            if tag.archived {
                throw LedgerStoreError.batchNotApplicable("标签“\(tag.name)”已归档，不能加入新交易；整批未执行")
            }
        }
        for transaction in selected {
            try ensureBatchEditable(transaction, allowCategoryEdit: false)
        }
        let setUnique = setTagIDs.map { stableUnique($0) }
        let addUnique = stableUnique(addTagIDs)
        let removeSet = Set(removeTagIDs)
        var records: [StoredRecord] = []
        for (index, transaction) in selected.enumerated() {
            guard let parent = projection.transactionWinnerRevisionIDs[transaction.logicalID] else {
                throw LedgerStoreError.dataIncomplete("找不到当前 revision")
            }
            var copy = transaction
            if let setUnique {
                copy.tagIDs = setUnique
            } else {
                var next = copy.tagIDs.filter { !removeSet.contains($0) }
                for tagID in addUnique where !next.contains(tagID) { next.append(tagID) }
                copy.tagIDs = next
            }
            copy.updatedAt = now
            copy.idempotencyKey = keys[index]
            records.append(try makeTransactionRecord(aggregate: copy, parentRevisionID: parent, now: now))
        }
        try await commit(upserts: records)
        return uniqueIDs.compactMap { projection.transactionWinners[$0] }
    }

    /// 批量设置/清除商家或交易对象；不允许修改退款快照或已关联的分账原交易。
    @discardableResult
    public func batchUpdateCounterparty(ids: [UUID], counterpartyID: UUID?, requestID: UUID) async throws -> [TransactionAggregate] {
        let uniqueIDs = stableUnique(ids)
        let selected = try selectedTransactionsForBatch(uniqueIDs, requestID: requestID)
        let now = nowProvider()
        let keys = uniqueIDs.map { batchKey(requestID, $0) }
        if keys.allSatisfy({ projection.requestKeyToLogicalID[$0] != nil }) {
            return uniqueIDs.compactMap { projection.transactionWinners[$0] }
        }
        if let counterpartyID {
            guard let target = projection.counterpartiesByID[counterpartyID] else {
                throw LedgerStoreError.batchNotApplicable("所选商家/交易对象不存在；整批未执行")
            }
            if target.archived {
                throw LedgerStoreError.batchNotApplicable("交易对象“\(target.name)”已归档，不能用于新交易；整批未执行")
            }
        }
        for transaction in selected {
            try ensureBatchEditable(transaction, allowCategoryEdit: false)
            if transaction.kind == .transfer || transaction.kind == .adjustment {
                // 转账与校准允许保存商家等元数据，但需要走普通编辑以确保字段合法；批量仅对收支类开放更安全。
                throw LedgerStoreError.batchNotApplicable("批量修改商家仅适用于收入、支出和未结算的个人分账；转账/校准请逐笔编辑")
            }
        }
        var records: [StoredRecord] = []
        for (index, transaction) in selected.enumerated() {
            guard let parent = projection.transactionWinnerRevisionIDs[transaction.logicalID] else {
                throw LedgerStoreError.dataIncomplete("找不到当前 revision")
            }
            var copy = transaction
            copy.counterpartyID = counterpartyID
            copy.updatedAt = now
            copy.idempotencyKey = keys[index]
            records.append(try makeTransactionRecord(aggregate: copy, parentRevisionID: parent, now: now))
        }
        try await commit(upserts: records)
        return uniqueIDs.compactMap { projection.transactionWinners[$0] }
    }

    /// 批量删除：整批校验全部依赖；任何一笔不合法则整批不删除。可通过 restoreDeletedTransactions 原子撤销。
    public func batchDeleteTransactions(ids: [UUID], requestID: UUID) async throws {
        let uniqueIDs = stableUnique(ids)
        guard !uniqueIDs.isEmpty else { return }
        let now = nowProvider()
        let keys = uniqueIDs.map { batchKey(requestID, $0) }
        if keys.allSatisfy({ projection.requestKeyToLogicalID[$0] != nil }) { return }
        if keys.contains(where: { projection.requestKeyToLogicalID[$0] != nil }) {
            throw LedgerStoreError.conflict("批量删除请求状态不一致，请刷新后重试")
        }
        let allNonDeleted = projection.nonDeletedWinnerAggregates
        var selected: [TransactionAggregate] = []
        for id in uniqueIDs {
            guard let tx = projection.transactionWinners[id], tx.deletedAt == nil else {
                throw LedgerStoreError.batchNotApplicable("所选交易中有记录不存在或已被删除；整批未删除")
            }
            do {
                try TransactionValidator.validateDeletion(transaction: tx, in: allNonDeleted)
            } catch {
                throw LedgerStoreError.batchNotApplicable("整批未删除：有一笔交易不能删除——\(error.localizedDescription)")
            }
            selected.append(tx)
        }
        var records: [StoredRecord] = []
        for (index, tx) in selected.enumerated() {
            guard let parent = projection.transactionWinnerRevisionIDs[tx.logicalID] else {
                throw LedgerStoreError.dataIncomplete("找不到当前 revision")
            }
            var tombstone = tx
            tombstone.deletedAt = now
            tombstone.updatedAt = now
            tombstone.idempotencyKey = keys[index]
            records.append(try makeTransactionRecord(aggregate: tombstone, parentRevisionID: parent, now: now))
        }
        try await commit(upserts: records)
    }
}

public extension TransactionAggregate {
    /// 将交易聚合还原成可编辑草稿（不含 id/时间元数据；保存走 updateTransaction，幂等由调用方 requestID 保证）。
    func editDraft() -> TransactionDraft {
        var draft = TransactionDraft(
            kind: kind,
            occurredAt: occurredAt,
            eventTimeZoneID: eventTimeZoneID,
            note: note,
            tagIDs: tagIDs,
            counterpartyID: counterpartyID,
            source: source,
            templateID: templateID
        )
        switch kind {
        case .expense, .income:
            draft.amountMinor = allocations.filter { $0.signedAmountMinor > 0 }.reduce(0) { $0 + $1.signedAmountMinor }
            draft.accountID = postings.first(where: { !$0.role.isInternal })?.accountID
            draft.allocations = allocations.filter { $0.signedAmountMinor > 0 }.map {
                AllocationDraft(categoryID: $0.categoryID, amountMinor: $0.signedAmountMinor, note: $0.note)
            }

        case .transfer:
            if let details = transferDetails {
                draft.amountMinor = details.sourceAmountMinor
                draft.accountID = details.sourceAccountID
                draft.targetAccountID = details.targetAccountID
                draft.targetAmountMinor = details.targetAmountMinor
                if let fee = details.fee {
                    draft.fee = TransferFeeDraft(accountID: fee.accountID, amountMinor: fee.amountMinor, categoryID: fee.categoryID, note: fee.note)
                }
            }

        case .adjustment:
            if let details = adjustmentDetails {
                draft.accountID = details.accountID
                draft.adjustment = AdjustmentDraft(actualBalanceMinor: details.actualBalanceMinor, reason: details.reason)
            }

        case .refund:
            if let details = refundDetails {
                draft.refundOriginalTransactionID = details.originalTransactionID
                draft.amountMinor = details.lines.reduce(0) { $0 + $1.amountMinor }
                draft.accountID = postings.first?.accountID
                draft.refundLines = details.lines.map { line in
                    let note = allocations.first(where: { $0.originalAllocationID == line.originalAllocationID })?.note
                    return RefundLineDraft(originalAllocationID: line.originalAllocationID, amountMinor: line.amountMinor, note: note)
                }
            }

        case .sharedExpense:
            if let details = sharedExpenseDetails {
                draft.amountMinor = details.totalMinor
                draft.accountID = details.payerAccountID
                draft.allocations = allocations.filter { $0.signedAmountMinor > 0 }.map {
                    AllocationDraft(categoryID: $0.categoryID, amountMinor: $0.signedAmountMinor, note: $0.note)
                }
                draft.sharedExpense = SharedExpenseDraft(
                    payerKind: details.payerKind,
                    payerCounterpartyID: details.payerCounterpartyID,
                    currencyCode: details.currencyCode,
                    participants: details.participants.map {
                        ShareParticipantDraft(id: $0.id, counterpartyID: $0.counterpartyID, allocatedMinor: $0.allocatedMinor)
                    }
                )
            }

        case .sharedSettlement:
            if let details = settlementDetails {
                draft.amountMinor = details.amountMinor
                draft.accountID = postings.first(where: { !$0.role.isInternal })?.accountID
                draft.settlement = SharedSettlementDraft(
                    originalTransactionID: details.originalTransactionID,
                    participantID: details.participantID
                )
            }
        }
        return draft
    }
}

private extension PostingRole {
    var isInternal: Bool {
        self == .receivable || self == .payable
    }
}
