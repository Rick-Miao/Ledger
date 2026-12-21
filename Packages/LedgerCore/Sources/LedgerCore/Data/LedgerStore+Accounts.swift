import Foundation

public struct AccountDeletionImpact: Equatable, Sendable {
    public var transactions: Int
    public var templates: Int
    public var recurringRules: Int
    public var savingsAllocations: Int
    public var isSystem: Bool

    public var hasReferences: Bool {
        transactions > 0 || templates > 0 || recurringRules > 0 || savingsAllocations > 0
    }

    public var summary: String {
        var parts: [String] = []
        if transactions > 0 { parts.append("\(transactions) 笔历史交易") }
        if templates > 0 { parts.append("\(templates) 个模板") }
        if recurringRules > 0 { parts.append("\(recurringRules) 条周期规则") }
        if savingsAllocations > 0 { parts.append("\(savingsAllocations) 条储蓄分配") }
        return parts.isEmpty ? "没有引用" : "影响：" + parts.joined(separator: "、")
    }
}

public struct AccountTypeDeletionImpact: Equatable, Sendable {
    public var accounts: Int
    public var inUseAccounts: Int
    public var summary: String {
        accounts == 0 ? "没有引用" : "有 \(accounts) 个账户使用该类型（其中 \(inUseAccounts) 个已有交易）"
    }
}

public struct AccountGroupDeletionImpact: Equatable, Sendable {
    public var accounts: Int
    public var summary: String { accounts == 0 ? "没有引用" : "有 \(accounts) 个账户属于该分组" }
}

extension LedgerStore {
    // MARK: - Validation

