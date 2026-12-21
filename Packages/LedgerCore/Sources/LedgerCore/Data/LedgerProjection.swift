import Foundation

public struct ProjectionIntegrityIssue: Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var logicalID: UUID?
    public var entityType: LedgerEntityType?
    public var revisionID: UUID?
    public var message: String
    public var isPending: Bool

    public init(
        id: String,
        logicalID: UUID? = nil,
        entityType: LedgerEntityType? = nil,
        revisionID: UUID? = nil,
        message: String,
        isPending: Bool = false
    ) {
        self.id = id
        self.logicalID = logicalID
        self.entityType = entityType
        self.revisionID = revisionID
        self.message = message
        self.isPending = isPending
    }
}

public struct PendingTransactionRevision: Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID { revisionID }
    public var logicalID: UUID
    public var revisionID: UUID
    public var parentRevisionID: UUID?
    public var createdAt: Date
    public var message: String

    public init(logicalID: UUID, revisionID: UUID, parentRevisionID: UUID?, createdAt: Date, message: String) {
        self.logicalID = logicalID
        self.revisionID = revisionID
        self.parentRevisionID = parentRevisionID
        self.createdAt = createdAt
        self.message = message
    }
}

public struct TransactionConflictCandidate: Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID { revisionID }
    public var revisionID: UUID
    public var parentRevisionID: UUID?
    public var createdAt: Date
    public var deviceID: String
    public var aggregate: TransactionAggregate
    public var isDeleted: Bool { aggregate.deletedAt != nil }

    public init(revisionID: UUID, parentRevisionID: UUID?, createdAt: Date, deviceID: String, aggregate: TransactionAggregate) {
        self.revisionID = revisionID
        self.parentRevisionID = parentRevisionID
        self.createdAt = createdAt
        self.deviceID = deviceID
        self.aggregate = aggregate
    }
}

/// 未解决的分支冲突视图：det 确定性 winner 已用于余额，其他版本保留供选择。
public struct TransactionConflictView: Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID { logicalID }
    public var logicalID: UUID
    public var revisionIDs: [UUID]
    public var winnerRevisionID: UUID
    public var candidates: [TransactionConflictCandidate]
    public var detectedAt: Date

    public init(
        logicalID: UUID,
        revisionIDs: [UUID],
        winnerRevisionID: UUID,
        candidates: [TransactionConflictCandidate],
        detectedAt: Date
    ) {
        self.logicalID = logicalID
        self.revisionIDs = revisionIDs
        self.winnerRevisionID = winnerRevisionID
        self.candidates = candidates
        self.detectedAt = detectedAt
    }
}

/// 由记录集合派生出的只读业务视图。所有余额/统计/预算/导出均消费同一投影。
public struct LedgerProjection: Sendable {
    public var activeDatasetID: UUID?
    public var activeGeneration: Int64
    public var dataset: LedgerDataset?
    public var datasetConflictCandidates: [UUID]
    public var settings: LedgerSettings
    public var calendar: ReportingCalendar

    public var accountTypes: [AccountType]
    public var accountGroups: [AccountGroup]
    public var accounts: [Account]
    public var categories: [Category]
    public var tags: [Tag]
    public var counterparties: [Counterparty]

    public var accountsByID: [UUID: Account]
    public var accountTypesByID: [UUID: AccountType]
    public var accountGroupsByID: [UUID: AccountGroup]
    public var categoriesByID: [UUID: Category]
    public var tagsByID: [UUID: Tag]
    public var counterpartiesByID: [UUID: Counterparty]

    public var templates: [TransactionTemplate]
    public var recurringRules: [RecurringRule]
    public var occurrenceEvents: [OccurrenceEventPayload]
    public var budgetPlans: [BudgetPlan]
    public var budgetPeriods: [BudgetPeriod]
    public var savingsGoals: [SavingsGoal]
    public var savingsAllocations: [SavingsAllocation]
    public var importBatches: [ImportBatch]
    public var notificationRecords: [NotificationRecord]
    public var syncConflicts: [SyncConflict]

    /// 有效且通过完整性审计、未删除的交易；按发生时间倒序、ID 稳定排序。
    public var transactions: [TransactionAggregate]
    /// 所有确定性胜出的 revision（含 tombstone、待修复的非法交易）；key 为 logicalID。
    public var transactionWinners: [UUID: TransactionAggregate]
    /// 每个 logicalID 的确定性胜出 revisionID；编辑/删除以此作为 parentRevisionID。
    public var transactionWinnerRevisionIDs: [UUID: UUID]
    /// 已处理过的幂等请求 key -> 交易 logicalID；重复保存/重试直接返回既有结果。
    public var requestKeyToLogicalID: [String: UUID]
    public var invalidTransactionIDs: Set<UUID>
    public var conflicts: [TransactionConflictView]
    public var pendingRevisions: [PendingTransactionRevision]
    public var issues: [ProjectionIntegrityIssue]

