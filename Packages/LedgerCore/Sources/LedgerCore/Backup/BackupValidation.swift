import Foundation

// MARK: - 内部数据结构

/// `records` 中一条已识别实体类型、payloadVersion 受支持的记录。
private struct ScannedRecord {
    let index: Int
    let record: BackupStoredRecord
    let type: LedgerEntityType
}

/// 已按共享 `RecordPayloadCodec` 解码出的实体 payload 及来源记录。
private struct DecodedEntry<T> {
    let index: Int
    let record: BackupStoredRecord
    let value: T
}

/// 投影后“有效”的非交易实体索引（tombstone 与 logicalID 不一致者已排除）。
private struct EntityIndex {
    let accountTypes: [UUID: DecodedEntry<AccountType>]
    let accountGroups: [UUID: DecodedEntry<AccountGroup>]
    let accounts: [UUID: DecodedEntry<Account>]
    let categories: [UUID: DecodedEntry<Category>]
    let tags: [UUID: DecodedEntry<Tag>]
    let counterparties: [UUID: DecodedEntry<Counterparty>]
    let templates: [UUID: DecodedEntry<TransactionTemplate>]
    let recurringRules: [UUID: DecodedEntry<RecurringRule>]
    let importBatches: [UUID: DecodedEntry<ImportBatch>]
    let budgetPlans: [UUID: DecodedEntry<BudgetPlan>]
    let savingsGoals: [UUID: DecodedEntry<SavingsGoal>]
}

/// 备份内容的记录/领域/引用校验器。
///
/// 复用关系：
/// - **投影与交易完整性**：构造与恢复后等价的记录集合（封套 dataset/settings 合成两条记录 +
///   业务记录），调用 `LedgerProjectionEngine.build(records:now:)`；无效交易由
///   `TransactionIntegrityAuditor` 给出逐条中文原因（结构、币种、退款/结算累计上限、引用缺失等）。
/// - **额外镜像检查**：复用之外再补充 `TransactionIntegrityAuditor` 未覆盖的稳定 ID 唯一性、
///   posting role 与系统账户匹配、转账手续费分配条数、退款“明细 ↔ 分配”一一对应、
///   退款明细分类快照、结算 counterpartyID 一致性等。
/// - **非交易实体**：字段与引用校验（账户类型/分组、分类两级与方向、预算周期、储蓄币种/资产账户、
///   同步冲突候选等）。历史归档对象允许被历史交易/预算引用（不做写入期拒绝）。
///
/// 已知局限：
/// - 只对“确定性胜出且未删除”的交易做完整语义审计；被替代的历史 revision / tombstone 仅做
///   payload 可解码、logicalID/payloadVersion 身份与 revision 链检查（它们不参与投影）。
/// - 不重算账户余额/预算使用量（派生视图由投影/引擎负责），也不校验 `AdjustmentDetails.bookBalanceMinor`
///   与当前回填后的余额一致（它是保存时快照，后续回填是合法的）。
/// - checksum 不是身份鉴权；恶意构造且摘要自洽的备份仍须通过本校验器的领域规则。
/// - 若“待解析”的交易被退款/结算引用（例如缺失父 revision 的原交易），由于无法验证引用与累计上限，
///   关联交易会被 `TransactionIntegrityAuditor` 判为无效并升级为 error；仅当待解析交易不被其他
///   交易引用时，缺失父 revision 才是 warning 级（可恢复并保留待解析状态）。
/// - `SyncConflict.selectedRevisionID` 不在旧 `revisionIDs` 内只作 warning（存储层在冲突消失时会记录
///   确定性胜出的新 revision 作为 selected）。
public enum BackupValidator {
    /// 当前支持的各实体 payload 版本（v1）。
    static let supportedPayloadVersion = 1

    // MARK: - 入口

    /// 对封套执行完整校验（封套级 + 记录 + 领域 + 引用/累计），返回问题列表与预览。
    /// 不抛错、不修改任何数据；`report.isValid == false` 时调用方必须拒绝恢复。
    public static func validate(_ envelope: BackupEnvelope) -> BackupValidationReport {
        var issues: [BackupValidationIssue] = []
        var unknownEntityTypes: Set<String> = []
        var unknownRecordCount = 0

        validateEnvelopeBasics(envelope, &issues)

        // 1) 物理记录扫描：身份、重复、未知/保留实体、payloadVersion。
        var scanned: [ScannedRecord] = []
        var seenRecordIDs: [UUID: Int] = [:]
        var seenRevisionIDs: [UUID: Int] = [:]

        for (index, record) in envelope.records.enumerated() {
            if let first = seenRecordIDs[record.recordID] {
                addError(&issues, .duplicateRecordID,
                         "records[\(index)] 与 records[\(first)] 的 recordID 重复（\(record.recordID.uuidString)）；每个物理记录必须唯一。",
                         record, index)
            } else {
                seenRecordIDs[record.recordID] = index
            }
            if let first = seenRevisionIDs[record.revisionID] {
                addError(&issues, .duplicateRevisionID,
                         "records[\(index)] 与 records[\(first)] 的 revisionID 重复（\(record.revisionID.uuidString)）；同一 revision 只能出现一次。",
                         record, index)
            } else {
                seenRevisionIDs[record.revisionID] = index
            }

            if record.datasetID != envelope.datasetID {
                addError(&issues, .identityMismatch,
                         "记录 datasetID（\(record.datasetID.uuidString)）与封套 datasetID（\(envelope.datasetID.uuidString)）不一致。",
                         record, index)
            }
            if record.generation != envelope.generation {
                addError(&issues, .identityMismatch,
                         "记录 generation（\(record.generation)）与封套 generation（\(envelope.generation)）不一致。",
                         record, index)
            }
            if record.deviceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                addWarning(&issues, .identityMismatch, "记录缺少 deviceID，来源设备不可追溯。", record, index)
            }
            if record.createdAt > record.updatedAt {
                addWarning(&issues, .identityMismatch, "记录 createdAt 晚于 updatedAt，时间戳可能来自异常时钟。", record, index)
            }

            guard let type = LedgerEntityType(rawValue: record.entityTypeRaw) else {
                unknownEntityTypes.insert(record.entityTypeRaw)
                unknownRecordCount += 1
                addError(&issues, .unknownEntityType,
                         "records[\(index)] 的实体类型“\(record.entityTypeRaw)”未知，可能来自更高版本或已损坏；为避免静默丢失已拒绝恢复。",
                         record, index)
                continue
            }
            if type == .dataset || type == .settings {
                addError(&issues, .reservedEntityType,
                         "records[\(index)] 含 \(type.rawValue) 记录：dataset/settings 必须位于封套顶层，不能重复放入 records。",
                         record, index)
                continue
            }
            if type == .transaction && record.recordID != record.revisionID {
                addError(&issues, .identityMismatch,
                         "交易记录的 recordID 必须等于 revisionID（不可变 revision 语义）。",
                         record, index)
            }
            if record.payloadVersion < 1 {
                addError(&issues, .unsupportedPayloadVersion,
                         "记录 payloadVersion 无效（\(record.payloadVersion)）。",
                         record, index)
                continue
            }
            if record.payloadVersion > supportedPayloadVersion {
                addError(&issues, .unsupportedPayloadVersion,
                         "记录 payloadVersion \(record.payloadVersion) 高于当前支持版本 \(supportedPayloadVersion)（实体 \(type.rawValue)），拒绝前向 payload。",
                         record, index)
                continue
            }
            scanned.append(ScannedRecord(index: index, record: record, type: type))
        }

