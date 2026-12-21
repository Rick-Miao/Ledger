import Foundation

// MARK: - 备份格式常量

/// 完整 JSON 备份的封套格式标识、当前 schema 版本与摘要算法。
///
/// 版本策略：
/// - `schemaVersion == currentSchemaVersion` 为当前可读格式；
/// - `schemaVersion > currentSchemaVersion` 必须拒绝（前向版本，不尝试解析、不修改任何数据）；
/// - 更早版本当前仅支持 1（`minimumSupportedSchemaVersion`）；未来如需迁移，应在
///   `BackupCodec.decode` 的版本门禁处接入迁移器，而不是放宽字段校验。
public enum BackupFormat {
    /// 封套 `format` 字段的固定标识；与筛选账单导出、CSV 等其它 JSON 区分。
    public static let identifier = "ledger.backup"
    public static let currentSchemaVersion = 1
    public static let minimumSupportedSchemaVersion = 1
    /// 摘要算法字段的固定值（大小写敏感）。
    public static let checksumAlgorithm = "SHA-256"
    /// SHA-256 十六进制摘要长度（小写）。
    public static let checksumHexLength = 64
}

// MARK: - 校验问题

public enum BackupValidationSeverity: String, Codable, Sendable {
    case error
    case warning
}

/// 备份校验问题的稳定分类，UI/测试可按 code 分流，不依赖中文文案。
public enum BackupValidationCode: String, Codable, Sendable {
    // 封套
    case invalidEnvelope
    case invalidFormat
    case unsupportedSchemaVersion
    case unsupportedChecksumAlgorithm
    case invalidChecksum
    case checksumMismatch
    case invalidDataset
    case invalidSettings
    // 记录通用
    case unknownEntityType
    case reservedEntityType
    case unsupportedPayloadVersion
    case invalidPayload
    case identityMismatch
    case duplicateRecordID
    case duplicateRevisionID
    case invalidRevisionChain
    case missingParentRevision
    // 领域实体
    case invalidEntity
    case invalidTransaction
    case invalidPosting
    case invalidRefund
    case invalidSettlement
    case invalidBudget
    case invalidSavings
    // 引用
    case unresolvedReference
    // 恢复
    case invalidRestoreTarget
}

/// 一条校验问题。`error` 级问题会让 `decodeAndVerify` 拒绝整个备份；`warning` 级仅提示，
/// 例如缺少父 revision（按架构该分支保持待解析，不参与投影）或仅记录了一半数据集血缘。
public struct BackupValidationIssue: Codable, Equatable, Hashable, Sendable, LocalizedError {
    public var code: BackupValidationCode
    public var severity: BackupValidationSeverity
    public var message: String
    /// 出问题的物理记录（若可定位）。
    public var recordID: UUID?
    /// 出问题的逻辑对象。
    public var logicalID: UUID?
    /// 实体类型 raw value（含未知类型原样字符串）。
    public var entityType: String?
    /// 该记录在 `records` 数组中的 0 基下标（若可定位）。
    public var recordIndex: Int?

    public init(
        code: BackupValidationCode,
        severity: BackupValidationSeverity = .error,
        message: String,
        recordID: UUID? = nil,
        logicalID: UUID? = nil,
        entityType: String? = nil,
        recordIndex: Int? = nil
    ) {
        self.code = code
        self.severity = severity
        self.message = message
        self.recordID = recordID
        self.logicalID = logicalID
        self.entityType = entityType
        self.recordIndex = recordIndex
    }

    public var isError: Bool { severity == .error }

    public var errorDescription: String? { message }
}

// MARK: - 错误

/// 备份读取/校验/恢复计划生成的错误；所有 `errorDescription` 均为面向用户的中文提示。
/// 解码错误不会修改调用方数据，也不会返回“部分成功”的备份。
public enum BackupError: Error, LocalizedError, Equatable, Sendable {
    case emptyData
    case invalidJSON(detail: String)
    case notBackupObject
    case missingField(String)
    case malformedField(path: String, detail: String)
    case unsupportedFormat(found: String)
    case unsupportedSchemaVersion(found: Int, supported: Int)
    case unsupportedLegacySchemaVersion(found: Int, supported: Int)
    case invalidSchemaVersion(Int)
    case unexpectedField(String)
    case unsupportedChecksumAlgorithm(String)
    case invalidChecksum(detail: String)
    case checksumMismatch(stored: String, computed: String)
    case validationFailed([BackupValidationIssue])
    case invalidRecordPayload(recordID: UUID, detail: String)
    case unknownEntityType(String)
    case invalidRestoreTarget(String)
    case missingDataset
    case encodingFailed(detail: String)

