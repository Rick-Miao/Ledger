import Foundation
import Observation

public enum LedgerStoreError: Error, LocalizedError, Equatable, Sendable {
    case notReady
    case notFound(String)
    case invalidInput(String)
    case notAllowed(String)
    case accountHasReferences(String)
    case nonZeroBalanceConfirmationRequired(String)
    case duplicateName(String)
    case batchNotApplicable(String)
    case conflict(String)
    case migrationTargetInvalid(String)
    case dataIncomplete(String)
    case saveFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notReady: return "账本尚未准备好，请稍后重试"
        case .notFound(let detail): return "未找到\(detail)"
        case .invalidInput(let detail): return detail
        case .notAllowed(let detail): return detail
        case .accountHasReferences(let detail): return detail
        case .nonZeroBalanceConfirmationRequired(let detail): return detail
        case .duplicateName(let detail): return "名称已存在：\(detail)"
        case .batchNotApplicable(let detail): return detail
        case .conflict(let detail): return "数据存在冲突：\(detail)"
        case .migrationTargetInvalid(let detail): return "迁移目标无效：\(detail)"
        case .dataIncomplete(let detail): return detail
        case .saveFailed(let detail): return "保存失败，原数据未改变：\(detail)"
        }
    }
}

public struct OnboardingSetup: Sendable {
    public var defaultCurrencyCode: String
    public var reportingTimeZoneID: String
    public var firstWeekday: Int
    /// 可跳过建账：nil 时仅完成设置，主界面展示创建账户引导。
    public var firstAccount: Account?

    public init(
        defaultCurrencyCode: String,
        reportingTimeZoneID: String,
        firstWeekday: Int,
        firstAccount: Account? = nil
    ) {
        self.defaultCurrencyCode = defaultCurrencyCode
        self.reportingTimeZoneID = reportingTimeZoneID
        self.firstWeekday = firstWeekday
        self.firstAccount = firstAccount
    }
}

/// 应用的唯一写入网关与可观察状态源。
///
/// - 所有写入先由纯领域规则校验，再交给 actor 仓库原子提交；失败不改内存状态、不丢表单输入。
/// - 写入成功后从记录重建投影（余额、统计、预算、卡片提示等共享同一份事实）。
/// - SwiftUI 只读 `projection` 与调用这些 async 方法；不直接接触 SwiftData。
@MainActor
@Observable
public final class LedgerStore {
    public private(set) var projection: LedgerProjection
    public private(set) var isLoading = false
    public private(set) var isSaving = false
    public private(set) var loadError: String?
    public internal(set) var lastRecurringRuns: [RecurringRunSummary] = []
    public internal(set) var lastRecurringRunAt: Date?
    /// 每次投影重建（加载/提交/刷新）递增；供根视图触发 Widget 快照、提醒与自动备份等派生工作。
    public private(set) var changeTick: Int = 0

    @ObservationIgnored public let deviceID: String
    @ObservationIgnored let repository: any LedgerRecordRepository
    @ObservationIgnored let nowProvider: @Sendable () -> Date
    @ObservationIgnored var recordsByID: [UUID: StoredRecord] = [:]
    @ObservationIgnored private var reconcilingConflicts = false

    public init(
        repository: any LedgerRecordRepository,
        deviceID: String = "local-\(UUID().uuidString)",
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.repository = repository
        self.deviceID = deviceID
        self.nowProvider = nowProvider
        self.projection = LedgerProjection()
    }

    // MARK: - Convenience views

    public var settings: LedgerSettings { projection.settings }
    public var accounts: [Account] { projection.accounts }
    public var accountTypes: [AccountType] { projection.accountTypes }
    public var accountGroups: [AccountGroup] { projection.accountGroups }
    public var categories: [Category] { projection.categories }
    public var tags: [Tag] { projection.tags }
    public var counterparties: [Counterparty] { projection.counterparties }
    public var transactions: [TransactionAggregate] { projection.transactions }
    public var calendar: ReportingCalendar { projection.calendar }
    public var isReady: Bool { projection.dataset != nil }

