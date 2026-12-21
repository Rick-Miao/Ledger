import Foundation

public struct CategoryDeletionImpact: Equatable, Sendable {
    public var children: Int
    public var transactions: Int
    public var budgets: Int
    public var templates: Int
    public var recurringRules: Int

    public var hasReferences: Bool {
        children > 0 || transactions > 0 || budgets > 0 || templates > 0 || recurringRules > 0
    }

    public var summary: String {
        var parts: [String] = []
        if children > 0 { parts.append("\(children) 个子分类") }
        if transactions > 0 { parts.append("\(transactions) 笔交易") }
        if budgets > 0 { parts.append("\(budgets) 个预算") }
        if templates > 0 { parts.append("\(templates) 个模板") }
        if recurringRules > 0 { parts.append("\(recurringRules) 条周期规则") }
        return parts.isEmpty ? "没有引用" : "影响：" + parts.joined(separator: "、")
    }
}

public struct TagDeletionImpact: Equatable, Sendable {
    public var transactions: Int
    public var templates: Int
    public var recurringRules: Int
    public var hasReferences: Bool { transactions > 0 || templates > 0 || recurringRules > 0 }
    public var summary: String {
        var parts: [String] = []
        if transactions > 0 { parts.append("\(transactions) 笔交易") }
        if templates > 0 { parts.append("\(templates) 个模板") }
        if recurringRules > 0 { parts.append("\(recurringRules) 条周期规则") }
        return parts.isEmpty ? "没有引用" : "影响：" + parts.joined(separator: "、")
    }
}

public struct CounterpartyDeletionImpact: Equatable, Sendable {
    public var transactions: Int
    public var templates: Int
    public var recurringRules: Int
    public var hasReferences: Bool { transactions > 0 || templates > 0 || recurringRules > 0 }
    public var summary: String {
        var parts: [String] = []
        if transactions > 0 { parts.append("\(transactions) 笔交易/分账") }
        if templates > 0 { parts.append("\(templates) 个模板") }
        if recurringRules > 0 { parts.append("\(recurringRules) 条周期规则") }
        return parts.isEmpty ? "没有引用" : "影响：" + parts.joined(separator: "、")
    }
}

extension LedgerStore {
    private func categoryRawChildren(of id: UUID) -> [Category] {
        projection.categories.filter { $0.parentID == id }
    }

    func draftReferencesCategory(_ draft: TransactionDraft, categoryID: UUID) -> Bool {
        if draft.allocations.contains(where: { $0.categoryID == categoryID }) { return true }
        if draft.fee?.categoryID == categoryID { return true }
        return false
    }

    public func categoryDeletionImpact(id: UUID) -> CategoryDeletionImpact {
        let children = categoryRawChildren(of: id).count
        let transactions = projection.nonDeletedWinnerAggregates.filter { transaction in
            transaction.allocations.contains { $0.categoryID == id }
        }.count
        let budgets = projection.budgetPlans.filter { $0.categoryID == id }.count
        let templates = projection.templates.filter { draftReferencesCategory($0.defaultDraft, categoryID: id) }.count
        let rules = projection.recurringRules.filter { draftReferencesCategory($0.templateSnapshot, categoryID: id) }.count
        return CategoryDeletionImpact(children: children, transactions: transactions, budgets: budgets, templates: templates, recurringRules: rules)
    }