    public var errorDescription: String? {
        switch self {
        case .emptyData:
            return "备份文件为空，无法读取。"
        case .invalidJSON(let detail):
            return "备份文件不是有效的 JSON，可能已损坏或被截断：\(detail)"
        case .notBackupObject:
            return "备份文件的顶层必须是 JSON 对象。"
        case .missingField(let name):
            return "备份封套缺少必要字段：\(name)。"
        case .malformedField(let path, let detail):
            return "备份封套字段格式错误：\(path)（\(detail)）。"
        case .unsupportedFormat(let found):
            return "无法识别的备份格式：\(found)；仅支持 \(BackupFormat.identifier)。"
        case .unsupportedSchemaVersion(let found, let supported):
            return "备份格式版本 \(found) 高于当前支持的版本 \(supported)，请升级 App 后再恢复；当前数据未做任何修改。"
        case .unsupportedLegacySchemaVersion(let found, let supported):
            return "备份格式版本 \(found) 过旧，当前版本 \(supported) 暂不支持自动迁移；当前数据未做任何修改。"
        case .invalidSchemaVersion(let version):
            return "备份格式版本号无效：\(version)。"
        case .unexpectedField(let field):
            return "备份包含当前版本不认识的字段：\(field)；为避免静默丢弃数据已拒绝读取。"
        case .unsupportedChecksumAlgorithm(let algorithm):
            return "不支持的备份完整性摘要算法：\(algorithm)；仅支持 \(BackupFormat.checksumAlgorithm)。"
        case .invalidChecksum(let detail):
            return "备份完整性摘要无效：\(detail)"
        case .checksumMismatch(let stored, let computed):
            return "备份完整性校验失败：SHA-256 摘要不一致，文件可能已损坏或被修改（文件内 \(stored)，实际计算 \(computed)）；当前数据未做任何修改。"
        case .validationFailed(let issues):
            let errors = issues.filter { $0.severity == .error }
            let shown = errors.prefix(3).map(\.message).joined(separator: "；")
            let suffix = errors.count > 3 ? "；等共 \(errors.count) 项" : ""
            return "备份内容校验未通过：\(shown)\(suffix)"
        case .invalidRecordPayload(let recordID, let detail):
            return "记录 \(recordID.uuidString) 的 payloadData 不是合法的 UTF-8 文本：\(detail)"
        case .unknownEntityType(let raw):
            return "备份包含未知实体类型：\(raw)"
        case .invalidRestoreTarget(let detail):
            return "恢复目标参数无效：\(detail)。"
        case .missingDataset:
            return "记录集合中没有活动数据集（dataset 记录），无法生成完整备份。"
        case .encodingFailed(let detail):
            return "无法生成备份数据：\(detail)"
        }
    }
}

// MARK: - 数据集元信息（封套顶层）

/// 封套顶层 `dataset` 对象：描述备份所属数据集，不含 id/generation（它们在封套顶层）。
public struct BackupDatasetInfo: Codable, Equatable, Hashable, Sendable {
    public var status: DatasetStatus
    public var createdAt: Date
    public var parentGeneration: Int64?
    public var parentDatasetID: UUID?

    public init(
        status: DatasetStatus = .active,
        createdAt: Date = Date(),
        parentGeneration: Int64? = nil,
        parentDatasetID: UUID? = nil
    ) {
        self.status = status
        self.createdAt = createdAt
        self.parentGeneration = parentGeneration
        self.parentDatasetID = parentDatasetID
    }

    public init(dataset: LedgerDataset) {
        self.status = dataset.status
        self.createdAt = dataset.createdAt
        self.parentGeneration = dataset.parentGeneration
        self.parentDatasetID = dataset.parentDatasetID
    }
}

// MARK: - 备份记录（wire DTO）

/// 备份文件中的单条记录（`StoredRecord` 的 JSON 友好表示）。
///
/// 与 `StoredRecord` 的唯一差异：`payloadData` 以 **UTF-8 JSON 文本** 存入字符串，
/// 让完整备份保持可读、可审计；其余字段一一对应。`entityTypeRaw` 在 JSON 中的 key 为
/// `entityType`，raw value 与 `LedgerEntityType` 完全一致；保留 `String` 而非枚举，
/// 这样未知/未来实体类型能被解码、定位并在预览中标记，而不是在 JSONDecoder 处丢失上下文。
///
/// 转换保证：
/// - `init(_ stored:)` 只接受“UTF-8 文本 ↔ Data 字节完全一致”的 payload；不合法则抛错，绝不替换/修复；
/// - `toStoredRecord()` 用 `Data(payloadData.utf8)` 还原出与被备份 `StoredRecord` 字节一致的 payloadData；
/// - 备份读取后使用 `RecordPayloadCodec.decodeString` 按共享约定解码（毫秒日期 + sortedKeys）。
public struct BackupStoredRecord: Codable, Equatable, Hashable, Sendable {
    public var recordID: UUID
    public var logicalID: UUID
    public var entityTypeRaw: String
    public var datasetID: UUID
    public var generation: Int64
    public var revisionID: UUID
    public var parentRevisionID: UUID?
    public var deviceID: String
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public var payloadVersion: Int
    public var payloadData: String

    enum CodingKeys: String, CodingKey {
        case recordID, logicalID, datasetID, generation, revisionID, parentRevisionID, deviceID
        case createdAt, updatedAt, deletedAt, payloadVersion, payloadData
        case entityTypeRaw = "entityType"
    }

    public init(
        recordID: UUID,
        logicalID: UUID,
        entityTypeRaw: String,
        datasetID: UUID,
        generation: Int64,
        revisionID: UUID,
        parentRevisionID: UUID? = nil,
        deviceID: String,
        createdAt: Date,
        updatedAt: Date,
        deletedAt: Date? = nil,
        payloadVersion: Int = 1,
        payloadData: String
    ) {
        self.recordID = recordID
        self.logicalID = logicalID
        self.entityTypeRaw = entityTypeRaw
        self.datasetID = datasetID
        self.generation = generation
        self.revisionID = revisionID
        self.parentRevisionID = parentRevisionID
        self.deviceID = deviceID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.payloadVersion = payloadVersion
        self.payloadData = payloadData
    }

    /// 从共享的 `StoredRecord` 无损转换。payloadData 必须是严格 UTF-8（不合法则抛中文错误）。
    public init(_ stored: StoredRecord) throws {
        guard let text = String(data: stored.payloadData, encoding: .utf8),
              Data(text.utf8) == stored.payloadData else {
            throw BackupError.invalidRecordPayload(
                recordID: stored.recordID,
                detail: "无法按 UTF-8 无损表示为文本（原始 \(stored.payloadData.count) 字节）"
            )
        }
        self.init(
            recordID: stored.recordID,
            logicalID: stored.logicalID,
            entityTypeRaw: stored.entityType.rawValue,
            datasetID: stored.datasetID,
            generation: stored.generation,
            revisionID: stored.revisionID,
            parentRevisionID: stored.parentRevisionID,
            deviceID: stored.deviceID,
            createdAt: stored.createdAt,
            updatedAt: stored.updatedAt,
            deletedAt: stored.deletedAt,
            payloadVersion: stored.payloadVersion,
            payloadData: text
        )
    }