    public var expenseCategories: [Category] {
        categories.filter { $0.direction == .expense }
    }

    public var incomeCategories: [Category] {
        categories.filter { $0.direction == .income }
    }

    public var activeTemplates: [TransactionTemplate] {
        projection.templates.filter { !$0.archived }
    }

    public var activeRecurringRules: [RecurringRule] {
        projection.recurringRules.filter { $0.isEnabled }
    }

    public var regularAccounts: [Account] {
        projection.accounts.filter { !$0.isSystem }
    }

    public var systemAccounts: [Account] {
        projection.accounts.filter { $0.isSystem }
    }

    public var selectableAccounts: [Account] {
        selectableAccounts(currencyCode: nil)
    }

    /// 可用于普通记账/转账的账户：排除系统分账账户与归档账户；隐藏账户仍可记账，只是不在默认列表展示。
    public func selectableAccounts(currencyCode: String? = nil, includeHidden: Bool = true) -> [Account] {
        projection.accounts.filter { account in
            !account.isSystem && !account.isArchived &&
            (includeHidden || !account.isHidden) &&
            (currencyCode == nil || account.currencyCode == currencyCode)
        }
    }

    public func now() -> Date { nowProvider() }

    // MARK: - Lifecycle

    public func load() async {
        guard !isLoading else { return }
        isLoading = true
        loadError = nil
        defer { isLoading = false }
        do {
            let fetched = try await repository.fetchAll()
            recordsByID = Self.deduplicated(fetched)
            rebuildProjection()
            if projection.dataset == nil {
                try await bootstrapIfNeeded()
            }
            try await reconcileConflictsIfNeeded()
        } catch {
            loadError = error.localizedDescription
        }
    }

    public func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let fetched = try await repository.fetchAll()
            recordsByID = Self.deduplicated(fetched)
            rebuildProjection()
            if projection.dataset == nil { try await bootstrapIfNeeded() }
            try await reconcileConflictsIfNeeded()
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    public func clearLoadError() {
        loadError = nil
    }

    private static func deduplicated(_ records: [StoredRecord]) -> [UUID: StoredRecord] {
        var result: [UUID: StoredRecord] = [:]
        for record in records {
            if let existing = result[record.recordID] {
                if record.updatedAt > existing.updatedAt ||
                    (record.updatedAt == existing.updatedAt && record.revisionID.uuidString < existing.revisionID.uuidString) {
                    result[record.recordID] = record
                }
            } else {
                result[record.recordID] = record
            }
        }
        return result
    }

    public func rebuildProjection(now: Date? = nil) {
        projection = LedgerProjectionEngine.build(records: Array(recordsByID.values), now: now ?? nowProvider())
        changeTick &+= 1
    }

    /// 首次安装：确定性 dataset/settings + 默认账户类型、分组、预置分类。
    private func bootstrapIfNeeded() async throws {
        let now = nowProvider()
        let dataset = LedgerDataset(
            id: LedgerBootstrap.initialDatasetID,
            generation: 1,
            status: .active,
            createdAt: now
        )
        let timeZoneID = TimeZone.current.identifier
        let firstWeekday = (1...7).contains(Calendar.current.firstWeekday) ? Calendar.current.firstWeekday : 2
        let settings = LedgerSettings(
            id: LedgerBootstrap.settingsID,
            reportingTimeZoneID: timeZoneID,
            defaultCurrencyCode: CurrencyCatalog.defaultCode,
            firstWeekday: firstWeekday,
            onboardingCompleted: false,
            autoBackupEnabled: true,
            backupRetentionCount: 7
        )
        var records: [StoredRecord] = []
        records.append(try makeBootstrapRecord(entityType: .dataset, logicalID: dataset.id, payload: dataset, datasetID: dataset.id, generation: dataset.generation, now: now))
        records.append(try makeBootstrapRecord(entityType: .settings, logicalID: settings.id, payload: settings, datasetID: dataset.id, generation: dataset.generation, now: now))
        for type in LedgerBootstrap.defaultAccountTypes() {
            records.append(try makeBootstrapRecord(entityType: .accountType, logicalID: type.id, payload: type, datasetID: dataset.id, generation: dataset.generation, now: now))
        }
        for group in LedgerBootstrap.defaultAccountGroups() {
            records.append(try makeBootstrapRecord(entityType: .accountGroup, logicalID: group.id, payload: group, datasetID: dataset.id, generation: dataset.generation, now: now))
        }
        for category in LedgerBootstrap.defaultCategories() {
            records.append(try makeBootstrapRecord(entityType: .category, logicalID: category.id, payload: category, datasetID: dataset.id, generation: dataset.generation, now: now))
        }

        try await repository.commit(upserts: records, deleting: [])
        for record in records { recordsByID[record.recordID] = record }
        rebuildProjection()
    }