    private func validateCategoryCandidate(_ category: Category, existing: Category?) throws -> Category {
        var candidate = category
        candidate.name = try validateName(candidate.name, label: "分类", maxLength: 40)
        candidate.icon = try validateIcon(candidate.icon)
        candidate.colorHex = try validateColorHex(candidate.colorHex, label: "分类颜色")
        if existing?.isSystem == true {
            candidate.direction = existing!.direction
            candidate.parentID = existing!.parentID
            candidate.isSystem = true
            return candidate
        }
        candidate.isSystem = existing?.isSystem ?? false
        if candidate.parentID == candidate.id {
            throw LedgerStoreError.invalidInput("分类不能把自己设为父分类")
        }
        if let parentID = candidate.parentID {
            guard let parent = projection.categoriesByID[parentID] else {
                throw LedgerStoreError.invalidInput("所选父分类不存在")
            }
            guard parent.parentID == nil else {
                throw LedgerStoreError.invalidInput("分类最多两级；不能把分类放到二级分类之下")
            }
            guard parent.direction == candidate.direction else {
                throw LedgerStoreError.invalidInput("子分类必须与父分类同为\(parent.direction.title)方向")
            }
            if parent.archived && existing?.parentID != parentID {
                throw LedgerStoreError.invalidInput("父分类“\(parent.name)”已归档，不能在其下新增/移入分类")
            }
            if let existing, !categoryRawChildren(of: existing.id).isEmpty {
                throw LedgerStoreError.invalidInput("该一级分类仍有子分类，不能改为二级分类；请先处理子分类")
            }
        }
        if let existing {
            let hasChildren = !categoryRawChildren(of: existing.id).isEmpty
            if hasChildren && candidate.parentID != nil {
                throw LedgerStoreError.invalidInput("该一级分类仍有子分类，不能改为二级分类")
            }
            if candidate.direction != existing.direction {
                let refs = categoryDeletionImpact(id: existing.id)
                if refs.transactions > 0 || refs.budgets > 0 || refs.templates > 0 || refs.recurringRules > 0 || refs.children > 0 {
                    throw LedgerStoreError.notAllowed("该分类已被交易、预算、模板或子分类引用，不能变更收入/支出方向")
                }
                if candidate.parentID != nil {
                    throw LedgerStoreError.invalidInput("变更收支方向时请同时把父分类设为无")
                }
            }
        }
        let siblingParent = candidate.parentID
        let normalized = candidate.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if projection.categories.contains(where: {
            $0.id != existing?.id &&
            $0.direction == candidate.direction &&
            $0.parentID == siblingParent &&
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalized
        }) {
            throw LedgerStoreError.duplicateName(candidate.name)
        }
        return candidate
    }