    /// 还原为存储层 `StoredRecord`。未知实体类型无法映射为 `LedgerEntityType`，抛错。
    public func toStoredRecord() throws -> StoredRecord {
        guard let type = LedgerEntityType(rawValue: entityTypeRaw) else {
            throw BackupError.unknownEntityType(entityTypeRaw)
        }
        return StoredRecord(
            recordID: recordID,
            logicalID: logicalID,
            entityType: type,
            datasetID: datasetID,
            generation: generation,
            revisionID: revisionID,
            parentRevisionID: parentRevisionID,
            deviceID: deviceID,
            createdAt: createdAt,
            updatedAt: updatedAt,
            deletedAt: deletedAt,
            payloadVersion: payloadVersion,
            payloadData: Data(payloadData.utf8)
        )
    }

    /// 已识别的实体类型；未知 raw value 为 nil。
    public var entityType: LedgerEntityType? { LedgerEntityType(rawValue: entityTypeRaw) }

    public var isTombstone: Bool { deletedAt != nil }

    /// 与 `payloadData` 文本字节一致的 Data；可直接交给 `RecordPayloadCodec.decode`。
    public var payloadDataBytes: Data { Data(payloadData.utf8) }
}

extension StoredRecord {
    /// 转为备份 wire DTO。payloadData 非严格 UTF-8 时抛 `BackupError.invalidRecordPayload`。
    public func toBackupStoredRecord() throws -> BackupStoredRecord {
        try BackupStoredRecord(self)
    }
}

// MARK: - 封套

/// 完整备份 JSON 的封套。
///
/// 字段（JSON key）：
/// ```
/// format: "ledger.backup"
/// schemaVersion: 1
/// appVersion: String
/// createdAt: 毫秒时间戳（Int64）
/// datasetID: UUID
/// generation: Int64
/// dataset: { status, createdAt, parentGeneration?, parentDatasetID? }
/// settings: LedgerSettings（报表时区、默认币种、每周起始日、通知偏好等；不含 Keychain/密码/生物识别资料）
/// records: [BackupStoredRecord]（仅业务实体；dataset/settings 在封套顶层，不重复放入 records）
/// algorithm: "SHA-256"
/// checksum: 64 位小写十六进制 SHA-256
/// ```
///
/// `checksum` 覆盖除 `checksum` 自身以外的**全部**封套字段（含 format/schemaVersion/appVersion/
/// createdAt/datasetID/generation/dataset/settings/records/algorithm 以及 records 内每条记录的
/// 所有字段与 payloadData 原文），按规范 JSON（key 升序、无多余空白、不转义斜杠）计算。
/// 摘要只用于完整性校验，**不是**身份鉴权或加密：持有完整备份文件的人可重新计算摘要。
public struct BackupEnvelope: Codable, Equatable, Sendable {
    public var format: String
    public var schemaVersion: Int
    public var appVersion: String
    public var createdAt: Date
    public var datasetID: UUID
    public var generation: Int64
    public var dataset: BackupDatasetInfo
    public var settings: LedgerSettings
    public var records: [BackupStoredRecord]
    public var algorithm: String
    public var checksum: String

    public init(
        format: String = BackupFormat.identifier,
        schemaVersion: Int = BackupFormat.currentSchemaVersion,
        appVersion: String,
        createdAt: Date = Date(),
        datasetID: UUID,
        generation: Int64,
        dataset: BackupDatasetInfo,
        settings: LedgerSettings,
        records: [BackupStoredRecord],
        algorithm: String = BackupFormat.checksumAlgorithm,
        checksum: String = ""
    ) {
        self.format = format
        self.schemaVersion = schemaVersion
        self.appVersion = appVersion
        self.createdAt = createdAt
        self.datasetID = datasetID
        self.generation = generation
        self.dataset = dataset
        self.settings = settings
        self.records = records
        self.algorithm = algorithm
        self.checksum = checksum
    }

    /// 以 `LedgerDataset` 的 id/generation/status/createdAt/parent* 初始化封套。
    public init(
        dataset: LedgerDataset,
        settings: LedgerSettings,
        records: [BackupStoredRecord],
        appVersion: String,
        createdAt: Date = Date(),
        checksum: String = ""
    ) {
        self.init(
            appVersion: appVersion,
            createdAt: createdAt,
            datasetID: dataset.id,
            generation: dataset.generation,
            dataset: BackupDatasetInfo(dataset: dataset),
            settings: settings,
            records: records,
            checksum: checksum
        )
    }

    /// 便捷：直接由存储层 `StoredRecord` 数组生成封套（记录顺序保留）。
    public init(
        dataset: LedgerDataset,
        settings: LedgerSettings,
        storedRecords: [StoredRecord],
        appVersion: String,
        createdAt: Date = Date()
    ) throws {
        let wire = try storedRecords.map { try BackupStoredRecord($0) }
        self.init(dataset: dataset, settings: settings, records: wire, appVersion: appVersion, createdAt: createdAt)
    }

    /// 还原为领域 `LedgerDataset`。
    public var ledgerDataset: LedgerDataset {
        LedgerDataset(
            id: datasetID,
            generation: generation,
            status: dataset.status,
            createdAt: dataset.createdAt,
            parentGeneration: dataset.parentGeneration,
            parentDatasetID: dataset.parentDatasetID
        )
    }