        // 2) revision 父子链：自引用、跨逻辑记录父节点、缺失父节点（warning）、成环。
        validateRevisionChains(scanned, &issues)

        // 3) 解码全部 payload（类型化模型，共享毫秒日期约定）。
        let accountTypes = decodePayloads(AccountType.self, .accountType, scanned, &issues)
        let accountGroups = decodePayloads(AccountGroup.self, .accountGroup, scanned, &issues)
        let accounts = decodePayloads(Account.self, .account, scanned, &issues)
        let categories = decodePayloads(Category.self, .category, scanned, &issues)
        let tags = decodePayloads(Tag.self, .tag, scanned, &issues)
        let counterparties = decodePayloads(Counterparty.self, .counterparty, scanned, &issues)
        let transactions = decodePayloads(TransactionAggregate.self, .transaction, scanned, &issues)
        let templates = decodePayloads(TransactionTemplate.self, .template, scanned, &issues)
        let recurringRules = decodePayloads(RecurringRule.self, .recurringRule, scanned, &issues)
        let occurrenceEvents = decodePayloads(OccurrenceEventPayload.self, .occurrenceEvent, scanned, &issues)
        let budgetPlans = decodePayloads(BudgetPlan.self, .budgetPlan, scanned, &issues)
        let budgetPeriods = decodePayloads(BudgetPeriod.self, .budgetPeriod, scanned, &issues)
        let savingsGoals = decodePayloads(SavingsGoal.self, .savingsGoal, scanned, &issues)
        let savingsAllocations = decodePayloads(SavingsAllocation.self, .savingsAllocation, scanned, &issues)
        let importBatches = decodePayloads(ImportBatch.self, .importBatch, scanned, &issues)
        let notificationRecords = decodePayloads(NotificationRecord.self, .notificationRecord, scanned, &issues)
        let syncConflicts = decodePayloads(SyncConflict.self, .syncConflict, scanned, &issues)
        let backupMetadata = decodePayloads(BackupMetadata.self, .backupMetadata, scanned, &issues)

        // 4) payload 身份校验。
        checkIdentity(accountTypes, "账户类型", { $0.id }, &issues)
        checkIdentity(accountGroups, "账户分组", { $0.id }, &issues)
        checkIdentity(accounts, "账户", { $0.id }, &issues)
        checkIdentity(categories, "分类", { $0.id }, &issues)
        checkIdentity(tags, "标签", { $0.id }, &issues)
        checkIdentity(counterparties, "交易对象", { $0.id }, &issues)
        checkIdentity(templates, "交易模板", { $0.id }, &issues)
        checkIdentity(recurringRules, "周期规则", { $0.id }, &issues)
        checkIdentity(budgetPlans, "预算计划", { $0.id }, &issues)
        checkIdentity(budgetPeriods, "预算周期", { $0.id }, &issues)
        checkIdentity(savingsGoals, "储蓄目标", { $0.id }, &issues)
        checkIdentity(savingsAllocations, "储蓄分配", { $0.id }, &issues)
        checkIdentity(importBatches, "导入批次", { $0.id }, &issues)
        checkIdentity(notificationRecords, "通知记录", { $0.id }, &issues)
        checkIdentity(syncConflicts, "同步冲突", { $0.id }, &issues)
        checkIdentity(backupMetadata, "备份元数据", { $0.id }, &issues)
        for entry in transactions {
            if entry.value.logicalID != entry.record.logicalID {
                addError(&issues, .identityMismatch,
                         "交易 payload 的 logicalID（\(entry.value.logicalID.uuidString)）与记录 logicalID（\(entry.record.logicalID.uuidString)）不一致。",
                         entry.record, entry.index)
            }
            if entry.value.payloadVersion != entry.record.payloadVersion {
                addError(&issues, .unsupportedPayloadVersion,
                         "交易 payload 内 payloadVersion（\(entry.value.payloadVersion)）与记录 payloadVersion（\(entry.record.payloadVersion)）不一致。",
                         entry.record, entry.index)
            }
        }

        // 5) 构造与恢复后等价的记录集并运行投影引擎（含 TransactionIntegrityAuditor）。
        let projection = buildProjection(envelope: envelope, scanned: scanned, transactions: transactions, &issues)

        // 6) 投影审计出的无效交易 → error。
        if let projection {
            let auditMessages = projection.issues.filter {
                $0.entityType == .transaction && !$0.isPending && $0.id.hasPrefix("transaction-invalid-")
            }
            for logicalID in projection.invalidTransactionIDs.sorted(by: { $0.uuidString < $1.uuidString }) {
                let messages = auditMessages.filter { $0.logicalID == logicalID }.map(\.message)
                let detail = messages.isEmpty
                    ? "交易未通过完整性审计（结构、引用或累计金额非法）。"
                    : "交易未通过完整性审计：" + messages.joined(separator: "；")
                issues.append(BackupValidationIssue(
                    code: .invalidTransaction,
                    severity: .error,
                    message: detail,
                    logicalID: logicalID,
                    entityType: LedgerEntityType.transaction.rawValue
                ))
            }
        }