    @discardableResult
    public func addCategory(_ category: Category) async throws -> Category {
        var candidate = category
        if candidate.id == UUID() { candidate.id = UUID() }
        candidate = try validateCategoryCandidate(candidate, existing: nil)
        candidate.archived = false
        guard !candidate.isSystem else { throw LedgerStoreError.invalidInput("系统分类由系统维护") }
        if projection.categoriesByID[candidate.id] != nil {
            throw LedgerStoreError.invalidInput("分类 ID 已存在，请重试")
        }
        let siblings = projection.categories.filter { $0.parentID == candidate.parentID && $0.direction == candidate.direction }
        candidate.sortOrder = (siblings.map(\.sortOrder).max() ?? -1) + 1
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .category, logicalID: candidate.id, payload: candidate, now: now)
        try await commit(upserts: [record])
        return candidate
    }

    @discardableResult
    public func updateCategory(_ updated: Category) async throws -> Category {
        guard let existing = projection.categoriesByID[updated.id] else {
            throw LedgerStoreError.notFound("分类")
        }
        var candidate = try validateCategoryCandidate(updated, existing: existing)
        candidate.sortOrder = existing.sortOrder
        candidate.isSystem = existing.isSystem
        candidate.archived = existing.archived
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .category, logicalID: candidate.id, payload: candidate, now: now)
        try await commit(upserts: [record])
        return candidate
    }

    /// 归档/恢复分类。归档一级分类会原子归档其子分类；恢复子分类前须先恢复父分类。
    public func setCategoryArchived(id: UUID, archived: Bool) async throws {
        guard let category = projection.categoriesByID[id] else { throw LedgerStoreError.notFound("分类") }
        if category.isSystem { throw LedgerStoreError.notAllowed("系统“未分类”不能归档") }
        guard category.archived != archived else { return }
        if archived {
            let children = categoryRawChildren(of: id).filter { !$0.archived }
            let now = nowProvider()
            var upserts: [StoredRecord] = []
            var updatedCategory = category
            updatedCategory.archived = true
            upserts.append(try makeEntityRecord(entityType: .category, logicalID: category.id, payload: updatedCategory, now: now))
            for child in children {
                var copy = child
                copy.archived = true
                upserts.append(try makeEntityRecord(entityType: .category, logicalID: child.id, payload: copy, now: now))
            }
            try await commit(upserts: upserts)
        } else {
            if let parentID = category.parentID, let parent = projection.categoriesByID[parentID], parent.archived {
                throw LedgerStoreError.invalidInput("请先恢复一级分类“\(parent.name)”，再恢复该子分类")
            }
            var updatedCategory = category
            updatedCategory.archived = false
            let now = nowProvider()
            let record = try makeEntityRecord(entityType: .category, logicalID: id, payload: updatedCategory, now: now)
            try await commit(upserts: [record])
        }
    }

    /// 删除/合并分类：被引用时须选择同方向、未归档的目标分类迁移；子分类须先处理。
    /// 迁移会为受影响的历史交易生成新的修订 revision，保留全部金额与关联（含退款快照）。
    public func deleteCategory(id: UUID, migrateTo: UUID? = nil) async throws {
        guard let existing = projection.categoriesByID[id] else { throw LedgerStoreError.notFound("分类") }
        if existing.isSystem { throw LedgerStoreError.notAllowed("系统“未分类”不能删除或合并") }
        let impact = categoryDeletionImpact(id: id)
        if impact.children > 0 {
            throw LedgerStoreError.accountHasReferences("分类“\(existing.name)”仍有 \(impact.children) 个子分类；请先迁移/归档子分类。")
        }
        let now = nowProvider()
        var upserts: [StoredRecord] = []
        var target: Category?
        if impact.transactions > 0 || impact.budgets > 0 || impact.templates > 0 || impact.recurringRules > 0 {
            guard let targetID = migrateTo, targetID != id, let selected = projection.categoriesByID[targetID], !selected.archived else {
                throw LedgerStoreError.accountHasReferences("分类“\(existing.name)”仍被引用（\(impact.summary)）；请选择同方向的未归档目标分类迁移，或先归档。")
            }
            guard selected.direction == existing.direction else {
                throw LedgerStoreError.migrationTargetInvalid("目标分类必须与原分类同为\(existing.direction.title)方向")
            }
            target = selected

            // 历史交易：更新 allocation 与退款明细的分类快照。
            for transaction in projection.nonDeletedWinnerAggregates {
                let touchesAllocation = transaction.allocations.contains { $0.categoryID == id }
                let touchesRefundLine = transaction.refundDetails?.lines.contains { $0.categoryID == id } ?? false
                guard touchesAllocation || touchesRefundLine else { continue }
                var copy = transaction
                for index in copy.allocations.indices where copy.allocations[index].categoryID == id {
                    copy.allocations[index].categoryID = targetID
                }
                if copy.refundDetails != nil {
                    for index in copy.refundDetails!.lines.indices where copy.refundDetails!.lines[index].categoryID == id {
                        copy.refundDetails!.lines[index].categoryID = targetID
                    }
                }
                copy.updatedAt = now
                let parent = projection.transactionWinnerRevisionIDs[transaction.logicalID]
                upserts.append(try makeTransactionRecord(aggregate: copy, parentRevisionID: parent, now: now))
            }

            // 预算计划：把范围迁移到目标分类。若产生同范围重叠，由后续预算校验/预算页提示。
            for plan in projection.budgetPlans where plan.categoryID == id {
                var copy = plan
                copy.categoryID = targetID
                copy.updatedAt = now
                upserts.append(try makeEntityRecord(entityType: .budgetPlan, logicalID: plan.id, payload: copy, now: now))
            }

            for template in projection.templates {
                guard let updated = migratedDraft(template.defaultDraft, categoryID: id, to: targetID) else { continue }
                var copy = template
                copy.defaultDraft = updated
                copy.updatedAt = now
                upserts.append(try makeEntityRecord(entityType: .template, logicalID: copy.id, payload: copy, now: now))
            }
            for rule in projection.recurringRules {
                guard let updated = migratedDraft(rule.templateSnapshot, categoryID: id, to: targetID) else { continue }
                var copy = rule
                copy.templateSnapshot = updated
                copy.updatedAt = now
                upserts.append(try makeEntityRecord(entityType: .recurringRule, logicalID: copy.id, payload: copy, now: now))
            }
        } else if let targetID = migrateTo, let selected = projection.categoriesByID[targetID] {
            guard targetID != id, !selected.archived, selected.direction == existing.direction else {
                throw LedgerStoreError.migrationTargetInvalid("目标分类无效、已归档或方向不一致")
            }
            target = selected
        }

        upserts.append(try makeEntityRecord(entityType: .category, logicalID: id, payload: existing, now: now, deletedAt: now))
        try await commit(upserts: upserts)
        _ = target
    }

    public func mergeCategory(sourceID: UUID, into targetID: UUID) async throws {
        try await deleteCategory(id: sourceID, migrateTo: targetID)
    }

    private func migratedDraft(_ draft: TransactionDraft, categoryID: UUID, to targetID: UUID) -> TransactionDraft? {
        var changed = false
        var copy = draft
        for index in copy.allocations.indices where copy.allocations[index].categoryID == categoryID {
            copy.allocations[index].categoryID = targetID
            changed = true
        }
        if copy.fee?.categoryID == categoryID {
            copy.fee?.categoryID = targetID
            changed = true
        }
        return changed ? copy : nil
    }

    public func reorderCategories(_ orderedIDs: [UUID]) async throws {
        try await reorderSimpleEntity(
            orderedIDs,
            type: .category,
            items: projection.categories,
            id: \.id,
            sortOrder: \.sortOrder,
            update: { item, order in
                var copy = item
                copy.sortOrder = order
                return copy
            }
        )
    }

    // MARK: - Tags

    private func validateTagCandidate(_ tag: Tag, existing: Tag?) throws -> Tag {
        var candidate = tag
        candidate.name = try validateName(candidate.name, label: "标签", maxLength: 30)
        candidate.colorHex = try validateColorHex(candidate.colorHex, label: "标签颜色")
        let normalized = candidate.name.lowercased()
        if projection.tags.contains(where: { $0.id != existing?.id && $0.name.lowercased() == normalized }) {
            throw LedgerStoreError.duplicateName(candidate.name)
        }
        return candidate
    }

    public func tagDeletionImpact(id: UUID) -> TagDeletionImpact {
        let transactions = projection.nonDeletedWinnerAggregates.filter { $0.tagIDs.contains(id) }.count
        let templates = projection.templates.filter { $0.defaultDraft.tagIDs.contains(id) }.count
        let rules = projection.recurringRules.filter { $0.templateSnapshot.tagIDs.contains(id) }.count
        return TagDeletionImpact(transactions: transactions, templates: templates, recurringRules: rules)
    }

    @discardableResult
    public func addTag(_ tag: Tag) async throws -> Tag {
        var candidate = tag
        if candidate.id == UUID() { candidate.id = UUID() }
        candidate = try validateTagCandidate(candidate, existing: nil)
        candidate.archived = false
        candidate.sortOrder = (projection.tags.map(\.sortOrder).max() ?? -1) + 1
        if projection.tagsByID[candidate.id] != nil { throw LedgerStoreError.invalidInput("标签 ID 已存在，请重试") }
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .tag, logicalID: candidate.id, payload: candidate, now: now)
        try await commit(upserts: [record])
        return candidate
    }

    @discardableResult
    public func updateTag(_ updated: Tag) async throws -> Tag {
        guard let existing = projection.tagsByID[updated.id] else { throw LedgerStoreError.notFound("标签") }
        var candidate = try validateTagCandidate(updated, existing: existing)
        candidate.sortOrder = existing.sortOrder
        candidate.archived = existing.archived
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .tag, logicalID: candidate.id, payload: candidate, now: now)
        try await commit(upserts: [record])
        return candidate
    }

    public func setTagArchived(id: UUID, archived: Bool) async throws {
        guard var tag = projection.tagsByID[id] else { throw LedgerStoreError.notFound("标签") }
        guard tag.archived != archived else { return }
        tag.archived = archived
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .tag, logicalID: id, payload: tag, now: now)
        try await commit(upserts: [record])
    }

    /// 删除/合并标签：引用处（交易新 revision、模板、周期快照）迁移到目标，去重保持顺序。
    public func deleteTag(id: UUID, migrateTo: UUID? = nil) async throws {
        guard let existing = projection.tagsByID[id] else { throw LedgerStoreError.notFound("标签") }
        let impact = tagDeletionImpact(id: id)
        let now = nowProvider()
        var upserts: [StoredRecord] = []
        if impact.hasReferences {
            guard let targetID = migrateTo, targetID != id, let target = projection.tagsByID[targetID], !target.archived else {
                throw LedgerStoreError.accountHasReferences("标签“\(existing.name)”仍被引用（\(impact.summary)）；请选择未归档的目标标签迁移，或先归档。")
            }
            for transaction in projection.nonDeletedWinnerAggregates where transaction.tagIDs.contains(id) {
                var copy = transaction
                copy.tagIDs = replaceTag(id, with: targetID, in: copy.tagIDs)
                copy.updatedAt = now
                upserts.append(try makeTransactionRecord(aggregate: copy, parentRevisionID: projection.transactionWinnerRevisionIDs[transaction.logicalID], now: now))
            }
            for template in projection.templates where template.defaultDraft.tagIDs.contains(id) {
                var copy = template
                copy.defaultDraft.tagIDs = replaceTag(id, with: targetID, in: copy.defaultDraft.tagIDs)
                copy.updatedAt = now
                upserts.append(try makeEntityRecord(entityType: .template, logicalID: copy.id, payload: copy, now: now))
            }
            for rule in projection.recurringRules where rule.templateSnapshot.tagIDs.contains(id) {
                var copy = rule
                copy.templateSnapshot.tagIDs = replaceTag(id, with: targetID, in: copy.templateSnapshot.tagIDs)
                copy.updatedAt = now
                upserts.append(try makeEntityRecord(entityType: .recurringRule, logicalID: copy.id, payload: copy, now: now))
            }
        }
        upserts.append(try makeEntityRecord(entityType: .tag, logicalID: id, payload: existing, now: now, deletedAt: now))
        try await commit(upserts: upserts)
    }

    public func mergeTag(sourceID: UUID, into targetID: UUID) async throws {
        try await deleteTag(id: sourceID, migrateTo: targetID)
    }

    private func replaceTag(_ source: UUID, with target: UUID, in ids: [UUID]) -> [UUID] {
        var result: [UUID] = []
        for id in ids {
            let mapped = id == source ? target : id
            if !result.contains(mapped) { result.append(mapped) }
        }
        return result
    }

    public func reorderTags(_ orderedIDs: [UUID]) async throws {
        try await reorderSimpleEntity(
            orderedIDs,
            type: .tag,
            items: projection.tags,
            id: \.id,
            sortOrder: \.sortOrder,
            update: { item, order in
                var copy = item
                copy.sortOrder = order
                return copy
            }
        )
    }

    // MARK: - Counterparties

    private func validateCounterpartyCandidate(_ item: Counterparty, existing: Counterparty?) throws -> Counterparty {
        var candidate = item
        candidate.name = try validateName(candidate.name, label: "交易对象", maxLength: 60)
        let normalized = candidate.name.lowercased()
        if projection.counterparties.contains(where: { $0.id != existing?.id && $0.name.lowercased() == normalized }) {
            throw LedgerStoreError.duplicateName(candidate.name)
        }
        return candidate
    }

    public func counterpartyDeletionImpact(id: UUID) -> CounterpartyDeletionImpact {
        let transactions = projection.nonDeletedWinnerAggregates.filter { transactionTouchesCounterparty($0, id: id) }.count
        let templates = projection.templates.filter { $0.defaultDraft.counterpartyID == id }.count
        let rules = projection.recurringRules.filter { $0.templateSnapshot.counterpartyID == id }.count
        return CounterpartyDeletionImpact(transactions: transactions, templates: templates, recurringRules: rules)
    }

    private func transactionTouchesCounterparty(_ transaction: TransactionAggregate, id: UUID) -> Bool {
        if transaction.counterpartyID == id { return true }
        if transaction.sharedExpenseDetails?.payerCounterpartyID == id { return true }
        if transaction.sharedExpenseDetails?.participants.contains(where: { $0.counterpartyID == id }) ?? false { return true }
        if transaction.settlementDetails?.counterpartyID == id { return true }
        return false
    }

    @discardableResult
    public func addCounterparty(_ item: Counterparty) async throws -> Counterparty {
        var candidate = item
        if candidate.id == UUID() { candidate.id = UUID() }
        candidate = try validateCounterpartyCandidate(candidate, existing: nil)
        candidate.archived = false
        if projection.counterpartiesByID[candidate.id] != nil { throw LedgerStoreError.invalidInput("交易对象 ID 已存在，请重试") }
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .counterparty, logicalID: candidate.id, payload: candidate, now: now)
        try await commit(upserts: [record])
        return candidate
    }

    @discardableResult
    public func updateCounterparty(_ updated: Counterparty) async throws -> Counterparty {
        guard let existing = projection.counterpartiesByID[updated.id] else { throw LedgerStoreError.notFound("交易对象") }
        var candidate = try validateCounterpartyCandidate(updated, existing: existing)
        candidate.archived = existing.archived
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .counterparty, logicalID: candidate.id, payload: candidate, now: now)
        try await commit(upserts: [record])
        return candidate
    }

    public func setCounterpartyArchived(id: UUID, archived: Bool) async throws {
        guard var item = projection.counterpartiesByID[id] else { throw LedgerStoreError.notFound("交易对象") }
        guard item.archived != archived else { return }
        item.archived = archived
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .counterparty, logicalID: id, payload: item, now: now)
        try await commit(upserts: [record])
    }

    /// 删除/合并交易对象：更新交易、分账参与人/垫付人、结算对象、模板与周期快照的全部引用。
    public func deleteCounterparty(id: UUID, migrateTo: UUID? = nil) async throws {
        guard let existing = projection.counterpartiesByID[id] else { throw LedgerStoreError.notFound("交易对象") }
        let impact = counterpartyDeletionImpact(id: id)
        let now = nowProvider()
        var upserts: [StoredRecord] = []
        if impact.hasReferences {
            guard let targetID = migrateTo, targetID != id, let target = projection.counterpartiesByID[targetID], !target.archived else {
                throw LedgerStoreError.accountHasReferences("交易对象“\(existing.name)”仍被引用（\(impact.summary)）；请选择未归档的目标对象迁移，或先归档。")
            }
            for transaction in projection.nonDeletedWinnerAggregates where transactionTouchesCounterparty(transaction, id: id) {
                var copy = transaction
                if copy.counterpartyID == id { copy.counterpartyID = targetID }
                if copy.sharedExpenseDetails?.payerCounterpartyID == id { copy.sharedExpenseDetails?.payerCounterpartyID = targetID }
                if copy.sharedExpenseDetails != nil {
                    for index in copy.sharedExpenseDetails!.participants.indices where copy.sharedExpenseDetails!.participants[index].counterpartyID == id {
                        copy.sharedExpenseDetails!.participants[index].counterpartyID = targetID
                    }
                }
                if copy.settlementDetails?.counterpartyID == id { copy.settlementDetails?.counterpartyID = targetID }
                copy.updatedAt = now
                upserts.append(try makeTransactionRecord(aggregate: copy, parentRevisionID: projection.transactionWinnerRevisionIDs[transaction.logicalID], now: now))
            }
            for template in projection.templates where template.defaultDraft.counterpartyID == id {
                var copy = template
                copy.defaultDraft.counterpartyID = targetID
                copy.updatedAt = now
                upserts.append(try makeEntityRecord(entityType: .template, logicalID: copy.id, payload: copy, now: now))
            }
            for rule in projection.recurringRules where rule.templateSnapshot.counterpartyID == id {
                var copy = rule
                copy.templateSnapshot.counterpartyID = targetID
                copy.updatedAt = now
                upserts.append(try makeEntityRecord(entityType: .recurringRule, logicalID: copy.id, payload: copy, now: now))
            }
            _ = target
        }
        upserts.append(try makeEntityRecord(entityType: .counterparty, logicalID: id, payload: existing, now: now, deletedAt: now))
        try await commit(upserts: upserts)
    }

    public func mergeCounterparty(sourceID: UUID, into targetID: UUID) async throws {
        try await deleteCounterparty(id: sourceID, migrateTo: targetID)
    }
}