    /// 封套 `records` 的领域别名（全部业务记录，含 tombstone）。
    public var businessRecords: [BackupStoredRecord] { records }
}

// MARK: - 解码后的业务 payload

/// 已通过校验的备份中，各实体类型解码后的 payload（包含历史 revision 与 tombstone 记录）。
/// 数组按 `records` 中出现的顺序排列。
public struct VerifiedBackupPayloads: Equatable, Sendable {
    public var accountTypes: [AccountType] = []
    public var accountGroups: [AccountGroup] = []
    public var accounts: [Account] = []
    public var categories: [Category] = []
    public var tags: [Tag] = []
    public var counterparties: [Counterparty] = []
    /// 全部交易 revision（含历史版本与 tombstone）。
    public var transactions: [TransactionAggregate] = []
    public var templates: [TransactionTemplate] = []
    public var recurringRules: [RecurringRule] = []
    public var occurrenceEvents: [OccurrenceEventPayload] = []
    public var budgetPlans: [BudgetPlan] = []
    public var budgetPeriods: [BudgetPeriod] = []
    public var savingsGoals: [SavingsGoal] = []
    public var savingsAllocations: [SavingsAllocation] = []
    public var importBatches: [ImportBatch] = []
    public var notificationRecords: [NotificationRecord] = []
    public var syncConflicts: [SyncConflict] = []
    public var backupMetadata: [BackupMetadata] = []
    /// 通过完整性审计的有效交易（确定性胜出且未删除），按发生时间倒序、logicalID 升序。
    public var effectiveTransactions: [TransactionAggregate] = []

    public init(
        accountTypes: [AccountType] = [],
        accountGroups: [AccountGroup] = [],
        accounts: [Account] = [],
        categories: [Category] = [],
        tags: [Tag] = [],
        counterparties: [Counterparty] = [],
        transactions: [TransactionAggregate] = [],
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
        backupMetadata: [BackupMetadata] = [],
        effectiveTransactions: [TransactionAggregate] = []
    ) {
        self.accountTypes = accountTypes
        self.accountGroups = accountGroups
        self.accounts = accounts
        self.categories = categories
        self.tags = tags
        self.counterparties = counterparties
        self.transactions = transactions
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
        self.backupMetadata = backupMetadata
        self.effectiveTransactions = effectiveTransactions
    }
}

// MARK: - 恢复预览 / 计数比较

/// 恢复前预览：记录计数（按实体类型、按删除标记）、有效实体计数、未知类型与损坏标记。
///
/// `effectiveEntityCounts` 的语义与 `LedgerProjectionEngine` 一致：
/// - 非交易实体：同一 logicalID 取 `updatedAt` 最新、再按 revisionID 升序的版本，tombstone 不计；
/// - 交易：先按 revision 链（缺失父节点的分支待解析）取确定性胜出叶子，再经
///   `TransactionIntegrityAuditor` 审计，仅合法且未删除的交易计入 `effectiveTransactionCount`；
///   无效交易计入 `invalidTransactionCount`（同时是 error，`hasCorruption == true`）。
public struct BackupPreview: Codable, Equatable, Sendable {
    public var datasetID: UUID
    public var generation: Int64
    public var parentGeneration: Int64?
    public var createdAt: Date
    public var appVersion: String
    public var schemaVersion: Int
    public var settings: LedgerSettings

    /// `records` 总条数（仅业务实体，不含封套顶层的 dataset/settings）。
    public var totalRecordCount: Int
    /// `deletedAt == nil` 的物理记录数。
    public var liveRecordCount: Int
    /// `deletedAt != nil` 的物理记录数（删除标记数）。
    public var tombstoneRecordCount: Int
    /// 全部记录按 `entityType`（raw value）计数。
    public var recordCountsByEntityType: [String: Int]
    /// 未删除记录按实体类型计数。
    public var liveRecordCountsByEntityType: [String: Int]
    /// 删除标记记录按实体类型计数。
    public var tombstoneCountsByEntityType: [String: Int]
    /// 各类实体经确定性投影后的有效数量（含交易仅计通过审计者）。
    public var effectiveEntityCounts: [String: Int]
    /// 各实体类型有效数量之和（不含 backupMetadata 等设备级记录）。
    public var effectiveRecordCount: Int
    /// 通过完整性审计的有效交易数（= `effectiveEntityCounts["transaction"]`）。
    public var effectiveTransactionCount: Int
    /// 确定性胜出但未通过完整性审计的交易数（这些交易不进入余额/统计）。
    public var invalidTransactionCount: Int
    /// 父 revision 缺失/成环等而保持待解析的 revision 数。
    public var pendingRevisionCount: Int
    /// 多叶子交易分支冲突数（保留全部候选，仅确定性版本参与投影）。
    public var conflictCount: Int
    /// 未识别的实体类型 raw value（排序去重）。
    public var unknownEntityTypes: [String]
    /// 未知实体类型的记录条数。
    public var unknownRecordCount: Int
    public var hasUnknownEntityTypes: Bool
    /// 是否存在任何 error 级问题（校验未通过/损坏/摘要不符/未知类型等）。
    public var hasCorruption: Bool
    public var errorCount: Int
    public var warningCount: Int