    private func makeBootstrapRecord<T: Encodable>(
        entityType: LedgerEntityType,
        logicalID: UUID,
        payload: T,
        datasetID: UUID,
        generation: Int64,
        now: Date
    ) throws -> StoredRecord {
        StoredRecord(
            recordID: logicalID,
            logicalID: logicalID,
            entityType: entityType,
            datasetID: datasetID,
            generation: generation,
            revisionID: UUID(),
            parentRevisionID: nil,
            deviceID: deviceID,
            createdAt: now,
            updatedAt: now,
            deletedAt: nil,
            payloadVersion: 1,
            payloadData: try RecordPayloadCodec.encode(payload)
        )
    }

    // MARK: - Record helpers

    func requireActiveDataset() throws -> LedgerDataset {
        guard let dataset = projection.dataset else { throw LedgerStoreError.notReady }
        return dataset
    }

    func latestLocalRecord(entityType: LedgerEntityType, logicalID: UUID) -> StoredRecord? {
        recordsByID.values
            .filter { $0.entityType == entityType && $0.logicalID == logicalID }
            .sorted {
                if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                return $0.revisionID.uuidString < $1.revisionID.uuidString
            }
            .first
    }

    /// 非交易实体的新 revision；recordID 固定为 logicalID，便于确定性覆盖与迁移。
    func makeEntityRecord<T: Encodable>(
        entityType: LedgerEntityType,
        logicalID: UUID,
        payload: T,
        now: Date,
        deletedAt: Date? = nil
    ) throws -> StoredRecord {
        let dataset = try requireActiveDataset()
        let existing = latestLocalRecord(entityType: entityType, logicalID: logicalID)
        return StoredRecord(
            recordID: logicalID,
            logicalID: logicalID,
            entityType: entityType,
            datasetID: dataset.id,
            generation: dataset.generation,
            revisionID: UUID(),
            parentRevisionID: existing?.revisionID,
            deviceID: deviceID,
            createdAt: existing?.createdAt ?? now,
            updatedAt: now,
            deletedAt: deletedAt,
            payloadVersion: 1,
            payloadData: try RecordPayloadCodec.encode(payload)
        )
    }

    /// 交易的不可变 revision 记录。
    func makeTransactionRecord(
        aggregate: TransactionAggregate,
        parentRevisionID: UUID?,
        now: Date,
        revisionID: UUID? = nil
    ) throws -> StoredRecord {
        let dataset = try requireActiveDataset()
        var copy = aggregate
        copy.updatedAt = now
        let revision = revisionID ?? UUID()
        let record = StoredRecord(
            recordID: revision,
            logicalID: copy.logicalID,
            entityType: .transaction,
            datasetID: dataset.id,
            generation: dataset.generation,
            revisionID: revision,
            parentRevisionID: parentRevisionID,
            deviceID: deviceID,
            createdAt: now,
            updatedAt: now,
            deletedAt: copy.deletedAt,
            payloadVersion: copy.payloadVersion,
            payloadData: try RecordPayloadCodec.encode(copy)
        )
        return record
    }

    /// 单一原子提交，成功后才更新内存投影；失败原数据/内存状态不变。
    func commit(upserts: [StoredRecord], deleting: [UUID] = []) async throws {
        let now = nowProvider()
        isSaving = true
        defer { isSaving = false }
        do {
            try await repository.commit(upserts: upserts, deleting: deleting)
        } catch {
            throw LedgerStoreError.saveFailed(error.localizedDescription)
        }
        for record in upserts { recordsByID[record.recordID] = record }
        for id in deleting { recordsByID.removeValue(forKey: id) }
        rebuildProjection(now: now)
    }