        // 7) 非交易实体字段/引用校验（基于确定性有效版本）。
        let effective = EntityIndex(
            accountTypes: keyed(effectiveEntries(accountTypes, id: { $0.id }), id: { $0.id }),
            accountGroups: keyed(effectiveEntries(accountGroups, id: { $0.id }), id: { $0.id }),
            accounts: keyed(effectiveEntries(accounts, id: { $0.id }), id: { $0.id }),
            categories: keyed(effectiveEntries(categories, id: { $0.id }), id: { $0.id }),
            tags: keyed(effectiveEntries(tags, id: { $0.id }), id: { $0.id }),
            counterparties: keyed(effectiveEntries(counterparties, id: { $0.id }), id: { $0.id }),
            templates: keyed(effectiveEntries(templates, id: { $0.id }), id: { $0.id }),
            recurringRules: keyed(effectiveEntries(recurringRules, id: { $0.id }), id: { $0.id }),
            importBatches: keyed(effectiveEntries(importBatches, id: { $0.id }), id: { $0.id }),
            budgetPlans: keyed(effectiveEntries(budgetPlans, id: { $0.id }), id: { $0.id }),
            savingsGoals: keyed(effectiveEntries(savingsGoals, id: { $0.id }), id: { $0.id })
        )
        validateEntities(
            effective: effective,
            effectiveAccountTypes: effectiveEntries(accountTypes, id: { $0.id }),
            effectiveAccountGroups: effectiveEntries(accountGroups, id: { $0.id }),
            effectiveAccounts: effectiveEntries(accounts, id: { $0.id }),
            effectiveCategories: effectiveEntries(categories, id: { $0.id }),
            effectiveTags: effectiveEntries(tags, id: { $0.id }),
            effectiveCounterparties: effectiveEntries(counterparties, id: { $0.id }),
            effectiveTemplates: effectiveEntries(templates, id: { $0.id }),
            effectiveRecurringRules: effectiveEntries(recurringRules, id: { $0.id }),
            effectiveOccurrenceEvents: effectiveEntries(occurrenceEvents, id: { _ in nil }),
            effectiveBudgetPlans: effectiveEntries(budgetPlans, id: { $0.id }),
            effectiveBudgetPeriods: effectiveEntries(budgetPeriods, id: { $0.id }),
            effectiveSavingsGoals: effectiveEntries(savingsGoals, id: { $0.id }),
            effectiveSavingsAllocations: effectiveEntries(savingsAllocations, id: { $0.id }),
            effectiveImportBatches: effectiveEntries(importBatches, id: { $0.id }),
            effectiveNotificationRecords: effectiveEntries(notificationRecords, id: { $0.id }),
            effectiveSyncConflicts: effectiveEntries(syncConflicts, id: { $0.id }),
            effectiveBackupMetadata: effectiveEntries(backupMetadata, id: { $0.id }),
            &issues
        )

        // 8) 交易额外镜像检查（审计器未覆盖的稳定 ID/role/退款明细-分配一一对应等）。
        validateTransactionExtras(
            transactions: transactions,
            projection: projection,
            &issues
        )

        // 9) 组装 payload 与预览。
        var payloads = VerifiedBackupPayloads()
        payloads.accountTypes = accountTypes.map(\.value)
        payloads.accountGroups = accountGroups.map(\.value)
        payloads.accounts = accounts.map(\.value)
        payloads.categories = categories.map(\.value)
        payloads.tags = tags.map(\.value)
        payloads.counterparties = counterparties.map(\.value)
        payloads.transactions = transactions.map(\.value)
        payloads.templates = templates.map(\.value)
        payloads.recurringRules = recurringRules.map(\.value)
        payloads.occurrenceEvents = occurrenceEvents.map(\.value)
        payloads.budgetPlans = budgetPlans.map(\.value)
        payloads.budgetPeriods = budgetPeriods.map(\.value)
        payloads.savingsGoals = savingsGoals.map(\.value)
        payloads.savingsAllocations = savingsAllocations.map(\.value)
        payloads.importBatches = importBatches.map(\.value)
        payloads.notificationRecords = notificationRecords.map(\.value)
        payloads.syncConflicts = syncConflicts.map(\.value)
        payloads.backupMetadata = backupMetadata.map(\.value)
        payloads.effectiveTransactions = projection?.transactions ?? []