    public init(
        datasetID: UUID,
        generation: Int64,
        parentGeneration: Int64? = nil,
        createdAt: Date,
        appVersion: String,
        schemaVersion: Int = BackupFormat.currentSchemaVersion,
        settings: LedgerSettings,
        totalRecordCount: Int = 0,
        liveRecordCount: Int = 0,
        tombstoneRecordCount: Int = 0,
        recordCountsByEntityType: [String: Int] = [:],
        liveRecordCountsByEntityType: [String: Int] = [:],
        tombstoneCountsByEntityType: [String: Int] = [:],
        effectiveEntityCounts: [String: Int] = [:],
        effectiveRecordCount: Int = 0,
        effectiveTransactionCount: Int = 0,
        invalidTransactionCount: Int = 0,
        pendingRevisionCount: Int = 0,
        conflictCount: Int = 0,
        unknownEntityTypes: [String] = [],
        unknownRecordCount: Int = 0,
        hasUnknownEntityTypes: Bool = false,
        hasCorruption: Bool = false,
        errorCount: Int = 0,
        warningCount: Int = 0
    ) {
        self.datasetID = datasetID
        self.generation = generation
        self.parentGeneration = parentGeneration
        self.createdAt = createdAt
        self.appVersion = appVersion
        self.schemaVersion = schemaVersion
        self.settings = settings
        self.totalRecordCount = totalRecordCount
        self.liveRecordCount = liveRecordCount
        self.tombstoneRecordCount = tombstoneRecordCount
        self.recordCountsByEntityType = recordCountsByEntityType
        self.liveRecordCountsByEntityType = liveRecordCountsByEntityType
        self.tombstoneCountsByEntityType = tombstoneCountsByEntityType
        self.effectiveEntityCounts = effectiveEntityCounts
        self.effectiveRecordCount = effectiveRecordCount
        self.effectiveTransactionCount = effectiveTransactionCount
        self.invalidTransactionCount = invalidTransactionCount
        self.pendingRevisionCount = pendingRevisionCount
        self.conflictCount = conflictCount
        self.unknownEntityTypes = unknownEntityTypes
        self.unknownRecordCount = unknownRecordCount
        self.hasUnknownEntityTypes = hasUnknownEntityTypes
        self.hasCorruption = hasCorruption
        self.errorCount = errorCount
        self.warningCount = warningCount
    }

    // MARK: 便捷计数（读 effectiveEntityCounts）

    public var transactionRevisionCount: Int { recordCountsByEntityType[LedgerEntityType.transaction.rawValue] ?? 0 }
    public var effectiveAccountCount: Int { effectiveCount(.account) }
    public var effectiveAccountTypeCount: Int { effectiveCount(.accountType) }
    public var effectiveAccountGroupCount: Int { effectiveCount(.accountGroup) }
    public var effectiveCategoryCount: Int { effectiveCount(.category) }
    public var effectiveTagCount: Int { effectiveCount(.tag) }
    public var effectiveCounterpartyCount: Int { effectiveCount(.counterparty) }
    public var effectiveTemplateCount: Int { effectiveCount(.template) }
    public var effectiveRecurringRuleCount: Int { effectiveCount(.recurringRule) }
    public var effectiveOccurrenceEventCount: Int { effectiveCount(.occurrenceEvent) }
    public var effectiveBudgetPlanCount: Int { effectiveCount(.budgetPlan) }
    public var effectiveBudgetPeriodCount: Int { effectiveCount(.budgetPeriod) }
    public var effectiveSavingsGoalCount: Int { effectiveCount(.savingsGoal) }
    public var effectiveSavingsAllocationCount: Int { effectiveCount(.savingsAllocation) }
    public var effectiveImportBatchCount: Int { effectiveCount(.importBatch) }
    public var effectiveNotificationRecordCount: Int { effectiveCount(.notificationRecord) }
    public var effectiveSyncConflictCount: Int { effectiveCount(.syncConflict) }

    /// 业务记录为空（只有封套 dataset/settings，没有 records）。
    public var isEmpty: Bool { totalRecordCount == 0 }

    /// 有记录但没有产生任何有效实体（例如全部为 tombstone）。
    public var hasNoEffectiveRecords: Bool { totalRecordCount > 0 && effectiveRecordCount == 0 }

    /// 供“当前 vs 备份”比较使用的计数快照。
    public var countSnapshot: BackupCountSnapshot {
        BackupCountSnapshot(
            effectiveTransactionCount: effectiveTransactionCount,
            effectiveAccountCount: effectiveAccountCount,
            effectiveBudgetPlanCount: effectiveBudgetPlanCount,
            effectiveSavingsGoalCount: effectiveSavingsGoalCount,
            effectiveRecordCount: effectiveRecordCount,
            totalRecordCount: totalRecordCount,
            tombstoneRecordCount: tombstoneRecordCount
        )
    }

    private func effectiveCount(_ type: LedgerEntityType) -> Int {
        effectiveEntityCounts[type.rawValue] ?? 0
    }
}

/// 当前账本或备份的计数快照。当前侧计数由调用方注入（来自活动投影），备份侧由 `BackupPreview` 生成。
public struct BackupCountSnapshot: Codable, Equatable, Hashable, Sendable {
    public var effectiveTransactionCount: Int
    public var effectiveAccountCount: Int
    public var effectiveBudgetPlanCount: Int
    public var effectiveSavingsGoalCount: Int
    public var effectiveRecordCount: Int
    public var totalRecordCount: Int
    public var tombstoneRecordCount: Int

    public init(
        effectiveTransactionCount: Int = 0,
        effectiveAccountCount: Int = 0,
        effectiveBudgetPlanCount: Int = 0,
        effectiveSavingsGoalCount: Int = 0,
        effectiveRecordCount: Int = 0,
        totalRecordCount: Int = 0,
        tombstoneRecordCount: Int = 0
    ) {
        self.effectiveTransactionCount = effectiveTransactionCount
        self.effectiveAccountCount = effectiveAccountCount
        self.effectiveBudgetPlanCount = effectiveBudgetPlanCount
        self.effectiveSavingsGoalCount = effectiveSavingsGoalCount
        self.effectiveRecordCount = effectiveRecordCount
        self.totalRecordCount = totalRecordCount
        self.tombstoneRecordCount = tombstoneRecordCount
    }