    // MARK: - Settings / onboarding

    public func completeOnboarding(_ setup: OnboardingSetup) async throws {
        guard CurrencyCatalog.currency(for: setup.defaultCurrencyCode) != nil else {
            throw LedgerStoreError.invalidInput("请选择受支持的默认币种")
        }
        guard TimeZone(identifier: setup.reportingTimeZoneID) != nil else {
            throw LedgerStoreError.invalidInput("无法识别所选报表时区")
        }
        guard (1...7).contains(setup.firstWeekday) else {
            throw LedgerStoreError.invalidInput("每周起始日必须在周日至周六之间")
        }
        let now = nowProvider()
        let candidateCalendar = try ReportingCalendar(timeZoneID: setup.reportingTimeZoneID, firstWeekday: setup.firstWeekday)
        var settings = projection.settings
        settings.defaultCurrencyCode = setup.defaultCurrencyCode.uppercased()
        settings.reportingTimeZoneID = setup.reportingTimeZoneID
        settings.firstWeekday = setup.firstWeekday
        settings.onboardingCompleted = true
        settings.id = LedgerBootstrap.settingsID

        var records: [StoredRecord] = []
        var createdAccountID: UUID?
        if var account = setup.firstAccount {
            guard account.currencyCode.uppercased() == settings.defaultCurrencyCode else {
                throw LedgerStoreError.invalidInput("首个账户币种应与所选默认币种一致")
            }
            account.currencyCode = account.currencyCode.uppercased()
            try validateNewAccount(account, calendar: candidateCalendar, now: now)
            account.openingDate = candidateCalendar.startOfDay(account.openingDate)
            account.sortOrder = 0
            createdAccountID = account.id
            let record = try makeEntityRecord(entityType: .account, logicalID: account.id, payload: account, now: now)
            records.append(record)
        }
        let settingsRecord = try makeEntityRecord(entityType: .settings, logicalID: settings.id, payload: settings, now: now)
        records.append(settingsRecord)

        try await commit(upserts: records)
        if let createdAccountID {
            rebuildProjection()
            _ = createdAccountID
        }
    }

    /// 更新业务设置（默认币种、报表时区、首周日、通知偏好、自动备份、Widget 偏好）。
    public func updateSettings(_ candidate: LedgerSettings) async throws {
        guard candidate.id == LedgerBootstrap.settingsID else {
            throw LedgerStoreError.invalidInput("设置标识异常")
        }
        guard CurrencyCatalog.currency(for: candidate.defaultCurrencyCode) != nil else {
            throw LedgerStoreError.invalidInput("请选择受支持的默认币种")
        }
        guard TimeZone(identifier: candidate.reportingTimeZoneID) != nil else {
            throw LedgerStoreError.invalidInput("无法识别所选报表时区")
        }
        guard (1...7).contains(candidate.firstWeekday) else {
            throw LedgerStoreError.invalidInput("每周起始日无效")
        }
        guard (1...60).contains(candidate.backupRetentionCount) else {
            throw LedgerStoreError.invalidInput("备份保留数量需在 1–60 之间")
        }
        guard (0...23).contains(candidate.notificationPreferences.dailyReminderHour),
              (0...59).contains(candidate.notificationPreferences.dailyReminderMinute) else {
            throw LedgerStoreError.invalidInput("每日记账提醒时间无效")
        }
        if let widgetCurrency = candidate.widgetCurrencyCode,
           CurrencyCatalog.currency(for: widgetCurrency) == nil {
            throw LedgerStoreError.invalidInput("Widget 币种无效")
        }
        let now = nowProvider()
        let record = try makeEntityRecord(entityType: .settings, logicalID: candidate.id, payload: candidate, now: now)
        try await commit(upserts: [record])
    }