    public init(
        activeDatasetID: UUID? = nil,
        activeGeneration: Int64 = 0,
        dataset: LedgerDataset? = nil,
        datasetConflictCandidates: [UUID] = [],
        settings: LedgerSettings = LedgerSettings(),
        calendar: ReportingCalendar = ReportingCalendar.deviceDefault(),
        accountTypes: [AccountType] = [],
        accountGroups: [AccountGroup] = [],
        accounts: [Account] = [],
        categories: [Category] = [],
        tags: [Tag] = [],
        counterparties: [Counterparty] = [],
        templates: [TransactionTemplate] = [],
        recurringRules: [RecurringRule] = [],
        occurrenceEvents: [OccurrenceEventPayload] = [],
        budgetPlans: [BudgetPlan] = [],
        budgetPeriods: [BudgetPeriod] = [],
        savingsGoals: [SavingsGoal] = [],
        savingsAllocations: [SavingsAllocation] = [],
        importBatches: [ImportBatch] = [],
        notificationRecords: [NotificationRecord] = [],
        syncConflicts: [SyncConflict] = [],
        transactions: [TransactionAggregate] = [],
        transactionWinners: [UUID: TransactionAggregate] = [:],
        transactionWinnerRevisionIDs: [UUID: UUID] = [:],
        requestKeyToLogicalID: [String: UUID] = [:],
        invalidTransactionIDs: Set<UUID> = [],
        conflicts: [TransactionConflictView] = [],
        pendingRevisions: [PendingTransactionRevision] = [],
        issues: [ProjectionIntegrityIssue] = []
    ) {
        self.activeDatasetID = activeDatasetID
        self.activeGeneration = activeGeneration
        self.dataset = dataset
        self.datasetConflictCandidates = datasetConflictCandidates
        self.settings = settings
        self.calendar = calendar
        self.accountTypes = accountTypes
        self.accountGroups = accountGroups
        self.accounts = accounts
        self.categories = categories
        self.tags = tags
        self.counterparties = counterparties
        self.templates = templates
        self.recurringRules = recurringRules
        self.occurrenceEvents = occurrenceEvents
        self.budgetPlans = budgetPlans
        self.budgetPeriods = budgetPeriods
        self.savingsGoals = savingsGoals
        self.savingsAllocations = savingsAllocations
        self.importBatches = importBatches
        self.notificationRecords = notificationRecords
        self.syncConflicts = syncConflicts
        self.transactions = transactions
        self.transactionWinners = transactionWinners
        self.transactionWinnerRevisionIDs = transactionWinnerRevisionIDs
        self.requestKeyToLogicalID = requestKeyToLogicalID
        self.invalidTransactionIDs = invalidTransactionIDs
        self.conflicts = conflicts
        self.pendingRevisions = pendingRevisions
        self.issues = issues
        self.accountsByID = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
        self.accountTypesByID = Dictionary(uniqueKeysWithValues: accountTypes.map { ($0.id, $0) })
        self.accountGroupsByID = Dictionary(uniqueKeysWithValues: accountGroups.map { ($0.id, $0) })
        self.categoriesByID = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
        self.tagsByID = Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0) })
        self.counterpartiesByID = Dictionary(uniqueKeysWithValues: counterparties.map { ($0.id, $0) })
    }

    public var hasOpenConflicts: Bool { !conflicts.isEmpty }
    public var hasIssues: Bool { !issues.isEmpty || !invalidTransactionIDs.isEmpty || !pendingRevisions.isEmpty }

    /// 含非法但未删除的当前胜出版本；用于依赖保护、修复入口与冲突展示，不用于余额。
    public var nonDeletedWinnerAggregates: [TransactionAggregate] {
        transactionWinners.values.filter { $0.deletedAt == nil }.sorted(by: Self.transactionSort)
    }

    public func transaction(id: UUID) -> TransactionAggregate? {
        transactionWinners[id]
    }

    public func validTransaction(id: UUID) -> TransactionAggregate? {
        guard !invalidTransactionIDs.contains(id) else { return nil }
        return transactionWinners[id]
    }

    /// 按币种列出实际出现过的币种（账户、交易、预算、目标、模板），供选择器使用。
    public var knownCurrencyCodes: [String] {
        var codes = Set<String>()
        for account in accounts { codes.insert(account.currencyCode) }
        for tx in transactions { for code in tx.currencyCodes { codes.insert(code) } }
        for plan in budgetPlans { codes.insert(plan.currencyCode) }
        for goal in savingsGoals { codes.insert(goal.currencyCode) }
        codes.insert(settings.defaultCurrencyCode)
        return codes.sorted { lhs, rhs in
            if lhs == settings.defaultCurrencyCode { return true }
            if rhs == settings.defaultCurrencyCode { return false }
            return lhs < rhs
        }
    }

    public static func transactionSort(_ lhs: TransactionAggregate, _ rhs: TransactionAggregate) -> Bool {
        if lhs.occurredAt != rhs.occurredAt { return lhs.occurredAt > rhs.occurredAt }
        return lhs.logicalID.uuidString < rhs.logicalID.uuidString
    }
}