    /// 从一份投影的计数构造当前侧快照（不依赖备份模块）。
    public init(
        effectiveTransactionCount: Int,
        effectiveAccountCount: Int,
        effectiveBudgetPlanCount: Int,
        effectiveSavingsGoalCount: Int,
        effectiveCategoryCount: Int = 0,
        effectiveTagCount: Int = 0,
        effectiveCounterpartyCount: Int = 0,
        effectiveRecurringRuleCount: Int = 0,
        effectiveTemplateCount: Int = 0,
        effectiveImportBatchCount: Int = 0
    ) {
        let other = effectiveCategoryCount + effectiveTagCount + effectiveCounterpartyCount
            + effectiveRecurringRuleCount + effectiveTemplateCount + effectiveImportBatchCount
        let recordCount = effectiveTransactionCount + effectiveAccountCount + effectiveBudgetPlanCount
            + effectiveSavingsGoalCount + other
        self.init(
            effectiveTransactionCount: effectiveTransactionCount,
            effectiveAccountCount: effectiveAccountCount,
            effectiveBudgetPlanCount: effectiveBudgetPlanCount,
            effectiveSavingsGoalCount: effectiveSavingsGoalCount,
            effectiveRecordCount: recordCount,
            totalRecordCount: recordCount,
            tombstoneRecordCount: 0
        )
    }

    /// 从 lead 的 `LedgerProjection` 直接生成“当前侧”计数快照（有效实体口径与 `BackupPreview` 一致）。
    ///
    /// `totalRecordCount` / `tombstoneRecordCount` 是物理记录统计，投影不保留，因此由调用方注入；
    /// 未提供时 `totalRecordCount` 退化为有效记录数、tombstone 为 0（仅影响 `recordDelta` 展示）。
    public init(
        projection: LedgerProjection,
        totalRecordCount: Int? = nil,
        tombstoneRecordCount: Int? = nil
    ) {
        let counts: [Int] = [
            projection.transactions.count,
            projection.accountTypes.count,
            projection.accountGroups.count,
            projection.accounts.count,
            projection.categories.count,
            projection.tags.count,
            projection.counterparties.count,
            projection.templates.count,
            projection.recurringRules.count,
            projection.occurrenceEvents.count,
            projection.budgetPlans.count,
            projection.budgetPeriods.count,
            projection.savingsGoals.count,
            projection.savingsAllocations.count,
            projection.importBatches.count,
            projection.notificationRecords.count,
            projection.syncConflicts.count
        ]
        let effective = counts.reduce(0, +)
        self.init(
            effectiveTransactionCount: projection.transactions.count,
            effectiveAccountCount: projection.accounts.count,
            effectiveBudgetPlanCount: projection.budgetPlans.count,
            effectiveSavingsGoalCount: projection.savingsGoals.count,
            effectiveRecordCount: effective,
            totalRecordCount: totalRecordCount ?? effective,
            tombstoneRecordCount: tombstoneRecordCount ?? 0
        )
    }
}

/// 恢复前的“当前 vs 备份”对比。仅做展示与二次确认所需计数，不读取或修改存储。
public struct BackupRestoreComparison: Codable, Equatable, Hashable, Sendable {
    public var backup: BackupCountSnapshot
    public var current: BackupCountSnapshot

    public init(backup: BackupCountSnapshot, current: BackupCountSnapshot) {
        self.backup = backup
        self.current = current
    }

    public var transactionDelta: Int { backup.effectiveTransactionCount - current.effectiveTransactionCount }
    public var accountDelta: Int { backup.effectiveAccountCount - current.effectiveAccountCount }
    public var budgetPlanDelta: Int { backup.effectiveBudgetPlanCount - current.effectiveBudgetPlanCount }
    public var savingsGoalDelta: Int { backup.effectiveSavingsGoalCount - current.effectiveSavingsGoalCount }
    public var recordDelta: Int { backup.effectiveRecordCount - current.effectiveRecordCount }
    public var totalRecordDelta: Int { backup.totalRecordCount - current.totalRecordCount }
    public var tombstoneDelta: Int { backup.tombstoneRecordCount - current.tombstoneRecordCount }

    /// 备份没有任何业务记录（dataset/settings 仍存在）。
    public var isBackupEmpty: Bool { backup.totalRecordCount == 0 }
    /// 备份有记录但均为删除标记/不可用，恢复后有效记录为 0。
    public var backupHasNoEffectiveRecords: Bool { backup.totalRecordCount > 0 && backup.effectiveRecordCount == 0 }

    /// 中文对比摘要，用于二次确认文案；不包含金额/备注等敏感内容。
    public var summary: String {
        let backupText = "备份：有效交易 \(backup.effectiveTransactionCount) 笔、账户 \(backup.effectiveAccountCount) 个、预算 \(backup.effectiveBudgetPlanCount) 个、储蓄目标 \(backup.effectiveSavingsGoalCount) 个、删除标记 \(backup.tombstoneRecordCount) 条"
        let currentText = "当前：有效交易 \(current.effectiveTransactionCount) 笔、账户 \(current.effectiveAccountCount) 个、预算 \(current.effectiveBudgetPlanCount) 个、储蓄目标 \(current.effectiveSavingsGoalCount) 个、删除标记 \(current.tombstoneRecordCount) 条"
        if isBackupEmpty {
            return "\(backupText)；\(currentText)。备份为空：恢复后将得到空账本（仅保留设置与新数据集）。"
        }
        return "\(backupText)；\(currentText)。恢复将整批替换当前账本（交易 \(signed(transactionDelta))、账户 \(signed(accountDelta))、预算 \(signed(budgetPlanDelta))、目标 \(signed(savingsGoalDelta))）。"
    }