        let preview = makePreview(
            envelope: envelope,
            issues: issues,
            unknownEntityTypes: unknownEntityTypes,
            unknownRecordCount: unknownRecordCount,
            projection: projection
        )
        return BackupValidationReport(issues: issues, preview: preview, payloads: payloads)
    }

    // MARK: - 封套级校验

    private static func validateEnvelopeBasics(_ envelope: BackupEnvelope, _ issues: inout [BackupValidationIssue]) {
        if envelope.format != BackupFormat.identifier {
            addError(&issues, .invalidFormat, "不认识的备份格式“\(envelope.format)”；仅支持“\(BackupFormat.identifier)”。")
        }
        if envelope.schemaVersion > BackupFormat.currentSchemaVersion {
            addError(&issues, .unsupportedSchemaVersion,
                     "备份格式版本 \(envelope.schemaVersion) 高于当前支持的版本 \(BackupFormat.currentSchemaVersion)，已拒绝前向版本。")
        } else if envelope.schemaVersion < 1 {
            addError(&issues, .unsupportedSchemaVersion, "备份格式版本号无效：\(envelope.schemaVersion)。")
        } else if envelope.schemaVersion != BackupFormat.currentSchemaVersion {
            addError(&issues, .unsupportedSchemaVersion,
                     "备份格式版本 \(envelope.schemaVersion) 暂不支持（当前 \(BackupFormat.currentSchemaVersion)）。")
        }
        if envelope.appVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            addWarning(&issues, .invalidEnvelope, "备份缺少 appVersion，无法追溯生成版本。")
        }
        if envelope.algorithm != BackupFormat.checksumAlgorithm {
            addError(&issues, .unsupportedChecksumAlgorithm,
                     "不支持的摘要算法：\(envelope.algorithm)；仅支持 \(BackupFormat.checksumAlgorithm)。")
        }
        if !BackupCodec.isValidChecksumHex(envelope.checksum) {
            addError(&issues, .invalidChecksum,
                     "checksum 必须是 \(BackupFormat.checksumHexLength) 位十六进制 SHA-256。")
        } else if let computed = try? BackupCodec.computeChecksum(for: envelope) {
            if envelope.checksum.lowercased() != computed {
                addError(&issues, .checksumMismatch,
                         "SHA-256 摘要不一致：文件内 \(envelope.checksum)，实际计算 \(computed)。备份可能已损坏或被修改。")
            }
        } else {
            addError(&issues, .invalidChecksum, "无法计算备份的 SHA-256 摘要。")
        }

        if envelope.generation < 1 {
            addError(&issues, .invalidDataset, "数据集 generation 必须 ≥ 1（当前 \(envelope.generation)）。")
        }
        if let parent = envelope.dataset.parentGeneration {
            if parent < 1 {
                addError(&issues, .invalidDataset, "parentGeneration 必须 ≥ 1（当前 \(parent)）。")
            } else if parent >= envelope.generation {
                addError(&issues, .invalidDataset,
                         "parentGeneration（\(parent)）必须小于 generation（\(envelope.generation)）。")
            }
        }
        if (envelope.dataset.parentGeneration == nil) != (envelope.dataset.parentDatasetID == nil) {
            addWarning(&issues, .invalidDataset, "parentGeneration 与 parentDatasetID 仅提供其一，数据集血缘信息不完整。")
        }
        if envelope.dataset.status != .active {
            addWarning(&issues, .invalidDataset,
                       "备份内数据集状态为 \(envelope.dataset.status.rawValue)；恢复后将以新 generation 的 active 数据集生效。")
        }
        validateSettings(envelope.settings, &issues)
    }

    private static func validateSettings(_ settings: LedgerSettings, _ issues: inout [BackupValidationIssue]) {
        if TimeZone(identifier: settings.reportingTimeZoneID) == nil {
            addError(&issues, .invalidSettings, "报表时区无法识别：\(settings.reportingTimeZoneID)。")
        }
        if !isValidCurrencyCode(settings.defaultCurrencyCode) {
            addError(&issues, .invalidSettings,
                     "默认币种无效：\(settings.defaultCurrencyCode)（需为受支持的 ISO 4217 大写代码）。")
        }
        if !(1...7).contains(settings.firstWeekday) {
            addError(&issues, .invalidSettings, "每周起始日必须在 1...7（当前 \(settings.firstWeekday)）。")
        }
        if !(1...60).contains(settings.backupRetentionCount) {
            addError(&issues, .invalidSettings,
                     "本地备份保留数量必须在 1...60（当前 \(settings.backupRetentionCount)）。")
        }
        let prefs = settings.notificationPreferences
        if !(0...23).contains(prefs.dailyReminderHour) || !(0...59).contains(prefs.dailyReminderMinute) {
            addError(&issues, .invalidSettings,
                     "每日提醒时间无效（\(prefs.dailyReminderHour):\(prefs.dailyReminderMinute)）。")
        }
        if let code = settings.widgetCurrencyCode, !isValidCurrencyCode(code) {
            addError(&issues, .invalidSettings, "Widget 币种无效：\(code)。")
        }
    }

    private static func isValidCurrencyCode(_ code: String) -> Bool {
        guard code == code.uppercased(), code == code.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        return CurrencyCatalog.currency(for: code) != nil
    }

    // MARK: - revision 链

    private static func validateRevisionChains(_ scanned: [ScannedRecord], _ issues: inout [BackupValidationIssue]) {
        var byRevision: [UUID: ScannedRecord] = [:]
        for item in scanned where byRevision[item.record.revisionID] == nil {
            byRevision[item.record.revisionID] = item
        }

        var cycleRevisionIDs: Set<UUID> = []
        for item in scanned {
            let record = item.record
            guard let parentID = record.parentRevisionID else { continue }
            if parentID == record.revisionID {
                addError(&issues, .invalidRevisionChain,
                         "父 revision 指向自身（\(record.revisionID.uuidString)）。",
                         record, item.index)
            } else if let parent = byRevision[parentID] {
                if parent.record.logicalID != record.logicalID || parent.type != item.type {
                    addError(&issues, .invalidRevisionChain,
                             "父 revision \(parentID.uuidString) 属于另一逻辑记录或实体类型（应为 logicalID \(record.logicalID.uuidString) / \(item.type.rawValue)）。",
                             record, item.index)
                }
            } else {
                addWarning(&issues, .missingParentRevision,
                           "缺少父 revision \(parentID.uuidString)：该分支将保持待解析（交易不参与投影）或历史版本不完整；恢复会保留该记录。",
                           record, item.index)
            }

            // 沿父链上溯，检测成环（含自引用）。
            var path: [UUID] = []
            var cursor: UUID? = record.revisionID
            while let current = cursor {
                if let position = path.firstIndex(of: current) {
                    for id in path[position...] { cycleRevisionIDs.insert(id) }
                    break
                }
                path.append(current)
                guard let node = byRevision[current] else { break }
                cursor = node.record.parentRevisionID
            }
        }
        for item in scanned where cycleRevisionIDs.contains(item.record.revisionID) {
            addError(&issues, .invalidRevisionChain,
                     "revision 父子关系成环（\(item.record.revisionID.uuidString)），无法确定有效版本。",
                     item.record, item.index)
        }
    }

    // MARK: - payload 解码与身份

    private static func decodePayloads<T: Decodable>(
        _ type: T.Type,
        _ entityType: LedgerEntityType,
        _ records: [ScannedRecord],
        _ issues: inout [BackupValidationIssue]
    ) -> [DecodedEntry<T>] {
        var result: [DecodedEntry<T>] = []
        for item in records where item.type == entityType {
            do {
                let value = try RecordPayloadCodec.decodeString(T.self, from: item.record.payloadData)
                result.append(DecodedEntry(index: item.index, record: item.record, value: value))
            } catch {
                addError(&issues, .invalidPayload,
                         "records[\(item.index)]（实体 \(entityType.rawValue)）的 payload 无法解码为 \(T.self)：\(brief(error))",
                         item.record, item.index)
            }
        }
        return result
    }

    private static func brief(_ error: Error) -> String {
        let text = String(describing: error)
        return text.count > 220 ? String(text.prefix(220)) + "…" : text
    }

    private static func checkIdentity<T>(
        _ entries: [DecodedEntry<T>],
        _ label: String,
        _ id: (T) -> UUID?,
        _ issues: inout [BackupValidationIssue]
    ) {
        for entry in entries {
            if let payloadID = id(entry.value), payloadID != entry.record.logicalID {
                addError(&issues, .identityMismatch,
                         "\(label) payload 的 id（\(payloadID.uuidString)）与记录 logicalID（\(entry.record.logicalID.uuidString)）不一致。",
                         entry.record, entry.index)
            }
        }
    }

    /// 与 `LedgerProjectionEngine.decodeEffective` 相同的有效版本选择：
    /// 同一 logicalID 取 updatedAt 最新、revisionID 字符串升序者；tombstone 不返回。
    private static func effectiveEntries<T>(
        _ entries: [DecodedEntry<T>],
        id: (T) -> UUID?
    ) -> [DecodedEntry<T>] {
        var groups: [UUID: [DecodedEntry<T>]] = [:]
        for entry in entries {
            if let payloadID = id(entry.value), payloadID != entry.record.logicalID { continue }
            groups[entry.record.logicalID, default: []].append(entry)
        }
        var result: [DecodedEntry<T>] = []
        for (_, group) in groups {
            let sorted = group.sorted { lhs, rhs in
                if lhs.record.updatedAt != rhs.record.updatedAt { return lhs.record.updatedAt > rhs.record.updatedAt }
                return lhs.record.revisionID.uuidString < rhs.record.revisionID.uuidString
            }
            if let first = sorted.first, first.record.deletedAt == nil {
                result.append(first)
            }
        }
        return result.sorted { $0.record.logicalID.uuidString < $1.record.logicalID.uuidString }
    }

    private static func keyed<T>(
        _ entries: [DecodedEntry<T>],
        id: (T) -> UUID?
    ) -> [UUID: DecodedEntry<T>] {
        var result: [UUID: DecodedEntry<T>] = [:]
        for entry in entries {
            if let key = id(entry.value), result[key] == nil { result[key] = entry }
        }
        return result
    }

    // MARK: - 投影

    private static func buildProjection(
        envelope: BackupEnvelope,
        scanned: [ScannedRecord],
        transactions: [DecodedEntry<TransactionAggregate>],
        _ issues: inout [BackupValidationIssue]
    ) -> LedgerProjection? {
        var stored: [StoredRecord] = []
        stored.reserveCapacity(scanned.count + 2)
        for item in scanned {
            do {
                stored.append(try item.record.toStoredRecord())
            } catch {
                addError(&issues, .invalidPayload,
                         "records[\(item.index)] 无法映射回存储层 StoredRecord：\(error.localizedDescription)",
                         item.record, item.index)
            }
        }

        let dataset = envelope.ledgerDataset
        guard let datasetRecord = try? BackupRestorePlanner.makeDatasetRecord(
            dataset: dataset,
            deviceID: "__backup_validator__",
            now: envelope.dataset.createdAt
        ), let settingsRecord = try? BackupRestorePlanner.makeSettingsRecord(
            settings: envelope.settings,
            datasetID: envelope.datasetID,
            generation: envelope.generation,
            deviceID: "__backup_validator__",
            now: envelope.createdAt
        ) else {
            addError(&issues, .invalidPayload, "无法构造用于预览校验的 Dataset/Settings 记录。")
            return nil
        }

        var now = envelope.createdAt
        for entry in transactions {
            let tx = entry.value
            if tx.occurredAt > now { now = tx.occurredAt }
            if tx.updatedAt > now { now = tx.updatedAt }
            if tx.createdAt > now { now = tx.createdAt }
        }
        return LedgerProjectionEngine.build(
            records: [datasetRecord, settingsRecord] + stored,
            now: now
        )
    }

    // MARK: - 非交易实体字段/引用校验

    private static func validateEntities(
        effective: EntityIndex,
        effectiveAccountTypes: [DecodedEntry<AccountType>],
        effectiveAccountGroups: [DecodedEntry<AccountGroup>],
        effectiveAccounts: [DecodedEntry<Account>],
        effectiveCategories: [DecodedEntry<Category>],
        effectiveTags: [DecodedEntry<Tag>],
        effectiveCounterparties: [DecodedEntry<Counterparty>],
        effectiveTemplates: [DecodedEntry<TransactionTemplate>],
        effectiveRecurringRules: [DecodedEntry<RecurringRule>],
        effectiveOccurrenceEvents: [DecodedEntry<OccurrenceEventPayload>],
        effectiveBudgetPlans: [DecodedEntry<BudgetPlan>],
        effectiveBudgetPeriods: [DecodedEntry<BudgetPeriod>],
        effectiveSavingsGoals: [DecodedEntry<SavingsGoal>],
        effectiveSavingsAllocations: [DecodedEntry<SavingsAllocation>],
        effectiveImportBatches: [DecodedEntry<ImportBatch>],
        effectiveNotificationRecords: [DecodedEntry<NotificationRecord>],
        effectiveSyncConflicts: [DecodedEntry<SyncConflict>],
        effectiveBackupMetadata: [DecodedEntry<BackupMetadata>],
        _ issues: inout [BackupValidationIssue]
    ) {
        // 账户类型 / 分组 / 标签 / 交易对象 / 模板：仅要求稳定 ID 身份与名称非空。
        for entry in effectiveAccountTypes where entry.value.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            addError(&issues, .invalidEntity, "账户类型名称不能为空。", entry.record, entry.index)
        }
        for entry in effectiveAccountGroups where entry.value.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            addError(&issues, .invalidEntity, "账户分组名称不能为空。", entry.record, entry.index)
        }
        for entry in effectiveTags where entry.value.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            addError(&issues, .invalidEntity, "标签名称不能为空。", entry.record, entry.index)
        }
        for entry in effectiveCounterparties where entry.value.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            addError(&issues, .invalidEntity, "交易对象名称不能为空。", entry.record, entry.index)
        }
        for entry in effectiveTemplates where entry.value.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            addError(&issues, .invalidEntity, "交易模板名称不能为空。", entry.record, entry.index)
        }

        // 账户。
        var systemKeys: [String: UUID] = [:]
        for entry in effectiveAccounts {
            let account = entry.value
            let name = account.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty {
                addError(&issues, .invalidEntity, "账户名称不能为空。", entry.record, entry.index)
            }
            if !isValidCurrencyCode(account.currencyCode) {
                addError(&issues, .invalidEntity,
                         "账户“\(name)”的币种代码无效：\(account.currencyCode)（需为受支持的 ISO 4217 大写代码）。",
                         entry.record, entry.index)
            }
            if effective.accountTypes[account.typeID] == nil {
                addError(&issues, .unresolvedReference,
                         "账户“\(name)”引用的账户类型 \(account.typeID.uuidString) 不存在。",
                         entry.record, entry.index)
            }
            if let groupID = account.groupID, effective.accountGroups[groupID] == nil {
                addError(&issues, .unresolvedReference,
                         "账户“\(name)”引用的账户分组 \(groupID.uuidString) 不存在。",
                         entry.record, entry.index)
            }
            if let limit = account.creditLimitMinor, limit < 0 {
                addError(&issues, .invalidEntity, "账户“\(name)”的信用额度不能为负数。", entry.record, entry.index)
            }
            if let day = account.statementDay, !(1...31).contains(day) {
                addError(&issues, .invalidEntity, "账户“\(name)”的账单日必须在 1...31（当前 \(day)）。", entry.record, entry.index)
            }
            if let day = account.repaymentDay, !(1...31).contains(day) {
                addError(&issues, .invalidEntity, "账户“\(name)”的还款日必须在 1...31（当前 \(day)）。", entry.record, entry.index)
            }
            if let kind = account.systemKind {
                let expected = DeterministicID.systemAccountID(kind: kind, currencyCode: account.currencyCode.uppercased())
                if account.id != expected {
                    addError(&issues, .invalidEntity,
                             "系统分账账户“\(name)”的 ID 必须由 DeterministicID.systemAccountID 派生（期望 \(expected.uuidString)）。",
                             entry.record, entry.index)
                }
                let key = "\(kind.rawValue)|\(account.currencyCode.uppercased())"
                if let existing = systemKeys[key] {
                    addError(&issues, .invalidEntity,
                             "系统分账账户按 (类型, 币种) 唯一，但 \(key) 出现多个有效账户（\(existing.uuidString) 与 \(account.id.uuidString)）。",
                             entry.record, entry.index)
                } else {
                    systemKeys[key] = account.id
                }
            }
        }

        // 分类：名称、两级上限、方向一致、父分类存在。
        for entry in effectiveCategories {
            let category = entry.value
            if category.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                addError(&issues, .invalidEntity, "分类名称不能为空。", entry.record, entry.index)
            }
            guard let parentID = category.parentID else { continue }
            if parentID == category.id {
                addError(&issues, .invalidEntity, "分类“\(category.name)”的父分类不能是自身。", entry.record, entry.index)
            } else if let parent = effective.categories[parentID]?.value {
                if parent.parentID != nil {
                    addError(&issues, .invalidEntity,
                             "分类最多两级：分类“\(category.name)”的父分类“\(parent.name)”自身还有父分类。",
                             entry.record, entry.index)
                }
                if parent.direction != category.direction {
                    addError(&issues, .invalidEntity,
                             "父子分类方向必须一致：“\(category.name)”为 \(category.direction.rawValue)，父分类“\(parent.name)”为 \(parent.direction.rawValue)。",
                             entry.record, entry.index)
                }
            } else {
                addError(&issues, .unresolvedReference,
                         "分类“\(category.name)”引用的父分类 \(parentID.uuidString) 不存在。",
                         entry.record, entry.index)
            }
        }

        // 周期规则：间隔、时区、结束边界。
        for entry in effectiveRecurringRules {
            let rule = entry.value
            if rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                addError(&issues, .invalidEntity, "周期规则名称不能为空。", entry.record, entry.index)
            }
            if rule.interval < 1 {
                addError(&issues, .invalidEntity, "周期规则“\(rule.name)”的间隔必须 ≥ 1（当前 \(rule.interval)）。", entry.record, entry.index)
            }
            if TimeZone(identifier: rule.timeZoneID) == nil {
                addError(&issues, .invalidEntity, "周期规则“\(rule.name)”的时区无法识别：\(rule.timeZoneID)。", entry.record, entry.index)
            }
            if let endDate = rule.endDate, endDate < rule.anchorDate {
                addError(&issues, .invalidEntity, "周期规则“\(rule.name)”的结束日期不能早于锚点日期。", entry.record, entry.index)
            }
        }

        // 周期实例事件：occurrenceKey 非空；引用规则缺失仅警告（删除规则保留历史事件）。
        for entry in effectiveOccurrenceEvents {
            let event = entry.value
            if event.occurrenceKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                addError(&issues, .invalidEntity, "周期实例事件缺少 occurrenceKey。", entry.record, entry.index)
            }
            if effective.recurringRules[event.ruleID] == nil {
                addWarning(&issues, .unresolvedReference,
                           "周期实例事件引用的规则 \(event.ruleID.uuidString) 不在当前有效记录中（规则可能已删除，历史事件仍保留）。",
                           entry.record, entry.index)
            }
        }

        // 预算计划。
        for entry in effectiveBudgetPlans {
            let plan = entry.value
            if plan.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                addError(&issues, .invalidBudget, "预算计划名称不能为空。", entry.record, entry.index)
            }
            if !isValidCurrencyCode(plan.currencyCode) {
                addError(&issues, .invalidBudget, "预算计划“\(plan.name)”的币种无效：\(plan.currencyCode)。", entry.record, entry.index)
            }
            if plan.baseMinor <= 0 {
                addError(&issues, .invalidBudget, "预算计划“\(plan.name)”的基础金额必须大于 0。", entry.record, entry.index)
            }
            if plan.periodKind == .custom && plan.endAt == nil {
                addError(&issues, .invalidBudget, "自定义周期预算“\(plan.name)”必须提供结束时间。", entry.record, entry.index)
            }
            if let endAt = plan.endAt, endAt <= plan.startAt {
                addError(&issues, .invalidBudget, "预算计划“\(plan.name)”的结束时间必须晚于开始时间。", entry.record, entry.index)
            }
            if let categoryID = plan.categoryID, effective.categories[categoryID] == nil {
                addError(&issues, .unresolvedReference,
                         "预算计划“\(plan.name)”引用的分类 \(categoryID.uuidString) 不存在。",
                         entry.record, entry.index)
            }
            if plan.thresholdBasisPoints.contains(where: { $0 < 0 }) {
                addError(&issues, .invalidBudget, "预算计划“\(plan.name)”的阈值不能为负数。", entry.record, entry.index)
            }
        }

        // 预算周期。
        for entry in effectiveBudgetPeriods {
            let period = entry.value
            if period.endAt <= period.startAt {
                addError(&issues, .invalidBudget, "预算周期的结束时间必须晚于开始时间。", entry.record, entry.index)
            }
            if period.baseMinorSnapshot < 0 {
                addError(&issues, .invalidBudget, "预算周期的基础金额快照不能为负数。", entry.record, entry.index)
            }
            if effective.budgetPlans[period.planID] == nil {
                addError(&issues, .unresolvedReference,
                         "预算周期引用的预算计划 \(period.planID.uuidString) 不存在。",
                         entry.record, entry.index)
            }
            if period.id != BudgetPeriodKey.uuid(planID: period.planID, startAt: period.startAt) {
                addWarning(&issues, .invalidBudget,
                           "预算周期 ID 与 planID+startAt 的确定性派生值不一致；跨设备重放可能产生重复周期。",
                           entry.record, entry.index)
            }
        }

        // 储蓄目标。
        for entry in effectiveSavingsGoals {
            let goal = entry.value
            if goal.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                addError(&issues, .invalidSavings, "储蓄目标名称不能为空。", entry.record, entry.index)
            }
            if !isValidCurrencyCode(goal.currencyCode) {
                addError(&issues, .invalidSavings, "储蓄目标“\(goal.name)”的币种无效：\(goal.currencyCode)。", entry.record, entry.index)
            }
            if goal.targetMinor <= 0 {
                addError(&issues, .invalidSavings, "储蓄目标“\(goal.name)”的目标金额必须大于 0。", entry.record, entry.index)
            }
        }

        // 储蓄分配：目标/账户存在、同币种、仅资产账户且非系统账户。
        for entry in effectiveSavingsAllocations {
            let allocation = entry.value
            if allocation.signedAmountMinor == 0 {
                addError(&issues, .invalidSavings, "储蓄分配的金额不能为 0（正数分配、负数释放）。", entry.record, entry.index)
            }
            let goal = effective.savingsGoals[allocation.goalID]?.value
            let account = effective.accounts[allocation.accountID]?.value
            if goal == nil {
                addError(&issues, .unresolvedReference,
                         "储蓄分配引用的储蓄目标 \(allocation.goalID.uuidString) 不存在。",
                         entry.record, entry.index)
            }
            if account == nil {
                addError(&issues, .unresolvedReference,
                         "储蓄分配引用的账户 \(allocation.accountID.uuidString) 不存在。",
                         entry.record, entry.index)
            }
            if let goal, let account {
                if goal.currencyCode.uppercased() != account.currencyCode.uppercased() {
                    addError(&issues, .invalidSavings,
                             "储蓄分配必须同币种：目标为 \(goal.currencyCode)，账户为 \(account.currencyCode)。",
                             entry.record, entry.index)
                }
                if account.isSystem {
                    addError(&issues, .invalidSavings, "储蓄分配不能使用系统分账往来账户。", entry.record, entry.index)
                } else if let type = effective.accountTypes[account.typeID]?.value, type.nature != .asset {
                    addError(&issues, .invalidSavings, "储蓄分配只能使用资产性质的账户。", entry.record, entry.index)
                }
            }
        }

        // 导入批次：计数非负、指纹非空。
        for entry in effectiveImportBatches {
            let batch = entry.value
            if batch.fileFingerprint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                addError(&issues, .invalidEntity, "导入批次缺少 fileFingerprint。", entry.record, entry.index)
            }
            let counts = batch.counts
            let values = [counts.totalRows, counts.valid, counts.conflicts, counts.errors, counts.imported, counts.skipped, counts.duplicates]
            if values.contains(where: { $0 < 0 }) {
                addError(&issues, .invalidEntity, "导入批次计数不能为负数。", entry.record, entry.index)
            }
        }

        // 通知记录：dedupKey 非空。
        for entry in effectiveNotificationRecords where entry.value.dedupKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            addError(&issues, .invalidEntity, "通知记录缺少 dedupKey。", entry.record, entry.index)
        }

        // 同步冲突：候选非空；已选版本必须在候选内。
        for entry in effectiveSyncConflicts {
            let conflict = entry.value
            if conflict.revisionIDs.isEmpty {
                addError(&issues, .invalidEntity, "同步冲突缺少候选 revisionIDs。", entry.record, entry.index)
            }
            // 存储层在冲突消失时会记录“确定性胜出的新 revision”作为 selectedRevisionID，它可能不在旧候选
            // revisionIDs 中；这是合法的诊断元数据，因此只提示、不拒绝整个备份。
            if let selected = conflict.selectedRevisionID, !conflict.revisionIDs.contains(selected) {
                addWarning(&issues, .invalidEntity,
                           "同步冲突的 selectedRevisionID（\(selected.uuidString)）不在候选 revisionIDs 内（可能是冲突消失后记录的确定性胜出 revision）；仅提示。",
                           entry.record, entry.index)
            }
        }

        // 设备级备份元数据（可选记录）：基本字段。
        for entry in effectiveBackupMetadata {
            let metadata = entry.value
            if metadata.filename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                addError(&issues, .invalidEntity, "备份元数据缺少 filename。", entry.record, entry.index)
            }
            if metadata.byteCount < 0 {
                addError(&issues, .invalidEntity, "备份元数据的 byteCount 不能为负数。", entry.record, entry.index)
            }
            if metadata.schemaVersion < 1 {
                addError(&issues, .invalidEntity, "备份元数据的 schemaVersion 无效。", entry.record, entry.index)
            }
        }
    }

    // MARK: - 交易额外镜像检查

    private static func validateTransactionExtras(
        transactions: [DecodedEntry<TransactionAggregate>],
        projection: LedgerProjection?,
        _ issues: inout [BackupValidationIssue]
    ) {
        let accountsByID = projection?.accountsByID ?? [:]
        let validIDs = Set(projection?.transactions.map(\.logicalID) ?? [])
        let winnerRevisionIDs = projection?.transactionWinnerRevisionIDs ?? [:]
        let validTransactionsByID = Dictionary(
            (projection?.transactions ?? []).map { ($0.logicalID, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        for entry in transactions {
            let tx = entry.value

            // 稳定 ID 唯一性。
            if Set(tx.postings.map(\.id)).count != tx.postings.count {
                addError(&issues, .invalidPosting, "交易 postings 的 id 重复；稳定 posting ID 必须唯一。", entry.record, entry.index)
            }
            if Set(tx.allocations.map(\.id)).count != tx.allocations.count {
                addError(&issues, .invalidTransaction, "交易 allocations 的 id 重复；稳定 allocation ID 必须唯一。", entry.record, entry.index)
            }
            if Set(tx.tagIDs).count != tx.tagIDs.count {
                addError(&issues, .invalidTransaction, "交易 tagIDs 含重复标签。", entry.record, entry.index)
            }

            // posting 每账户唯一 + role 与账户性质一致（审计器不检查 role）。
            var seenAccounts: Set<UUID> = []
            for posting in tx.postings {
                if !seenAccounts.insert(posting.accountID).inserted {
                    addError(&issues, .invalidPosting,
                             "同一账户在 postings 中出现多次（账户 \(posting.accountID.uuidString)）；必须合并为单条。",
                             entry.record, entry.index)
                }
                guard let account = accountsByID[posting.accountID] else { continue }
                switch posting.role {
                case .account, .fee:
                    if account.isSystem {
                        addError(&issues, .invalidPosting,
                                 "posting 指向系统分账账户 \(posting.accountID.uuidString)，但 role 为 \(posting.role.rawValue)（应为 receivable/payable）。",
                                 entry.record, entry.index)
                    }
                case .receivable:
                    if account.systemKind != .receivable {
                        addError(&issues, .invalidPosting,
                                 "receivable posting 必须指向分账应收系统账户（\(posting.accountID.uuidString) 不是）。",
                                 entry.record, entry.index)
                    }
                case .payable:
                    if account.systemKind != .payable {
                        addError(&issues, .invalidPosting,
                                 "payable posting 必须指向分账应付系统账户（\(posting.accountID.uuidString) 不是）。",
                                 entry.record, entry.index)
                    }
                }
                if posting.role == .fee && tx.kind != .transfer {
                    addError(&issues, .invalidPosting, "只有转账手续费允许 fee role 的 posting。", entry.record, entry.index)
                }
            }

            switch tx.kind {
            case .transfer:
                // 含手续费时只允许一条手续费支出分配（审计器已校验其分类/金额/币种一致性）。
                if let details = tx.transferDetails, details.fee != nil, tx.allocations.count != 1 {
                    addError(&issues, .invalidTransaction,
                             "含手续费的转账必须恰有 1 条手续费支出分配（当前 \(tx.allocations.count) 条）。",
                             entry.record, entry.index)
                }

            case .refund:
                // 退款明细 ↔ 退款分类分配必须一一对应（审计器只核对合计与数量）。
                if let details = tx.refundDetails {
                    let allocationsByOriginal = Dictionary(
                        grouping: tx.allocations,
                        by: { $0.originalAllocationID }
                    )
                    var lineAllocationIDs: Set<UUID> = []
                    for line in details.lines {
                        lineAllocationIDs.insert(line.originalAllocationID)
                        let matches = allocationsByOriginal[line.originalAllocationID] ?? []
                        if matches.count != 1 {
                            addError(&issues, .invalidRefund,
                                     "退款明细（原分配 \(line.originalAllocationID.uuidString)）必须恰对应一条退款分类分配（当前 \(matches.count) 条）。",
                                     entry.record, entry.index)
                        } else if let allocation = matches.first {
                            if allocation.categoryID != line.categoryID {
                                addError(&issues, .invalidRefund,
                                         "退款明细的 categoryID 与其退款分类分配不一致。",
                                         entry.record, entry.index)
                            }
                            if line.amountMinor == Int64.min || allocation.signedAmountMinor != -line.amountMinor {
                                addError(&issues, .invalidRefund,
                                         "退款分类分配金额与退款明细金额不一致。",
                                         entry.record, entry.index)
                            }
                        }
                    }
                    if tx.allocations.count != details.lines.count {
                        addError(&issues, .invalidRefund,
                                 "退款分类分配数量（\(tx.allocations.count)）与退款明细数量（\(details.lines.count)）不一致。",
                                 entry.record, entry.index)
                    }
                    // 有效且胜出的退款：明细分类必须与原交易对应分类分配一致（原分类快照）。
                    if validIDs.contains(tx.logicalID),
                       winnerRevisionIDs[tx.logicalID] == entry.record.revisionID,
                       let original = validTransactionsByID[details.originalTransactionID] {
                        if tx.occurredAt < original.occurredAt {
                            addError(&issues, .invalidRefund,
                                     "退款发生时间不能早于原交易时间。",
                                     entry.record, entry.index)
                        }
                        var originalAllocations: [UUID: Allocation] = [:]
                        for allocation in original.allocations where originalAllocations[allocation.id] == nil {
                            originalAllocations[allocation.id] = allocation
                        }
                        for line in details.lines {
                            if let originalAllocation = originalAllocations[line.originalAllocationID],
                               originalAllocation.categoryID != line.categoryID {
                                addError(&issues, .invalidRefund,
                                         "退款明细的 categoryID 与原交易对应分类分配不一致（退款必须保持原分类快照）。",
                                         entry.record, entry.index)
                            }
                        }
                    }
                }

            case .sharedSettlement:
                if let details = tx.settlementDetails, tx.counterpartyID != details.counterpartyID {
                    addError(&issues, .invalidSettlement,
                             "结算交易的 counterpartyID 与结算详情不一致（应为 \(details.counterpartyID.uuidString)）。",
                             entry.record, entry.index)
                }

            default:
                break
            }
        }
    }

    // MARK: - 预览

    private static func makePreview(
        envelope: BackupEnvelope,
        issues: [BackupValidationIssue],
        unknownEntityTypes: Set<String>,
        unknownRecordCount: Int,
        projection: LedgerProjection?
    ) -> BackupPreview {
        var recordCounts: [String: Int] = [:]
        var liveCounts: [String: Int] = [:]
        var tombstoneCounts: [String: Int] = [:]
        for record in envelope.records {
            recordCounts[record.entityTypeRaw, default: 0] += 1
            if record.deletedAt != nil {
                tombstoneCounts[record.entityTypeRaw, default: 0] += 1
            } else {
                liveCounts[record.entityTypeRaw, default: 0] += 1
            }
        }

        var effective: [String: Int] = [:]
        if let projection {
            effective[LedgerEntityType.accountType.rawValue] = projection.accountTypes.count
            effective[LedgerEntityType.accountGroup.rawValue] = projection.accountGroups.count
            effective[LedgerEntityType.account.rawValue] = projection.accounts.count
            effective[LedgerEntityType.category.rawValue] = projection.categories.count
            effective[LedgerEntityType.tag.rawValue] = projection.tags.count
            effective[LedgerEntityType.counterparty.rawValue] = projection.counterparties.count
            effective[LedgerEntityType.transaction.rawValue] = projection.transactions.count
            effective[LedgerEntityType.template.rawValue] = projection.templates.count
            effective[LedgerEntityType.recurringRule.rawValue] = projection.recurringRules.count
            effective[LedgerEntityType.occurrenceEvent.rawValue] = projection.occurrenceEvents.count
            effective[LedgerEntityType.budgetPlan.rawValue] = projection.budgetPlans.count
            effective[LedgerEntityType.budgetPeriod.rawValue] = projection.budgetPeriods.count
            effective[LedgerEntityType.savingsGoal.rawValue] = projection.savingsGoals.count
            effective[LedgerEntityType.savingsAllocation.rawValue] = projection.savingsAllocations.count
            effective[LedgerEntityType.importBatch.rawValue] = projection.importBatches.count
            effective[LedgerEntityType.notificationRecord.rawValue] = projection.notificationRecords.count
            effective[LedgerEntityType.syncConflict.rawValue] = projection.syncConflicts.count
        }

        let errorCount = issues.filter { $0.severity == .error }.count
        let warningCount = issues.filter { $0.severity == .warning }.count
        return BackupPreview(
            datasetID: envelope.datasetID,
            generation: envelope.generation,
            parentGeneration: envelope.dataset.parentGeneration,
            createdAt: envelope.createdAt,
            appVersion: envelope.appVersion,
            schemaVersion: envelope.schemaVersion,
            settings: envelope.settings,
            totalRecordCount: envelope.records.count,
            liveRecordCount: liveCounts.values.reduce(0, +),
            tombstoneRecordCount: tombstoneCounts.values.reduce(0, +),
            recordCountsByEntityType: recordCounts,
            liveRecordCountsByEntityType: liveCounts,
            tombstoneCountsByEntityType: tombstoneCounts,
            effectiveEntityCounts: effective,
            effectiveRecordCount: effective.values.reduce(0, +),
            effectiveTransactionCount: projection?.transactions.count ?? 0,
            invalidTransactionCount: projection?.invalidTransactionIDs.count ?? 0,
            pendingRevisionCount: projection?.pendingRevisions.count ?? 0,
            conflictCount: projection?.conflicts.count ?? 0,
            unknownEntityTypes: unknownEntityTypes.sorted(),
            unknownRecordCount: unknownRecordCount,
            hasUnknownEntityTypes: !unknownEntityTypes.isEmpty,
            hasCorruption: errorCount > 0,
            errorCount: errorCount,
            warningCount: warningCount
        )
    }

    // MARK: - Issue helpers

    private static func addError(
        _ issues: inout [BackupValidationIssue],
        _ code: BackupValidationCode,
        _ message: String,
        _ record: BackupStoredRecord? = nil,
        _ index: Int? = nil,
        logicalID: UUID? = nil,
        entityType: String? = nil
    ) {
        issues.append(BackupValidationIssue(
            code: code,
            severity: .error,
            message: message,
            recordID: record?.recordID,
            logicalID: logicalID ?? record?.logicalID,
            entityType: entityType ?? record?.entityTypeRaw,
            recordIndex: index
        ))
    }

    private static func addWarning(
        _ issues: inout [BackupValidationIssue],
        _ code: BackupValidationCode,
        _ message: String,
        _ record: BackupStoredRecord? = nil,
        _ index: Int? = nil,
        logicalID: UUID? = nil,
        entityType: String? = nil
    ) {
        issues.append(BackupValidationIssue(
            code: code,
            severity: .warning,
            message: message,
            recordID: record?.recordID,
            logicalID: logicalID ?? record?.logicalID,
            entityType: entityType ?? record?.entityTypeRaw,
            recordIndex: index
        ))
    }
}