    func validateName(_ raw: String, label: String, maxLength: Int = 80) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw LedgerStoreError.invalidInput("\(label)名称不能为空") }
        guard name.count <= maxLength else { throw LedgerStoreError.invalidInput("\(label)名称不能超过 \(maxLength) 个字符") }
        return name
    }

    func validateColorHex(_ raw: String, label: String = "颜色") throws -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let valid = value.count == 7 && value.hasPrefix("#") && value.dropFirst().allSatisfy { $0.isHexDigit }
        guard valid else { throw LedgerStoreError.invalidInput("\(label)格式应为 #RRGGBB") }
        return value
    }

    func validateIcon(_ raw: String) throws -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw LedgerStoreError.invalidInput("请选择图标") }
        return value
    }

    func validateNewAccount(_ account: Account, calendar: ReportingCalendar, now: Date) throws {
        if account.isSystem { throw LedgerStoreError.notAllowed("系统分账往来账户由系统自动创建，不能手动新增") }
        let name = try validateName(account.name, label: "账户")
        guard CurrencyCatalog.currency(for: account.currencyCode) != nil else {
            throw LedgerStoreError.invalidInput("不支持的币种：\(account.currencyCode)")
        }
        guard let type = projection.accountTypesByID[account.typeID] else {
            throw LedgerStoreError.invalidInput("请选择有效的账户类型")
        }
        if type.archived { throw LedgerStoreError.invalidInput("账户类型“\(type.name)”已归档，请选择其他类型") }
        if let groupID = account.groupID {
            guard let group = projection.accountGroupsByID[groupID], !group.archived else {
                throw LedgerStoreError.invalidInput("所选账户分组不存在或已归档")
            }
        }
        let opening = calendar.startOfDay(account.openingDate)
        guard opening <= calendar.startOfDay(now) else {
            throw LedgerStoreError.invalidInput("开户日期不能晚于今天")
        }
        _ = try validateColorHex(account.colorHex, label: "账户颜色")
        _ = try validateIcon(account.icon)
        try validateAccountNameUniqueness(name, excluding: nil)
        try validateCreditTerms(account, type: type)
        _ = name
    }

    func validateAccountNameUniqueness(_ name: String, excluding id: UUID?) throws {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if projection.accounts.contains(where: {
            $0.id != id && $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalized
        }) {
            throw LedgerStoreError.duplicateName(name)
        }
    }

    func validateCreditTerms(_ account: Account, type: AccountType) throws {
        if !type.isCreditCard {
            if account.creditLimitMinor != nil || account.statementDay != nil || account.repaymentDay != nil {
                throw LedgerStoreError.invalidInput("只有信用卡类型可以配置信用额度、账单日和还款日")
            }
            return
        }
        if let limit = account.creditLimitMinor, limit <= 0 {
            throw LedgerStoreError.invalidInput("信用额度必须大于 0；不设置请留空")
        }
        if let day = account.statementDay, !(1...31).contains(day) {
            throw LedgerStoreError.invalidInput("账单日需在 1–31 之间")
        }
        if let day = account.repaymentDay, !(1...31).contains(day) {
            throw LedgerStoreError.invalidInput("还款日需在 1–31 之间")
        }
    }

    func accountTransactionCount(_ accountID: UUID) -> Int {
        let all = projection.nonDeletedWinnerAggregates
        return all.filter { transaction in
            transaction.postings.contains(where: { $0.accountID == accountID })
        }.count
    }

    func earliestTransactionDate(for accountID: UUID) -> Date? {
        projection.nonDeletedWinnerAggregates
            .filter { $0.postings.contains(where: { $0.accountID == accountID }) }
            .map(\.occurredAt)
            .min()
    }

    func accountReferences(accountID: UUID) -> (transactions: Int, templates: Int, rules: Int, savings: Int) {
        let transactions = projection.nonDeletedWinnerAggregates.filter {
            $0.postings.contains(where: { $0.accountID == accountID })
        }.count
        let templates = projection.templates.filter { template in
            draftReferencesAccount(template.defaultDraft, accountID: accountID)
        }.count
        let rules = projection.recurringRules.filter { rule in
            draftReferencesAccount(rule.templateSnapshot, accountID: accountID)
        }.count
        let savings = projection.savingsAllocations.filter { $0.accountID == accountID }.count
        return (transactions, templates, rules, savings)
    }

    private func draftReferencesAccount(_ draft: TransactionDraft, accountID: UUID) -> Bool {
        if draft.accountID == accountID || draft.targetAccountID == accountID { return true }
        if draft.fee?.accountID == accountID { return true }
        return false
    }

    public func accountDeletionImpact(id: UUID) -> AccountDeletionImpact {
        let refs = accountReferences(accountID: id)
        return AccountDeletionImpact(
            transactions: refs.transactions,
            templates: refs.templates,
            recurringRules: refs.rules,
            savingsAllocations: refs.savings,
            isSystem: projection.accountsByID[id]?.isSystem ?? false
        )
    }

    // MARK: - Account CRUD

    @discardableResult
    public func addAccount(_ account: Account) async throws -> Account {
        let now = nowProvider()
        var candidate = account
        if candidate.id == UUID() { candidate.id = UUID() }
        let calendar = projection.calendar
        try validateNewAccount(candidate, calendar: calendar, now: now)
        candidate.name = candidate.name.trimmingCharacters(in: .whitespacesAndNewlines)
        candidate.currencyCode = candidate.currencyCode.uppercased()
        candidate.icon = try validateIcon(candidate.icon)
        candidate.colorHex = try validateColorHex(candidate.colorHex, label: "账户颜色")
        candidate.openingDate = calendar.startOfDay(candidate.openingDate)
        candidate.sortOrder = (projection.accounts.map(\.sortOrder).max() ?? -1) + 1
        if projection.accountsByID[candidate.id] != nil {
            throw LedgerStoreError.invalidInput("账户 ID 已存在，请重试")
        }
        let record = try makeEntityRecord(entityType: .account, logicalID: candidate.id, payload: candidate, now: now)
        try await commit(upserts: [record])
        return candidate
    }

    @discardableResult
    public func updateAccount(_ updated: Account) async throws -> Account {
        guard let existing = projection.accountsByID[updated.id] else {
            throw LedgerStoreError.notFound("账户")
        }
        if existing.isSystem { throw LedgerStoreError.notAllowed("系统分账往来账户由系统管理，不能编辑") }
        let now = nowProvider()
        let calendar = projection.calendar
        var candidate = updated
        candidate.id = existing.id
        candidate.name = try validateName(candidate.name, label: "账户")
        guard CurrencyCatalog.currency(for: candidate.currencyCode) != nil else {
            throw LedgerStoreError.invalidInput("不支持的币种")
        }
        candidate.currencyCode = candidate.currencyCode.uppercased()
        guard let newType = projection.accountTypesByID[candidate.typeID] else {
            throw LedgerStoreError.invalidInput("请选择有效的账户类型")
        }
        if newType.archived && candidate.typeID != existing.typeID {
            throw LedgerStoreError.invalidInput("账户类型“\(newType.name)”已归档，请选择其他类型")
        }
        if let groupID = candidate.groupID {
            guard let group = projection.accountGroupsByID[groupID] else {
                throw LedgerStoreError.invalidInput("所选账户分组不存在")
            }
            if group.archived && groupID != existing.groupID {
                throw LedgerStoreError.invalidInput("所选账户分组已归档")
            }
        }
        let opening = calendar.startOfDay(candidate.openingDate)
        guard opening <= calendar.startOfDay(now) else {
            throw LedgerStoreError.invalidInput("开户日期不能晚于今天")
        }
        candidate.openingDate = opening
        candidate.icon = try validateIcon(candidate.icon)
        candidate.colorHex = try validateColorHex(candidate.colorHex, label: "账户颜色")
        try validateAccountNameUniqueness(candidate.name, excluding: existing.id)
        try validateCreditTerms(candidate, type: newType)
        // 系统管理状态与排序由专用入口处理，避免编辑表单绕过归档确认。
        candidate.isHidden = existing.isHidden
        candidate.isArchived = existing.isArchived
        candidate.systemKind = nil
        let oldType = projection.accountTypesByID[existing.typeID]
        let txCount = accountTransactionCount(existing.id)
        let refs = accountReferences(accountID: existing.id)
        let hasAnyReferences = refs.transactions > 0 || refs.templates > 0 || refs.rules > 0 || refs.savings > 0

        if hasAnyReferences && candidate.currencyCode != existing.currencyCode {
            throw LedgerStoreError.notAllowed("账户已有交易或关联规则，不能变更币种；请新建账户并通过转账/校准迁移")
        }
        if txCount > 0 {
            if candidate.initialBalanceMinor != existing.initialBalanceMinor {
                throw LedgerStoreError.notAllowed("账户已有交易，不能直接修改初始余额；请使用余额校准")
            }
            if let oldType, newType.nature != oldType.nature {
                throw LedgerStoreError.notAllowed("账户已有交易，不能变更资产/负债性质")
            }
            if let earliest = earliestTransactionDate(for: existing.id), opening > earliest {
                throw LedgerStoreError.invalidInput("开户日期不能晚于该账户最早交易；请先调整相关交易")
            }
        }
        if candidate.typeID != existing.typeID, newType.isCreditCard == false,
           existing.creditLimitMinor != nil || existing.statementDay != nil || existing.repaymentDay != nil {
            throw LedgerStoreError.invalidInput("请先清除信用卡额度/账单日/还款日，再更换为非信用卡类型")
        }
        let record = try makeEntityRecord(entityType: .account, logicalID: candidate.id, payload: candidate, now: now)
        try await commit(upserts: [record])
        return candidate
    }

    public func setAccountHidden(id: UUID, hidden: Bool) async throws {
        guard var account = projection.accountsByID[id] else { throw LedgerStoreError.notFound("账户") }
        if account.isSystem { throw LedgerStoreError.notAllowed("系统分账往来账户由系统管理，不能隐藏") }
        guard account.isHidden != hidden else { return }
        account.isHidden = hidden
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .account, logicalID: account.id, payload: account, now: now)
        try await commit(upserts: [record])
    }

    /// 归档/恢复账户。归档前非零余额需 UI 明确确认后传入 `confirmNonZero: true`。
    public func setAccountArchived(id: UUID, archived: Bool, confirmNonZero: Bool = false) async throws {
        guard var account = projection.accountsByID[id] else { throw LedgerStoreError.notFound("账户") }
        if account.isSystem { throw LedgerStoreError.notAllowed("系统分账往来账户由系统管理，不能归档或删除") }
        guard account.isArchived != archived else { return }
        if archived {
            let balance = currentBalance(for: id)
            if balance != 0 && !confirmNonZero {
                let formatted = CurrencyCatalog.format(minor: balance, currencyCode: account.currencyCode, showSign: true)
                throw LedgerStoreError.nonZeroBalanceConfirmationRequired("账户“\(account.name)”当前余额为 \(formatted)。归档后历史与余额仍保留并计入净资产，但不能再用于普通新交易。确认归档请再次确认。")
            }
        }
        account.isArchived = archived
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .account, logicalID: account.id, payload: account, now: now)
        try await commit(upserts: [record])
    }

    /// 仅无任何历史/规则引用且非系统的账户可删除；否则错误内给出影响范围并引导归档。
    public func deleteAccount(id: UUID) async throws {
        guard let account = projection.accountsByID[id] else { throw LedgerStoreError.notFound("账户") }
        if account.isSystem { throw LedgerStoreError.notAllowed("系统分账往来账户不能删除") }
        let impact = accountDeletionImpact(id: id)
        guard !impact.hasReferences else {
            throw LedgerStoreError.accountHasReferences("账户“\(account.name)”仍被引用（\(impact.summary)），不能删除；请改为归档以保留历史。")
        }
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .account, logicalID: id, payload: account, now: now, deletedAt: now)
        try await commit(upserts: [record])
    }

    public func reorderAccounts(_ orderedIDs: [UUID]) async throws {
        let existingIDs = Set(projection.accounts.map(\.id))
        guard Set(orderedIDs).isSubset(of: existingIDs) else {
            throw LedgerStoreError.invalidInput("排序列表包含不存在的账户")
        }
        let now = nowProvider()
        var changed: [StoredRecord] = []
        for (index, id) in orderedIDs.enumerated() {
            guard var account = projection.accountsByID[id], account.sortOrder != index else { continue }
            account.sortOrder = index
            changed.append(try makeEntityRecord(entityType: .account, logicalID: id, payload: account, now: now))
        }
        if !changed.isEmpty { try await commit(upserts: changed) }
    }

    // MARK: - Account types

    func validateAccountType(_ type: AccountType, existing: AccountType?) throws -> AccountType {
        var candidate = type
        candidate.name = try validateName(candidate.name, label: "账户类型")
        candidate.icon = try validateIcon(candidate.icon)
        candidate.colorHex = try validateColorHex(candidate.colorHex, label: "类型颜色")
        let normalized = candidate.name.lowercased()
        if projection.accountTypes.contains(where: {
            $0.id != existing?.id && $0.name.lowercased() == normalized
        }) {
            throw LedgerStoreError.duplicateName(candidate.name)
        }
        if candidate.isCreditCard && candidate.nature != .liability {
            throw LedgerStoreError.invalidInput("信用卡类型必须是负债性质")
        }
        return candidate
    }

    @discardableResult
    public func addAccountType(_ type: AccountType) async throws -> AccountType {
        var candidate = type
        if candidate.id == UUID() { candidate.id = UUID() }
        candidate.archived = false
        candidate = try validateAccountType(candidate, existing: nil)
        if projection.accountTypesByID[candidate.id] != nil {
            throw LedgerStoreError.invalidInput("账户类型 ID 已存在")
        }
        candidate.sortOrder = (projection.accountTypes.map(\.sortOrder).max() ?? -1) + 1
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .accountType, logicalID: candidate.id, payload: candidate, now: now)
        try await commit(upserts: [record])
        return candidate
    }

    @discardableResult
    public func updateAccountType(_ updated: AccountType) async throws -> AccountType {
        guard let existing = projection.accountTypesByID[updated.id] else {
            throw LedgerStoreError.notFound("账户类型")
        }
        var candidate = try validateAccountType(updated, existing: existing)
        let referencingAccounts = projection.accounts.filter { $0.typeID == existing.id }
        if candidate.nature != existing.nature && !referencingAccounts.isEmpty {
            throw LedgerStoreError.notAllowed("已有 \(referencingAccounts.count) 个账户引用该类型，不能变更资产/负债性质")
        }
        if candidate.isCreditCard != existing.isCreditCard && !referencingAccounts.isEmpty {
            throw LedgerStoreError.notAllowed("已有账户引用该类型，不能切换信用卡属性；请先迁移账户")
        }
        candidate.sortOrder = existing.sortOrder
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .accountType, logicalID: candidate.id, payload: candidate, now: now)
        try await commit(upserts: [record])
        return candidate
    }

    public func accountTypeDeletionImpact(id: UUID) -> AccountTypeDeletionImpact {
        let accounts = projection.accounts.filter { $0.typeID == id }
        let inUse = accounts.filter { accountTransactionCount($0.id) > 0 }.count
        return AccountTypeDeletionImpact(accounts: accounts.count, inUseAccounts: inUse)
    }

    /// 删除账户类型：有账户引用时必须指定同性质迁移目标（保留原账户 ID）；否则归档/迁移，绝不静默丢引用。
    public func deleteAccountType(id: UUID, migrateTo: UUID? = nil) async throws {
        guard let existing = projection.accountTypesByID[id] else { throw LedgerStoreError.notFound("账户类型") }
        let referencing = projection.accounts.filter { $0.typeID == id }
        let now = nowProvider()
        var upserts: [StoredRecord] = []
        if !referencing.isEmpty {
            guard let targetID = migrateTo, targetID != id, let target = projection.accountTypesByID[targetID], !target.archived else {
                throw LedgerStoreError.accountHasReferences("账户类型“\(existing.name)”被 \(referencing.count) 个账户引用，不能直接删除；请选择一个有效目标类型迁移，或归档该类型。")
            }
            guard target.nature == existing.nature else {
                throw LedgerStoreError.migrationTargetInvalid("目标类型必须与原类型同为\(existing.nature.title)性质")
            }
            for var account in referencing {
                if target.isCreditCard == false &&
                    (account.creditLimitMinor != nil || account.statementDay != nil || account.repaymentDay != nil) {
                    throw LedgerStoreError.migrationTargetInvalid("账户“\(account.name)”含信用卡额度/日期设置，不能迁移到非信用卡类型")
                }
                account.typeID = targetID
                upserts.append(try makeEntityRecord(entityType: .account, logicalID: account.id, payload: account, now: now))
            }
        }
        upserts.append(try makeEntityRecord(entityType: .accountType, logicalID: id, payload: existing, now: now, deletedAt: now))
        try await commit(upserts: upserts)
    }

    public func setAccountTypeArchived(id: UUID, archived: Bool) async throws {
        guard var type = projection.accountTypesByID[id] else { throw LedgerStoreError.notFound("账户类型") }
        guard type.archived != archived else { return }
        type.archived = archived
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .accountType, logicalID: id, payload: type, now: now)
        try await commit(upserts: [record])
    }

    public func reorderAccountTypes(_ orderedIDs: [UUID]) async throws {
        try await reorderSimpleEntity(
            orderedIDs,
            type: .accountType,
            items: projection.accountTypes,
            id: \.id,
            sortOrder: \.sortOrder,
            update: { item, order in
                var copy = item
                copy.sortOrder = order
                return copy
            }
        )
    }

    // MARK: - Account groups

    func validateAccountGroup(_ group: AccountGroup, existing: AccountGroup?) throws -> AccountGroup {
        var candidate = group
        candidate.name = try validateName(candidate.name, label: "账户分组")
        let normalized = candidate.name.lowercased()
        if projection.accountGroups.contains(where: {
            $0.id != existing?.id && $0.name.lowercased() == normalized
        }) {
            throw LedgerStoreError.duplicateName(candidate.name)
        }
        return candidate
    }

    @discardableResult
    public func addAccountGroup(_ group: AccountGroup) async throws -> AccountGroup {
        var candidate = group
        if candidate.id == UUID() { candidate.id = UUID() }
        candidate.archived = false
        candidate = try validateAccountGroup(candidate, existing: nil)
        candidate.sortOrder = (projection.accountGroups.map(\.sortOrder).max() ?? -1) + 1
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .accountGroup, logicalID: candidate.id, payload: candidate, now: now)
        try await commit(upserts: [record])
        return candidate
    }

    @discardableResult
    public func updateAccountGroup(_ updated: AccountGroup) async throws -> AccountGroup {
        guard let existing = projection.accountGroupsByID[updated.id] else {
            throw LedgerStoreError.notFound("账户分组")
        }
        var candidate = try validateAccountGroup(updated, existing: existing)
        candidate.sortOrder = existing.sortOrder
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .accountGroup, logicalID: candidate.id, payload: candidate, now: now)
        try await commit(upserts: [record])
        return candidate
    }

    public func setAccountGroupArchived(id: UUID, archived: Bool) async throws {
        guard var group = projection.accountGroupsByID[id] else { throw LedgerStoreError.notFound("账户分组") }
        guard group.archived != archived else { return }
        group.archived = archived
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .accountGroup, logicalID: id, payload: group, now: now)
        try await commit(upserts: [record])
    }

    public func accountGroupDeletionImpact(id: UUID) -> AccountGroupDeletionImpact {
        AccountGroupDeletionImpact(accounts: projection.accounts.filter { $0.groupID == id }.count)
    }

    public func deleteAccountGroup(id: UUID, migrateTo: UUID? = nil) async throws {
        guard let existing = projection.accountGroupsByID[id] else { throw LedgerStoreError.notFound("账户分组") }
        let referencing = projection.accounts.filter { $0.groupID == id }
        let now = nowProvider()
        var upserts: [StoredRecord] = []
        if !referencing.isEmpty {
            guard let targetID = migrateTo, targetID != id, let target = projection.accountGroupsByID[targetID], !target.archived else {
                throw LedgerStoreError.accountHasReferences("账户分组“\(existing.name)”仍有 \(referencing.count) 个账户；请先迁移到其他分组，或归档该分组。")
            }
            for var account in referencing {
                account.groupID = targetID
                upserts.append(try makeEntityRecord(entityType: .account, logicalID: account.id, payload: account, now: now))
            }
        }
        upserts.append(try makeEntityRecord(entityType: .accountGroup, logicalID: id, payload: existing, now: now, deletedAt: now))
        try await commit(upserts: upserts)
    }

    public func reorderAccountGroups(_ orderedIDs: [UUID]) async throws {
        try await reorderSimpleEntity(
            orderedIDs,
            type: .accountGroup,
            items: projection.accountGroups,
            id: \.id,
            sortOrder: \.sortOrder,
            update: { item, order in
                var copy = item
                copy.sortOrder = order
                return copy
            }
        )
    }

    // MARK: - Generic sort helper

    func reorderSimpleEntity<T: Encodable>(
        _ orderedIDs: [UUID],
        type: LedgerEntityType,
        items: [T],
        id: KeyPath<T, UUID>,
        sortOrder: KeyPath<T, Int>,
        update: (T, Int) -> T
    ) async throws {
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0[keyPath: id], $0) })
        guard Set(orderedIDs).isSubset(of: Set(byID.keys)) else {
            throw LedgerStoreError.invalidInput("排序列表包含不存在的项目")
        }
        let now = nowProvider()
        var upserts: [StoredRecord] = []
        for (index, itemID) in orderedIDs.enumerated() {
            guard let item = byID[itemID], item[keyPath: sortOrder] != index else { continue }
            let updated = update(item, index)
            upserts.append(try makeEntityRecord(entityType: type, logicalID: itemID, payload: updated, now: now))
        }
        if !upserts.isEmpty { try await commit(upserts: upserts) }
    }
}