    private func signed(_ value: Int) -> String {
        value > 0 ? "+\(value)" : "\(value)"
    }
}

// MARK: - 校验报告 / 检查结果 / 已校验备份

public struct BackupValidationReport: Equatable, Sendable {
    public var issues: [BackupValidationIssue]
    public var preview: BackupPreview
    public var payloads: VerifiedBackupPayloads

    public init(issues: [BackupValidationIssue], preview: BackupPreview, payloads: VerifiedBackupPayloads) {
        self.issues = issues
        self.preview = preview
        self.payloads = payloads
    }

    public var errors: [BackupValidationIssue] { issues.filter { $0.severity == .error } }
    public var warnings: [BackupValidationIssue] { issues.filter { $0.severity == .warning } }
    /// 无 error 即通过（warning 允许）。
    public var isValid: Bool { !issues.contains { $0.severity == .error } }
}

/// `BackupCodec.inspect` 的非抛错结果：即使摘要不符或 JSON 损坏也能拿到中文问题与（若结构可读）预览。
public struct BackupInspection: Equatable, Sendable {
    /// JSON 结构可解析时尽力生成的预览；顶层 JSON 损坏/版本前向/格式未知时为 nil。
    public var preview: BackupPreview?
    public var issues: [BackupValidationIssue]

    public init(preview: BackupPreview?, issues: [BackupValidationIssue]) {
        self.preview = preview
        self.issues = issues
    }

    public var errors: [BackupValidationIssue] { issues.filter { $0.severity == .error } }
    public var warnings: [BackupValidationIssue] { issues.filter { $0.severity == .warning } }
    public var isValid: Bool { !issues.contains { $0.severity == .error } }
    public var errorCount: Int { errors.count }
    public var warningCount: Int { warnings.count }
    public var hasCorruption: Bool { preview?.hasCorruption ?? true }
    public var unknownEntityTypes: [String] { preview?.unknownEntityTypes ?? [] }
}

/// 通过全部校验（checksum + 记录/领域/引用）的备份。只能由 `BackupCodec.decodeAndVerify` 等可信入口构造。
public struct VerifiedBackup: Equatable, Sendable {
    public let envelope: BackupEnvelope
    public let dataset: LedgerDataset
    public let settings: LedgerSettings
    /// 已转换为存储层 `StoredRecord` 的全部业务记录（含历史 revision 与 tombstone）。
    public let storedRecords: [StoredRecord]
    public let payloads: VerifiedBackupPayloads
    public let preview: BackupPreview
    /// 仅 warning 级问题（error 为空的备份才会成为 VerifiedBackup）。
    public let warnings: [BackupValidationIssue]

    public init(
        envelope: BackupEnvelope,
        dataset: LedgerDataset,
        settings: LedgerSettings,
        storedRecords: [StoredRecord],
        payloads: VerifiedBackupPayloads,
        preview: BackupPreview,
        warnings: [BackupValidationIssue]
    ) {
        self.envelope = envelope
        self.dataset = dataset
        self.settings = settings
        self.storedRecords = storedRecords
        self.payloads = payloads
        self.preview = preview
        self.warnings = warnings
    }

    public var checksum: String { envelope.checksum }
    public var algorithm: String { envelope.algorithm }
    public var datasetID: UUID { envelope.datasetID }
    public var generation: Int64 { envelope.generation }
    public var createdAt: Date { envelope.createdAt }
    public var appVersion: String { envelope.appVersion }
    /// 备份 wire 记录（含 payload 文本）。
    public var records: [BackupStoredRecord] { envelope.records }
    public var businessRecords: [BackupStoredRecord] { envelope.records }
    public var storedRecordCount: Int { storedRecords.count }
    public var effectiveTransactions: [TransactionAggregate] { payloads.effectiveTransactions }

    /// “当前 vs 备份”计数对比。
    public func comparison(withCurrent current: BackupCountSnapshot) -> BackupRestoreComparison {
        BackupRestoreComparison(backup: preview.countSnapshot, current: current)
    }

    /// 生成恢复计划（纯函数，不触碰 SwiftData/SwiftData 存储或 CloudKit）。
    public func makeRestorePlan(_ target: BackupRestoreTarget) throws -> RestorePlan {
        try BackupRestorePlanner.makeRestorePlan(from: self, target: target)
    }

    public func makeRestorePlan(
        currentDatasetID: UUID,
        currentGeneration: Int64,
        deviceID: String,
        newDatasetID: UUID = UUID(),
        now: Date = Date()
    ) throws -> RestorePlan {
        try BackupRestorePlanner.makeRestorePlan(
            from: self,
            currentDatasetID: currentDatasetID,
            currentGeneration: currentGeneration,
            deviceID: deviceID,
            newDatasetID: newDatasetID,
            now: now
        )
    }
}

// MARK: - 恢复计划

public enum BackupRestoreKind: String, Codable, Sendable {
    /// 从完整备份恢复业务数据（新 datasetID + generation + 1）。
    case restoreBackup = "restore"
    /// 全量删除/清空后的新 generation 空记录集（仅 Dataset + Settings）。
    case emptyGeneration = "emptyGeneration"
}

/// 恢复/清空目标上下文，由调用方（repository/store）注入。
///
/// - `currentDatasetID` / `currentGeneration`：当前活动数据集，仅用于生成父代血缘与 generation+1；
/// - `deviceID`：本机设备标识，写入新建的 Dataset/Settings 记录；
/// - `newDatasetID`：新数据集 ID（默认随机 UUID；必须与当前不同）；
/// - `now`：新建记录的 createdAt/updatedAt。
public struct BackupRestoreTarget: Equatable, Sendable {
    public var currentDatasetID: UUID
    public var currentGeneration: Int64
    public var deviceID: String
    public var newDatasetID: UUID
    public var now: Date