    /// 仅更新部分设置字段；用于设置页开关/选择器。
    public func updateSettings(_ transform: (inout LedgerSettings) -> Void) async throws {
        var candidate = projection.settings
        transform(&candidate)
        try await updateSettings(candidate)
    }

    // MARK: - Sync conflict persistence reconciliation

    /// 将推导出的未解决冲突写入 SyncConflict 记录；已消失的旧冲突标记为 resolved（保留被弃分支历史）。
    func reconcileConflictsIfNeeded() async throws {
        guard !reconcilingConflicts else { return }
        reconcilingConflicts = true
        defer { reconcilingConflicts = false }
        for _ in 0..<4 {
            let now = nowProvider()
            var upserts: [StoredRecord] = []
            let byLogical = Dictionary(projection.syncConflicts.map { ($0.logicalID, $0) }, uniquingKeysWith: { lhs, rhs in lhs.detectedAt >= rhs.detectedAt ? lhs : rhs })
            for view in projection.conflicts {
                let existing = byLogical[view.logicalID]
                if let existing, existing.status == .open, Set(existing.revisionIDs) == Set(view.revisionIDs) { continue }
                let conflict = SyncConflict(
                    logicalID: view.logicalID,
                    revisionIDs: view.revisionIDs,
                    selectedRevisionID: nil,
                    status: .open,
                    detectedAt: existing?.detectedAt ?? view.detectedAt,
                    resolvedAt: nil
                )
                upserts.append(try makeEntityRecord(entityType: .syncConflict, logicalID: conflict.id, payload: conflict, now: now))
            }
            let openIDs = Set(projection.conflicts.map(\.logicalID))
            for existing in projection.syncConflicts where existing.status == .open && !openIDs.contains(existing.logicalID) {
                let winner = projection.transactionWinnerRevisionIDs[existing.logicalID]
                let resolved = SyncConflict(
                    logicalID: existing.logicalID,
                    revisionIDs: existing.revisionIDs,
                    selectedRevisionID: winner,
                    status: .resolved,
                    detectedAt: existing.detectedAt,
                    resolvedAt: now
                )
                upserts.append(try makeEntityRecord(entityType: .syncConflict, logicalID: resolved.id, payload: resolved, now: now))
            }
            guard !upserts.isEmpty else { return }
            try await commit(upserts: upserts)
        }
    }

    /// 用户选择保留某个冲突版本；其他分支被记为已弃并在未来重新出现分歧时再次提示。
    public func resolveConflict(logicalID: UUID, keeping revisionID: UUID) async throws {
        guard let view = projection.conflicts.first(where: { $0.logicalID == logicalID }) else {
            throw LedgerStoreError.notFound("未解决的冲突")
        }
        guard view.candidates.contains(where: { $0.revisionID == revisionID }) else {
            throw LedgerStoreError.invalidInput("所选版本不在当前冲突候选中")
        }
        let now = nowProvider()
        let existing = projection.syncConflicts.first(where: { $0.logicalID == logicalID })
        let resolved = SyncConflict(
            logicalID: logicalID,
            revisionIDs: view.revisionIDs,
            selectedRevisionID: revisionID,
            status: .resolved,
            detectedAt: existing?.detectedAt ?? view.detectedAt,
            resolvedAt: now
        )
        let record = try makeEntityRecord(entityType: .syncConflict, logicalID: resolved.id, payload: resolved, now: now)
        try await commit(upserts: [record])
    }

    // MARK: - Current balances (derived)

    public func currentBalance(for accountID: UUID) -> Int64 {
        guard let account = projection.accountsByID[accountID] else { return 0 }
        return (try? BalanceEngine.currentBalance(for: account, transactions: projection.transactions, now: nowProvider())) ?? 0
    }

    public func currentBalances() -> [UUID: Int64] {
        (try? BalanceEngine.balances(accounts: projection.accounts, transactions: projection.transactions, at: nowProvider(), includeAtDate: true)) ?? [:]
    }

    public func netWorthByCurrency() -> [CurrencyNetWorth] {
        (try? BalanceEngine.netWorthByCurrency(accounts: projection.accounts, transactions: projection.transactions, at: nowProvider(), includeAtDate: true)) ?? []
    }
}