    public init(
        currentDatasetID: UUID,
        currentGeneration: Int64,
        deviceID: String,
        newDatasetID: UUID = UUID(),
        now: Date = Date()
    ) {
        self.currentDatasetID = currentDatasetID
        self.currentGeneration = currentGeneration
        self.deviceID = deviceID
        self.newDatasetID = newDatasetID
        self.now = now
    }
}

/// 纯数据恢复计划：不读写 SwiftData/CloudKit，只描述 repository 应执行的整批替换。
///
/// 语义（**默认完整替换**，不支持静默合并）：
/// 1. 调用方先保存“恢复前备份”（`requiresPreRestoreBackup == true`），停止写入并二次确认；
/// 2. repository 以新 `dataset`（`id == newDatasetID`，`generation == previousGeneration + 1`，
///    `parentGeneration == previousGeneration`，`parentDatasetID == previousDatasetID`，`status == .active`）
///    替换活动数据集；`records` 中 **全部** 记录（dataset、settings、业务记录，含 tombstone）的
///    `datasetID`/`generation` 已重写为新值，可直接 `replaceAll(with: plan.records)` 在一个事务中写入；
/// 3. `replacesAllExistingRecords == true` 表示旧 generation / 旧 dataset 的本地记录必须被清空或隔离，
///    不得与 plan 一起混入新 generation。若 repository 选择软隔离（保留旧记录供审计），必须确保它们
///    不属于新 dataset/generation，投影只接受活动数据集；推荐直接整批替换 + 失败回滚。
/// 4. 失败/取消/空间不足时 repository 不得删除旧数据；新 generation 的迟到旧记录凭 generation 仲裁不会复活。
///
/// `records` 的顺序固定为：`[datasetRecord, settingsRecord] + businessRecords`。
public struct RestorePlan: Equatable, Sendable {
    public let kind: BackupRestoreKind
    /// 新活动数据集（已含 parentGeneration / parentDatasetID 血缘）。
    public let dataset: LedgerDataset
    /// 恢复后的设置（备份内快照；空 generation 计划沿用传入的当前设置）。
    public let settings: LedgerSettings
    public let previousDatasetID: UUID
    public let previousGeneration: Int64
    /// 新建的 Dataset 记录；`entityType == .dataset`，payload 为 `LedgerDataset` JSON。
    /// 与 `LedgerStore` 约定一致：`recordID == logicalID == dataset.id`，`revisionID` 确定性派生。
    public let datasetRecord: StoredRecord
    /// 新建的 Settings 记录；`entityType == .settings`，payload 为 `LedgerSettings` JSON。
    /// 与 `LedgerStore` 约定一致：`recordID == logicalID == settings.id`，`revisionID` 确定性派生。
    public let settingsRecord: StoredRecord
    /// 仅业务记录（备份记录按原顺序重写 datasetID/generation；保留 recordID/logicalID/revisionID/
    /// parentRevisionID/deviceID/createdAt/updatedAt/deletedAt/payloadVersion/payloadData）。
    public let businessRecords: [StoredRecord]
    /// repository 必须整批替换旧记录（含旧 generation）。
    public let replacesAllExistingRecords: Bool
    /// 执行前必须先生成“恢复前备份”（旧数据快照）。
    public let requiresPreRestoreBackup: Bool
    /// 来源备份的 SHA-256（用于恢复前备份元数据/审计；空 generation 计划为 nil）。
    public let backupChecksum: String?

    public init(
        kind: BackupRestoreKind,
        dataset: LedgerDataset,
        settings: LedgerSettings,
        previousDatasetID: UUID,
        previousGeneration: Int64,
        datasetRecord: StoredRecord,
        settingsRecord: StoredRecord,
        businessRecords: [StoredRecord],
        replacesAllExistingRecords: Bool = true,
        requiresPreRestoreBackup: Bool = true,
        backupChecksum: String? = nil
    ) {
        self.kind = kind
        self.dataset = dataset
        self.settings = settings
        self.previousDatasetID = previousDatasetID
        self.previousGeneration = previousGeneration
        self.datasetRecord = datasetRecord
        self.settingsRecord = settingsRecord
        self.businessRecords = businessRecords
        self.replacesAllExistingRecords = replacesAllExistingRecords
        self.requiresPreRestoreBackup = requiresPreRestoreBackup
        self.backupChecksum = backupChecksum
    }

    public var newDatasetID: UUID { dataset.id }
    public var newGeneration: Int64 { dataset.generation }
    public var parentGeneration: Int64? { dataset.parentGeneration }
    public var parentDatasetID: UUID? { dataset.parentDatasetID }

    /// 待写入存储层的全部记录（dataset + settings + business）。可直接交给
    /// `LedgerRecordRepository.replaceAll(with:)`。
    public var records: [StoredRecord] { [datasetRecord, settingsRecord] + businessRecords }
    public var allRecords: [StoredRecord] { records }
    public var isFullReplacement: Bool { replacesAllExistingRecords }
    public var isBackupEmpty: Bool { kind == .restoreBackup && businessRecords.isEmpty }

    /// 中文预览摘要（不含金额/备注等敏感内容）。
    public var summary: String {
        switch kind {
        case .restoreBackup:
            return "将用新数据集（generation \(previousGeneration) → \(newGeneration)）完整替换当前账本：\(businessRecords.count) 条业务记录（含删除标记），并新建 Dataset 与 Settings；旧 generation 记录不进入新投影。"
        case .emptyGeneration:
            return "将清空账本并生成新的空数据集（generation \(previousGeneration) → \(newGeneration)）：仅保留 Dataset 与 Settings；旧记录由 repository 清空/隔离，旧 generation 不会复活。"
        }
    }
}
